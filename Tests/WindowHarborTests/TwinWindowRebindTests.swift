import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class TwinRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    var cohorts: [UUID: Set<UInt32>] = [:]
    var listed: Set<UInt32>?
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map(\.identity.sessionID)) }
    func scanningWindowCount() -> Int? { nil }
    func systemWindowIDs() -> Set<UInt32>? { listed }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { cohorts }
}

/// Fake AX, a fake registry and temporary files. No real window is read or moved.
@MainActor
struct TwinWindowRebindTests {
    private let laptop = Display(id: "laptop", name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: "external", name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))
    private let boot = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    private let launch = ProcessLaunch(processID: 800, launchDate: Date(timeIntervalSince1970: 90))

    private final class Signals {
        let saved = DispatchSemaphore(value: 0), settled = DispatchSemaphore(value: 0)
        let unchanged = DispatchSemaphore(value: 0)
        var matching: [String] = [] // Engine.queue only.
        func receive(_ event: TraceEvent) {
            let text = event.message
            if text.contains("outcome=saved") { saved.signal() }
            if text.contains("phase=result") && text.contains("outcome=") { settled.signal() }
            if text.contains("outcome=unchanged") { unchanged.signal() }
            if text.contains("phase=windowMatching") { matching.append(text) }
        }
    }

    private func savedRow(_ windowID: UInt32, on display: Display) -> Placement {
        Placement(window: WindowIdentity(
            sessionID: UUID(), bundleID: "example.browser",
            lifetime: WindowLifetimeReference(bootSessionID: boot, processID: launch.processID,
                                              processLaunchDate: launch.launchDate, windowID: windowID)),
            displayID: display.id, normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)
    }

    private func twin(_ index: Int) -> LiveWindow {
        LiveWindow(element: AXUIElementCreateApplication(pid_t(-500 - index)),
                   identity: WindowIdentity(sessionID: UUID(), bundleID: "example.browser"),
                   pid: launch.processID, launchDate: launch.launchDate)
    }

    private func run(saved: [Placement], grouped: Bool,
                     _ body: (ProfileStore, Environment, [LiveWindow], Signals, Engine) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let env = Environment(displays: [laptop, external])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: saved)
        try store.save(database); try store.save(database)
        let registry = TwinRegistry(), ax = FullscreenStubAX(pid: -499), signals = Signals()
        let twins = [twin(0), twin(1)]
        registry.windows = twins
        registry.listed = [70, 71]
        if grouped { for window in twins { registry.cohorts[window.identity.sessionID] = [70, 71] } }
        ax.fullscreen = true
        ax.frame = laptop.frame // Both windows read the same frame: that is what makes them twins.
        var clock = Date(timeIntervalSince1970: 1_000)
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: signals.receive, now: { clock }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [self.launch] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        engine.freeze()
        engine.settle(env)
        #expect(signals.settled.wait(timeout: .now() + 3) == .success)
        engine.queue.sync { clock = clock.addingTimeInterval(10) }
        engine.requestCapture(manual: false, delay: 0)
        try body(store, env, twins, signals, engine)
    }

    @Test(.timeLimit(.minutes(1)))
    func twinsWithIdenticalSavedEntriesAreAdoptedWithoutAManualSave() throws {
        try run(saved: [savedRow(70, on: laptop), savedRow(71, on: laptop)], grouped: true) { store, env, twins, signals, engine in
            #expect(signals.saved.wait(timeout: .now() + 3) == .success)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            let rows = try #require(store.load().profiles[env.key]?.placements)
            #expect(Set(rows.map(\.window.sessionID)) == Set(twins.map(\.identity.sessionID)))
            #expect(rows.allSatisfy { $0.displayID == laptop.id && $0.mode == .nativeFullScreen })
            let matching = engine.queue.sync { signals.matching }
            #expect(matching.contains { $0.contains("interchangeable=2") })
            #expect(matching.last?.contains("unresolved=0") == true)
            #expect(matching.last?.contains("grouped=2") == true)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func twinsStayWithheldWhenTheirEntriesDifferOrTheGroupIsUnknown(entriesDiffer: Bool) throws {
        let saved = [savedRow(70, on: laptop), savedRow(71, on: entriesDiffer ? external : laptop)]
        try run(saved: saved, grouped: entriesDiffer) { store, env, _, signals, engine in
            let original = try Data(contentsOf: store.url)
            #expect(signals.unchanged.wait(timeout: .now() + 3) == .success)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            #expect(try Data(contentsOf: store.url) == original)
            #expect(try store.load().profiles[env.key]?.placements == saved)
            let matching = engine.queue.sync { signals.matching }
            #expect(!matching.contains { !$0.contains("interchangeable=0") })
            #expect(matching.last?.contains("unresolved=2") == true)
        }
    }
}
