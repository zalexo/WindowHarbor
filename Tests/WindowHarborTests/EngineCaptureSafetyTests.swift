import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class EmptyWindowRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var scans = 0
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { scans += 1; return [] }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { [] }
    func scanningWindowCount() -> Int? { nil }
}

@MainActor
private final class StatusProbe {
    private var accept: ((String) -> Bool)?
    private var continuation: CheckedContinuation<String, Never>?

    func receive(_ value: String) {
        guard accept?(value) == true else { return }
        accept = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: value)
    }

    func performing(_ action: () -> Void, accepting: @escaping (String) -> Bool) async -> String {
        await withCheckedContinuation { next in
            accept = accepting
            continuation = next
            action()
        }
    }
}

@MainActor
struct EngineCaptureSafetyTests {
    private func checkManualCapture(freezeAgain: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let frame = Frame(x: 0, y: 0, width: 1440, height: 900)
        let env = Environment(displays: [Display(id: "synthetic-display", name: "Synthetic",
                                                frame: frame, visibleFrame: frame)])
        let placement = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.app"),
                                  displayID: "synthetic-display",
                                  normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.6, height: 0.6),
                                  mode: .floating)
        var db = ProfileDatabase()
        db.profiles[env.key] = Profile(environment: env, placements: [placement])
        try store.save(db)
        try store.save(db)
        let original = try Data(contentsOf: store.url)
        let backupURL = store.url.appendingPathExtension("backup")
        let backup = try Data(contentsOf: backupURL)
        let registry = EmptyWindowRegistry()
        let probe = StatusProbe()
        let engine = Engine(profileURL: store.url, registry: registry,
                            accessibilityTrusted: { true }, trace: { _ in },
                            now: { Date(timeIntervalSince1970: 100) },
                            scheduleWork: EngineDelays().schedule)
        engine.onStatus = { probe.receive($0) }
        defer { engine.setPaused(true) }

        // Initial trusted settle deliberately does not restore or scan real windows.
        engine.freeze()
        _ = await probe.performing({ engine.settle(env) }, accepting: { $0 == "Monitoring windows" })
        if freezeAgain { engine.freeze() }
        let status = await probe.performing({ engine.requestCapture(manual: true) }, accepting: {
            $0.hasPrefix("Save unavailable") || $0.contains("positions to confirm") ||
            $0 == "Current positions confirmed" || $0.hasPrefix("Monitoring ·")
        })
        #expect(status.hasPrefix("Save unavailable"))
        #expect(engine.queue.sync { registry.scans } == 0)
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)
        #expect(try store.load().profiles[env.key]?.placements == [placement])
    }

    @Test(.timeLimit(.minutes(1)))
    func manualSaveBetweenFreezeAndSettlePreservesProfileAndBackupWithoutScanning() async throws {
        try await checkManualCapture(freezeAgain: true)
    }

    @Test(.timeLimit(.minutes(1)))
    func manualSaveInCooldownPreservesProfileAndBackupWithoutScanning() async throws {
        try await checkManualCapture(freezeAgain: false)
    }
}

private final class CounterClock {
    var value = Date(timeIntervalSince1970: 100) // Engine.queue only after setup.
}

@MainActor
private final class WindowCountProbe {
    var values: [Int] = []
    private var waiting: CheckedContinuation<Void, Never>?
    func receive(_ count: Int) {
        #expect(Thread.isMainThread)
        values.append(count)
        let next = waiting
        waiting = nil
        next?.resume()
    }
    func performing(_ action: () -> Void) async {
        await withCheckedContinuation { next in waiting = next; action() }
    }
}

@MainActor
struct WindowCountTests {
    @Test(.timeLimit(.minutes(1)))
    func completedScanCountSurvivesUnmatchedStatusAndPauseWithoutSaving() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let display = Display(id: "fixture", name: "Fixture", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                              visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
        let env = Environment(displays: [display])
        // One saved window and two live ones share a meaningful identifier and stand where the
        // saved one stood: either may be the saved window, so both stay withheld. A row that can
        // match nothing, or a window standing away from the row, no longer does this.
        let saved = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture",
                                                     accessibilityID: "document"),
                              displayID: display.id, normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                              mode: .floating)
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [saved])
        try store.save(database); try store.save(database)
        let original = try Data(contentsOf: store.url)
        let backupURL = store.url.appendingPathExtension("backup")
        let backup = try Data(contentsOf: backupURL)
        let registry = FullscreenStubRegistry(), ax = FullscreenStubAX(), clock = CounterClock()
        ax.fullscreen = false
        ax.frame = Frame(x: 100, y: 80, width: 500, height: 400) // The saved frame on this display.
        registry.windows = (0..<2).map { index in LiveWindow(element: AXUIElementCreateApplication(pid_t(-100 - index)),
            identity: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture", accessibilityID: "document"),
            pid: -1, launchDate: nil) }
        let counts = WindowCountProbe(), status = StatusProbe()
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: { _ in }, now: { clock.value }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule)
        engine.onWindowCountChanged = counts.receive
        engine.onStatus = status.receive
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
        engine.freeze()
        _ = await status.performing({ engine.settle(env) }, accepting: { $0 == "Monitoring windows" })
        #expect(counts.values.isEmpty) // Unknown before a completed observation, not zero.
        engine.queue.sync { clock.value = clock.value.addingTimeInterval(10) }
        _ = await status.performing({ engine.requestCapture(manual: false, delay: 0) },
                                   accepting: { $0.hasPrefix("Could not match 2 windows") })
        #expect(counts.values == [2]) // Observed but not rebound or saved.
        #expect(engine.queue.sync { registry.scans } == 1)
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)
        _ = await status.performing({ engine.setPaused(true) }, accepting: { $0.contains("paused") })
        #expect(counts.values == [2]) // A status change neither drops the count nor scans.
        #expect(engine.queue.sync { registry.scans } == 1)
        _ = await status.performing({ engine.setPaused(false) }, accepting: { $0 == "Monitoring windows" })
        engine.queue.sync { registry.windows = [] }
        await counts.performing { engine.requestCapture(manual: false, delay: 0) }
        engine.queue.sync {}
        #expect(counts.values == [2, 0]) // A completed empty scan is distinct from unknown.
        #expect(engine.queue.sync { registry.scans } == 2)
    }

    /// The settle schedules one scan of its own, 5.2 s later. A newer epoch makes it stale: the
    /// scheduled work and the capture both check, and either check is enough for this test.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func settleScansOnceAfterTheCooldownUnlessTheEpochChanged(freezeAgain: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let frame = Frame(x: 0, y: 0, width: 1000, height: 800)
        let env = Environment(displays: [Display(id: "fixture", name: "Fixture", frame: frame, visibleFrame: frame)])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [])
        try store.save(database)
        let registry = FullscreenStubRegistry(), ax = FullscreenStubAX(), clock = CounterClock()
        let status = StatusProbe(), delays = EngineDelays()
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: { _ in }, now: { clock.value }, fullscreenAX: ax.adapter,
                            scheduleWork: delays.schedule)
        engine.onStatus = status.receive
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
        engine.freeze()
        _ = await status.performing({ engine.settle(env) }, accepting: { $0 == "Monitoring windows" })
        engine.queue.sync { clock.value = clock.value.addingTimeInterval(10) }
        delays.advance(by: 5.1)
        #expect(engine.queue.sync { registry.scans } == 0)
        if freezeAgain { engine.freeze() }
        delays.advance(by: 0.2)
        #expect(engine.queue.sync { registry.scans } == (freezeAgain ? 0 : 1))
        delays.advance(by: 60)
        #expect(engine.queue.sync { registry.scans } == (freezeAgain ? 0 : 1))
    }
}
