import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

/// Fake AX, temporary files and an injected process list. No real window is read or moved.
@MainActor
struct PlacementRetentionTests {
    private let display = Display(id: "fixture", name: "Fixture", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                  visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let boot = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let unit = Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5)

    private func reference(pid: Int32, launch: Double, window: UInt32) -> WindowLifetimeReference {
        WindowLifetimeReference(bootSessionID: boot, processID: pid,
                                processLaunchDate: Date(timeIntervalSince1970: launch), windowID: window)
    }

    private func row(bundle: String = "example.fixture", axID: String? = nil,
                     lifetime: WindowLifetimeReference? = nil, updatedAt: Double = 100) -> Placement {
        Placement(window: WindowIdentity(sessionID: UUID(), bundleID: bundle, accessibilityID: axID, lifetime: lifetime),
                  displayID: display.id, normalizedFrame: unit, mode: .floating,
                  updatedAt: Date(timeIntervalSince1970: updatedAt))
    }

    private final class Signals {
        let saved = DispatchSemaphore(value: 0), settled = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0), unchanged = DispatchSemaphore(value: 0)
        var pruned: [String] = [] // Engine.queue only.
        func receive(_ event: TraceEvent) {
            let text = event.message
            if text.contains("outcome=saved") { saved.signal() }
            if text.contains("phase=result") && text.contains("outcome=") { settled.signal() }
            if text.contains("reason=gateClosed") { closed.signal() }
            if text.contains("outcome=unchanged") { unchanged.signal() }
            if text.contains("phase=placementsPruned") { pruned.append(text) }
        }
    }

    private struct Fixture {
        let folder: URL, store: ProfileStore, engine: Engine, registry: FullscreenStubRegistry, signals: Signals
        func finish() {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func makeFixture(saved: [Placement], live: [LiveWindow], running: [ProcessLaunch],
                             clock: @escaping () -> Date) throws -> (Fixture, Environment) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let env = Environment(displays: [display])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: saved)
        try store.save(database); try store.save(database)
        let registry = FullscreenStubRegistry(), ax = FullscreenStubAX(), signals = Signals()
        ax.fullscreen = false
        registry.windows = live
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: signals.receive, now: clock, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { running })
        engine.freeze()
        engine.settle(env)
        #expect(signals.settled.wait(timeout: .now() + 3) == .success)
        engine.queue.sync {}
        return (Fixture(folder: folder, store: store, engine: engine, registry: registry, signals: signals), env)
    }

    private func liveWindow(index: Int, bundle: String = "example.fixture", axID: String? = nil,
                            lifetime: WindowLifetimeReference? = nil) -> LiveWindow {
        LiveWindow(element: AXUIElementCreateApplication(pid_t(-300 - index)),
                   identity: WindowIdentity(sessionID: UUID(), bundleID: bundle, accessibilityID: axID, lifetime: lifetime),
                   pid: lifetime?.processID ?? -1, launchDate: lifetime?.processLaunchDate)
    }

    @Test(.timeLimit(.minutes(1)))
    func newWindowIsLearnedDespiteRowsOfClosedWindowsWhichAreRemovedOnlyAfterCooldown() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let legacy = row()
        let earlierLaunch = row(lifetime: reference(pid: 123, launch: 40, window: 70))
        let fresh = liveWindow(index: 0, lifetime: reference(pid: 123, launch: 50, window: 78))
        let unrelated = ProcessLaunch(processID: 999, launchDate: Date(timeIntervalSince1970: 10))
        let (fixture, env) = try makeFixture(saved: [legacy, earlierLaunch], live: [fresh],
                                             running: [unrelated], clock: { clock })
        defer { fixture.finish() }
        let original = try Data(contentsOf: fixture.store.url)

        // Cooldown after settle: neither learning nor removal may touch the file.
        fixture.engine.requestCapture(manual: false, delay: 0)
        #expect(fixture.signals.closed.wait(timeout: .now() + 3) == .success)
        fixture.engine.queue.sync {}; ProfileWork.queue.sync {}
        #expect(try Data(contentsOf: fixture.store.url) == original)

        fixture.engine.queue.sync { clock = clock.addingTimeInterval(10) }
        fixture.engine.requestCapture(manual: false, delay: 0)
        #expect(fixture.signals.saved.wait(timeout: .now() + 3) == .success)
        fixture.engine.queue.sync {}
        let placements = try #require(fixture.store.load().profiles[env.key]?.placements)
        #expect(placements.map(\.window.sessionID) == [fresh.identity.sessionID])
        #expect(fixture.engine.queue.sync { fixture.signals.pruned.count } == 1)
        #expect(fixture.engine.queue.sync { fixture.signals.pruned.first?.contains("removed=2 remaining=1") } == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func unavailableProcessListNeverRemovesRows() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let legacy = row()
        let (fixture, env) = try makeFixture(saved: [legacy], live: [], running: [], clock: { clock })
        defer { fixture.finish() }
        let original = try Data(contentsOf: fixture.store.url)
        fixture.engine.queue.sync { clock = clock.addingTimeInterval(10) }
        fixture.engine.requestCapture(manual: false, delay: 0)
        #expect(fixture.signals.unchanged.wait(timeout: .now() + 3) == .success)
        fixture.engine.queue.sync {}; ProfileWork.queue.sync {}
        #expect(try Data(contentsOf: fixture.store.url) == original)
        #expect(try fixture.store.load().profiles[env.key]?.placements == [legacy])
    }

    @Test(.timeLimit(.minutes(1)))
    func rowsThatCanStillBeRecognisedSurviveAnAdmittedCapture() throws {
        var clock = Date(timeIntervalSince1970: 100 * 86_400)
        let now = clock.timeIntervalSince1970
        let unseenOfRunningApp = row(lifetime: reference(pid: 500, launch: 60, window: 90))
        let recentIdentifier = row(axID: "document-one", updatedAt: now - 10 * 86_400)
        let expiredIdentifier = row(axID: "document-two", updatedAt: now - 31 * 86_400)
        let genericIdentifier = row(axID: "NSWindow", updatedAt: now)
        let other = liveWindow(index: 1, bundle: "example.other",
                               lifetime: reference(pid: 600, launch: 70, window: 91))
        let (fixture, env) = try makeFixture(
            saved: [unseenOfRunningApp, recentIdentifier, expiredIdentifier, genericIdentifier], live: [other],
            running: [ProcessLaunch(processID: 500, launchDate: Date(timeIntervalSince1970: 60))], clock: { clock })
        defer { fixture.finish() }
        fixture.engine.queue.sync { clock = clock.addingTimeInterval(10) }
        fixture.engine.requestCapture(manual: false, delay: 0)
        #expect(fixture.signals.saved.wait(timeout: .now() + 3) == .success)
        fixture.engine.queue.sync {}
        let ids = Set(try #require(fixture.store.load().profiles[env.key]?.placements).map(\.window.sessionID))
        #expect(ids == [unseenOfRunningApp.window.sessionID, recentIdentifier.window.sessionID,
                        other.identity.sessionID])
    }

    @Test(.timeLimit(.minutes(1)))
    func unseenWindowOfTheSameRunningLaunchStillWithholdsACandidateWithoutReference() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let launch = ProcessLaunch(processID: 700, launchDate: Date(timeIntervalSince1970: 80))
        let unseen = row(lifetime: reference(pid: 700, launch: 80, window: 95))
        let uncorrelated = LiveWindow(element: AXUIElementCreateApplication(pid_t(-310)),
                                      identity: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture"),
                                      pid: 700, launchDate: launch.launchDate)
        let (fixture, env) = try makeFixture(saved: [unseen], live: [uncorrelated], running: [launch], clock: { clock })
        defer { fixture.finish() }
        let original = try Data(contentsOf: fixture.store.url)
        fixture.engine.queue.sync { clock = clock.addingTimeInterval(10) }
        fixture.engine.requestCapture(manual: false, delay: 0)
        #expect(fixture.signals.unchanged.wait(timeout: .now() + 3) == .success)
        fixture.engine.queue.sync {}; ProfileWork.queue.sync {}
        #expect(try Data(contentsOf: fixture.store.url) == original)
        #expect(try fixture.store.load().profiles[env.key]?.placements == [unseen])
        #expect(fixture.engine.queue.sync { fixture.signals.pruned.isEmpty })
    }
}
