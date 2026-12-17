import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

/// Fake AX and temporary files. No real window is read or moved.
@MainActor
struct FullscreenMoveLearningTests {
    private let laptop = Display(id: "laptop", name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: "external", name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))

    private final class Signals {
        let saved = DispatchSemaphore(value: 0), settled = DispatchSemaphore(value: 0)
        let unchanged = DispatchSemaphore(value: 0)
        var learned: [String] = [] // Engine.queue only.
        var restores = 0 // Engine.queue only; explicit Restore passes.
        func receive(_ event: TraceEvent) {
            let text = event.message
            if text.contains("outcome=saved") { saved.signal() }
            if text.contains("phase=result") && text.contains("outcome=") { settled.signal() }
            if text.contains("outcome=unchanged") { unchanged.signal() }
            if text.contains("phase=learnedDisplay") { learned.append(text) }
            if text.contains("phase=result") && text.contains("attempted=") { restores += 1 }
        }
    }

    @MainActor
    private final class Fixture {
        let folder: URL, store: ProfileStore, ax = FullscreenStubAX(pid: -420)
        let registry = FullscreenStubRegistry(), signals = Signals()
        let identity = WindowIdentity(sessionID: UUID(), bundleID: "example.fullscreen")
        let env: Environment
        var clock = Date(timeIntervalSince1970: 1_000) // Engine.queue only after init.
        var engine: Engine!

        init(displays: [Display], windowOn display: Display, saved: [Placement] = []) throws {
            env = Environment(displays: displays)
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
            var database = ProfileDatabase()
            database.profiles[env.key] = Profile(environment: env, placements: saved)
            try store.save(database); try store.save(database)
            ax.fullscreen = true
            ax.frame = display.frame
            registry.windows = [LiveWindow(element: ax.element, identity: identity, pid: -1, launchDate: nil)]
            engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: signals.receive, now: { [unowned self] in self.clock },
                            fullscreenAX: ax.adapter, scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] })
        }

        func settle() {
            engine.freeze()
            engine.settle(env)
            #expect(signals.settled.wait(timeout: .now() + 3) == .success)
            engine.queue.sync {}
        }

        /// One automatic capture after the cooldown; true when it wrote the profile.
        func capture() -> Bool {
            engine.queue.sync { clock = clock.addingTimeInterval(10) }
            let saves = signals.saved, quiet = signals.unchanged
            engine.requestCapture(manual: false, delay: 0)
            var wrote: Bool?
            let deadline = Date().addingTimeInterval(3)
            while wrote == nil, Date() < deadline {
                if saves.wait(timeout: .now() + 0.02) == .success { wrote = true }
                else if quiet.wait(timeout: .now() + 0.02) == .success { wrote = false }
            }
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            #expect(wrote != nil)
            return wrote ?? false
        }

        func move(to display: Display) { engine.queue.sync { ax.frame = display.frame } }
        var row: Placement? { try? store.load().profiles[env.key]?.placements.first }
        var learned: [String] { engine.queue.sync { signals.learned } }

        func finish() {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func fullscreenRow(_ identity: WindowIdentity, on display: Display) -> Placement {
        Placement(window: identity, displayID: display.id,
                  normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)
    }

    /// The recorded case: the first row is written while the window is still on the laptop
    /// right after the cable is connected, and the window reaches its display later.
    @Test(.timeLimit(.minutes(1)))
    func windowMovedWhileDisplaysAreStableReplacesTheDisplayLearnedTooEarly() throws {
        let f = try Fixture(displays: [laptop, external], windowOn: laptop)
        defer { f.finish() }
        f.settle()
        #expect(f.capture())
        #expect(f.row?.displayID == laptop.id)
        #expect(f.row?.mode == .nativeFullScreen)

        f.move(to: external)
        #expect(!f.capture()) // One reading on another display is only a candidate.
        #expect(f.row?.displayID == laptop.id)
        #expect(f.learned.isEmpty)
        #expect(f.capture()) // The second agreeing reading confirms the move.
        #expect(f.row?.displayID == external.id)
        #expect(f.row?.mode == .nativeFullScreen)
        #expect(f.learned.count == 1)
        #expect(f.learned.first?.contains("fromDisplay=laptop") == true)
        #expect(f.learned.first?.contains("toDisplay=external") == true)
        #expect(!f.capture())
        #expect(f.learned.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func windowFoundOnAnotherDisplayAfterADisplayTransitionKeepsTheSavedDisplay() throws {
        let f = try Fixture(displays: [laptop, external], windowOn: external)
        defer { f.finish() }
        f.settle()
        #expect(f.capture())
        #expect(f.row?.displayID == external.id)
        #expect(!f.capture()) // Baseline on the external display, before the transition.
        let original = try Data(contentsOf: f.store.url)

        // A transition with the window still in place: the restore pass has nothing to do.
        f.settle()
        // After it the window is found collapsed on the laptop.
        f.move(to: laptop)
        #expect(!f.capture())
        #expect(!f.capture())
        #expect(!f.capture())
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(f.learned.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func restorePassBetweenTwoReadingsDropsTheBaseline() throws {
        let f = try Fixture(displays: [laptop, external], windowOn: external)
        defer { f.finish() }
        f.settle()
        #expect(f.capture())
        #expect(!f.capture()) // Baseline on the external display.

        f.engine.restoreNow(f.env) // Window is where the row says: skipped, new gate generation.
        f.engine.queue.sync {}; ProfileWork.queue.sync {}; f.engine.queue.sync {}
        #expect(f.engine.queue.sync { f.signals.restores } == 1)
        let original = try Data(contentsOf: f.store.url)
        f.move(to: laptop)
        #expect(!f.capture())
        #expect(!f.capture())
        #expect(!f.capture())
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(f.learned.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSingleReadingOnAnotherDisplayNeverReplacesTheSavedDisplay() throws {
        let f = try Fixture(displays: [laptop, external], windowOn: external)
        defer { f.finish() }
        f.settle()
        #expect(f.capture())
        #expect(!f.capture())
        let original = try Data(contentsOf: f.store.url)
        f.move(to: laptop)
        #expect(!f.capture())
        f.move(to: external)
        #expect(!f.capture())
        #expect(!f.capture())
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(f.learned.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func manualSaveBecomesTheBaselineForLaterMoves() throws {
        let f = try Fixture(displays: [laptop, external], windowOn: external)
        defer { f.finish() }
        f.settle()
        #expect(f.capture())
        #expect(!f.capture())
        f.move(to: laptop)
        // Manual Save accepts the display by itself and becomes the new baseline.
        f.engine.queue.sync { f.clock = f.clock.addingTimeInterval(10) }
        f.engine.requestCapture(manual: true)
        #expect(f.signals.saved.wait(timeout: .now() + 3) == .success)
        f.engine.queue.sync {}; ProfileWork.queue.sync {}; f.engine.queue.sync {}
        #expect(f.row?.displayID == laptop.id)
        #expect(f.learned.isEmpty)
        f.move(to: external)
        #expect(!f.capture()) // First automatic reading on the external display: candidate only.
        #expect(f.row?.displayID == laptop.id)
        #expect(f.capture())
        #expect(f.row?.displayID == external.id)
        #expect(f.learned.count == 1)
    }
}
