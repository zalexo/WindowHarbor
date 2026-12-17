import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// Seen on 2 December 2026: fullscreen Firefox windows of one launch shared a frame, so after a
/// restart they stayed unmatched for hours. When they were finally matched, their saved entries
/// were still waiting from the last wake of the displays, and restore carried them from the
/// external display, where the user had worked with them all along, back to the laptop.
/// Fake AX, a fake registry and temporary files. No real window is read or moved.
private final class LateRegistry: WindowRegistry, @unchecked Sendable {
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

private final class Lines: @unchecked Sendable {
    private let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
    func receive(_ event: TraceEvent) { messages.withLock { $0.append(event.message) } }
    func count(_ text: String) -> Int { messages.withLock { $0.filter { $0.contains(text) }.count } }
    func wait(for text: String) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while count(text) == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return count(text) > 0
    }
}

/// Off the main actor: the waits below would otherwise hold up main-thread callbacks of other tests.
struct LateMatchRestoreTests {
    private let laptop = Display(id: "laptop", name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: "external", name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))
    private let boot = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
    private let launch = ProcessLaunch(processID: 810, launchDate: Date(timeIntervalSince1970: 90))

    private func reference(_ windowID: UInt32) -> WindowLifetimeReference {
        WindowLifetimeReference(bootSessionID: boot, processID: launch.processID,
                                processLaunchDate: launch.launchDate, windowID: windowID)
    }

    private func savedRow(_ windowID: UInt32, on display: Display) -> Placement {
        Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.browser", lifetime: reference(windowID)),
                  displayID: display.id, normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)
    }

    /// Two fullscreen twins on the external display, saved one on each display. They stay
    /// unmatched until `secondsLater`, when each gets its own window number; then one capture.
    private func run(secondsLater: TimeInterval, _ check: (ProfileStore, Environment, Lines) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let env = Environment(displays: [laptop, external])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env,
                                             placements: [savedRow(70, on: laptop), savedRow(71, on: external)])
        try store.save(database); try store.save(database)
        let registry = LateRegistry(), ax = FullscreenStubAX(pid: -940), lines = Lines()
        let ids = [UUID(), UUID()]
        func twins(numbered: Bool) -> [LiveWindow] {
            zip(ids, [UInt32(70), 71]).enumerated().map { index, pair in
                LiveWindow(element: AXUIElementCreateApplication(pid_t(-950 - index)),
                           identity: WindowIdentity(sessionID: pair.0, bundleID: "example.browser",
                                                    lifetime: numbered ? reference(pair.1) : nil),
                           pid: launch.processID, launchDate: launch.launchDate)
            }
        }
        registry.windows = twins(numbered: false)
        registry.listed = [70, 71]
        for id in ids { registry.cohorts[id] = [70, 71] }
        ax.fullscreen = true
        ax.frame = external.frame
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: lines.receive, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [self.launch] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        // Launch, then one wake of the displays: the restore pass cannot match the twins.
        engine.freeze()
        engine.settle(env)
        #expect(lines.wait(for: "outcome=skippedSameKey"))
        engine.queue.sync {}
        engine.noteDisplayEvent()
        engine.freeze(topologyBreak: true)
        engine.settle(env)
        #expect(lines.wait(for: "outcome=restored"))
        engine.queue.sync {}
        #expect(lines.count("phase=scheduled") == 0)
        engine.queue.sync {
            clock.withLock { $0 = $0.addingTimeInterval(secondsLater) }
            registry.windows = twins(numbered: true)
            registry.cohorts = [:]
        }
        engine.requestCapture(manual: false, delay: 0)
        #expect(lines.wait(for: "rebound=2"))
        Thread.sleep(forTimeInterval: 0.3)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        try check(store, env, lines)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowMatchedLongAfterTheWakeIsLearnedWhereItStands() throws {
        try run(secondsLater: 600) { store, env, lines in
            #expect(lines.count("phase=scheduled") == 0)
            #expect(lines.count("phase=keptAfterLateMatch") == 2)
            #expect(lines.count("phase=learnedDisplayAfterLateMatch") == 1)
            let rows = try #require(store.load().profiles[env.key]?.placements)
            #expect(rows.count == 2)
            #expect(rows.allSatisfy { $0.displayID == "external" && $0.mode == .nativeFullScreen })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowMatchedSoonAfterTheWakeIsStillRestored() throws {
        try run(secondsLater: 10) { _, _, lines in
            #expect(lines.count("phase=keptAfterLateMatch") == 0)
            #expect(lines.wait(for: "phase=scheduled"))
            #expect(lines.count("toDisplay=laptop") > 0)
        }
    }
}
