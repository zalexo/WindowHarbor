import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class ResultTrace {
    var captureSignal: DispatchSemaphore?
    var events: [TraceEvent] = [] // Accessed on Engine.queue, or after a queue barrier.
}

@MainActor
private final class ResultFixture {
    let folder: URL
    let store: ProfileStore
    let ax = FullscreenStubAX()
    let time = VirtualFullscreenTime()
    let registry = FullscreenStubRegistry()
    let status = FullscreenStatusProbe()
    let trace = ResultTrace()
    let target = Display(id: "target", name: "Target", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                         visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    let other = Display(id: "other", name: "Other", frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                        visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))
    let identity = WindowIdentity(sessionID: UUID(), bundleID: "example.app")
    var engine: Engine!
    var wallNow = Date(timeIntervalSince1970: 100)
    var env: Environment { Environment(displays: [target, other]) }

    init(initiallyFullscreen: Bool = true) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        ax.fullscreen = initiallyFullscreen
        ax.frame = other.frame
        registry.windows = [LiveWindow(element: ax.element, identity: identity, pid: 0, launchDate: nil)]
        var db = ProfileDatabase()
        db.profiles[env.key] = Profile(environment: env, placements: [Placement(window: identity,
            displayID: target.id, normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)])
        try store.save(db)
        try store.save(db)
        let trace = self.trace
        engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                        trace: {
                            trace.events.append($0)
                            if $0.message.contains("outcome=") && $0.message.contains("manual=false") {
                                trace.captureSignal?.signal()
                            }
                        }, now: { [unowned self] in self.wallNow },
                        fullscreenAX: ax.adapter,
                        scheduleFullscreen: time.schedule,
                        scheduleWork: EngineDelays().schedule)
        engine.onStatus = status.receive
    }

    func ready() async {
        engine.freeze()
        await status.performing({ engine.settle(env) }, accepting: { $0 == "Monitoring windows" })
        engine.queue.sync {}
    }

    func restore() {
        engine.restoreNow(env)
        // Restore waits for profile IO. Drain both queues so the workflow is scheduled.
        engine.queue.sync {}
        ProfileWork.queue.sync {}
        engine.queue.sync {}
    }

    func close() {
        engine.setPaused(true)
        engine.queue.sync {}
        ProfileWork.queue.sync {}
        engine.queue.sync {}
        try? FileManager.default.removeItem(at: folder)
    }

    var messages: [String] { engine.queue.sync { trace.events.map(\.message) } }
    var repeatedRequests: Int { messages.filter { $0.contains("phase=repeatedFullscreenRequest") }.count }

    func assertPreservedAfterAutomaticCapture(expectedQuarantine: Int = 1) throws {
        let original = try Data(contentsOf: store.url)
        let backupURL = store.url.appendingPathExtension("backup")
        let backup = try Data(contentsOf: backupURL)
        let observed = DispatchSemaphore(value: 0)
        engine.queue.sync {
            trace.captureSignal = observed
            wallNow = wallNow.addingTimeInterval(20)
        }
        engine.requestCapture(manual: false, delay: 0)
        let captured = observed.wait(timeout: .now() + 2)
        #expect(captured == .success)
        engine.queue.sync { trace.captureSignal = nil }
        ProfileWork.queue.sync {}
        engine.queue.sync {}
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)
        let capture = messages.last { $0.contains("outcome=") && $0.contains("manual=false") }
        #expect(capture?.contains("quarantined=\(expectedQuarantine)") == true)
    }
}

@MainActor
struct FullscreenResultTests {
    enum FinalReading: CaseIterable { case correct, windowed, acceptedButIgnored, wrongDisplay, ambiguousDisplay, unreadableFrame, unreadableMode, unreadableMinimized, minimized }

    @Test(.timeLimit(.minutes(1)))
    func verifiedRestoreClearsCancelledMaximizeProtection() async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        f.engine.maximizeFrontmostWindow(f.env)
        f.engine.queue.sync {}
        f.engine.setPaused(true)
        f.engine.setPaused(false)
        f.engine.settle(f.env)
        f.engine.queue.sync {}
        ProfileWork.queue.sync {}
        f.engine.queue.sync {}
        f.restore()
        f.time.advance(to: 1.8)
        #expect(f.messages.contains { $0.contains("phase=verifiedFullscreen") })
        try f.assertPreservedAfterAutomaticCapture(expectedQuarantine: 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func maximizeSuccessWaitsForFinalModeAndGeometry(initiallyFullscreen: Bool) async throws {
        let f = try ResultFixture(initiallyFullscreen: initiallyFullscreen)
        defer { f.close() }
        await f.ready()
        f.engine.queue.sync { f.ax.frame = Frame(x: 1100, y: 50, width: 500, height: 400) }
        await f.status.performing({
            f.engine.maximizeFrontmostWindow(f.env)
            f.engine.queue.sync {}
            f.time.advance(to: 0.3)
            #expect(f.engine.isRelocatingFullscreen)
            #expect(!f.status.values.contains { $0.hasPrefix("Maximized window verified") })
            f.time.advance(to: 1.6)
        }, accepting: { $0.hasPrefix("Maximized window verified") })
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.ax.frame == f.other.visibleFrame)
        #expect(f.ax.fullscreen == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func exitTimeoutKeepsQuarantineAndDoesNotClaimReentry() async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        f.engine.queue.sync { f.ax.applyFullscreen = false }
        f.restore()
        f.time.advance(to: 2.6)
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.messages.contains { $0.contains("phase=failedExitTimeout") })
        #expect(!f.messages.contains { $0.contains("phase=appliedFullscreenRequest") })
        try f.assertPreservedAfterAutomaticCapture()
    }

    @Test(.timeLimit(.minutes(1)))
    func maximizeReadbackRejectsLateDriftAndDoesNotConfirmProfile() async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        await f.status.performing({
            f.engine.maximizeFrontmostWindow(f.env)
            f.engine.queue.sync {}
            f.time.advance(to: 0.3)
            #expect(f.engine.isRelocatingFullscreen)
            f.engine.queue.sync { f.ax.frame.width -= 100 }
            f.time.advance(to: 1.5)
        }, accepting: { $0.hasPrefix("Maximize unverified") })
        #expect(!f.status.values.contains { $0.hasPrefix("Maximized window verified") })
        try f.assertPreservedAfterAutomaticCapture()
    }

    @Test(.timeLimit(.minutes(1)), arguments: FinalReading.allCases)
    func acceptedReentryIsVerifiedOnlyAfterFinalReadback(reading: FinalReading) async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        f.restore()
        #expect(f.engine.isRelocatingFullscreen)
        #expect(f.messages.contains { $0.contains("pending=1") && $0.contains("verified=0") && $0.contains("applied=0") })
        if reading == .acceptedButIgnored {
            f.time.advance(to: 0.25)
            f.engine.queue.sync { f.ax.applyFullscreen = false }
        }
        f.time.advance(to: 0.56) // Exit, move and accepted re-entry; final readback is still pending.
        #expect(f.messages.contains { $0.contains("phase=appliedFullscreenRequest") })
        #expect(!f.messages.contains { $0.contains("phase=verifiedFullscreen") })
        f.engine.queue.sync {
            switch reading {
            case .correct, .acceptedButIgnored: break
            case .windowed: f.ax.fullscreen = false
            case .wrongDisplay: f.ax.frame = f.other.frame
            case .ambiguousDisplay: f.ax.frame = Frame(x: 500, y: 0, width: 1000, height: 800)
            case .unreadableFrame: f.ax.frameReadable = false
            case .unreadableMode: f.ax.fullscreenReadable = false
            case .unreadableMinimized: f.ax.minimized = nil
            case .minimized: f.ax.minimized = true
            }
        }
        f.time.advance(to: 1.8) // First readback.
        var expectVerified = reading == .correct
        switch reading {
        case .windowed:
            // Known to be still windowed: the request is repeated instead of judged.
            #expect(f.engine.isRelocatingFullscreen)
            #expect(f.repeatedRequests == 1)
            #expect(!f.messages.contains { $0.contains("phase=failedFinalState") })
            f.time.advance(to: 3.0) // Second readback.
            expectVerified = true
        case .acceptedButIgnored:
            #expect(f.engine.isRelocatingFullscreen)
            #expect(f.repeatedRequests == 1)
            f.time.advance(to: 5.3)
            #expect(f.engine.isRelocatingFullscreen)
            f.time.advance(to: 5.4) // Fourth and last readback.
            #expect(f.repeatedRequests == FullscreenVerification.entryReadbacks - 1)
        default:
            // Unknown, minimized, or fullscreen elsewhere is a result: no repeated request.
            #expect(f.repeatedRequests == 0)
        }
        #expect(!f.engine.isRelocatingFullscreen)
        if expectVerified {
            #expect(f.messages.contains { $0.contains("phase=verifiedFullscreen") })
            #expect(f.messages.contains { $0.contains("pending=0") && $0.contains("verified=1") && $0.contains("quarantined=0") })
            #expect(!f.messages.contains { $0.contains("phase=failedFinalState") })
        } else {
            #expect(!f.messages.contains { $0.contains("phase=verifiedFullscreen") })
            #expect(f.messages.contains { $0.contains("phase=failedFinalState") })
            #expect(f.messages.contains { $0.contains("pending=0") && $0.contains("failed=1") && $0.contains("quarantined=1") })
            try f.assertPreservedAfterAutomaticCapture()
        }
    }

    /// The recorded failure: the entry request is made while the exit transition still runs,
    /// is accepted and then dropped; the window stays windowed on the target display.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func entryRequestDroppedDuringExitIsRepeatedAndVerified(windowLeftTarget: Bool) async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        f.restore()
        f.time.advance(to: 0.25) // Exit read and window moved.
        f.engine.queue.sync { f.ax.applyFullscreen = false }
        f.time.advance(to: 0.56) // First entry request: accepted, not applied.
        #expect(f.messages.contains { $0.contains("phase=appliedFullscreenRequest") })
        let writesBefore = f.engine.queue.sync { () -> Int in
            f.ax.applyFullscreen = true // The transition has ended.
            if windowLeftTarget { f.ax.frame = f.other.frame }
            return f.ax.frameWrites
        }
        f.time.advance(to: 1.8)
        #expect(f.engine.isRelocatingFullscreen)
        #expect(f.repeatedRequests == 1)
        #expect(f.engine.queue.sync { f.ax.frameWrites } == writesBefore + (windowLeftTarget ? 1 : 0))
        f.time.advance(to: 3.0)
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.repeatedRequests == 1)
        #expect(f.messages.contains { $0.contains("phase=verifiedFullscreen") })
        #expect(!f.messages.contains { $0.contains("phase=failedFinalState") })
        #expect(f.engine.queue.sync { f.ax.fullscreen && f.ax.frame == f.target.visibleFrame })
        try f.assertPreservedAfterAutomaticCapture(expectedQuarantine: 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func refusedRepeatedRequestEndsTheOperationAsFailed() async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        f.restore()
        f.time.advance(to: 0.25)
        f.engine.queue.sync { f.ax.applyFullscreen = false }
        f.time.advance(to: 0.56)
        f.engine.queue.sync { f.ax.acceptFullscreen = false }
        f.time.advance(to: 1.8)
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.repeatedRequests == 0)
        #expect(f.messages.contains { $0.contains("phase=failedReentryRequest") })
        #expect(f.messages.last { $0.contains("phase=result") }?.contains("failed=1") == true)
        try f.assertPreservedAfterAutomaticCapture()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func immediateRequestFailureRemainsFailedInAggregate(exitFailure: Bool) async throws {
        let f = try ResultFixture()
        defer { f.close() }
        await f.ready()
        if exitFailure { f.engine.queue.sync { f.ax.acceptFullscreen = false } }
        f.restore()
        if !exitFailure {
            f.time.advance(to: 0.25)
            f.engine.queue.sync { f.ax.acceptFullscreen = false }
            f.time.advance(to: 0.56)
        }
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.messages.last { $0.contains("phase=result") }?.contains("failed=1") == true)
        #expect(!f.messages.contains { $0.contains("phase=verifiedFullscreen") })
        try f.assertPreservedAfterAutomaticCapture()
    }

    @Test(.timeLimit(.minutes(1)))
    func windowedToFullscreenDoesNotCountGeometryAsRestored() async throws {
        let f = try ResultFixture(initiallyFullscreen: false)
        defer { f.close() }
        await f.ready()
        f.restore()
        #expect(f.messages.contains { $0.contains("pending=1") && $0.contains("applied=0") })
        f.time.advance(to: 0.31)
        // The window never becomes fullscreen, however often the request is repeated.
        f.engine.queue.sync { f.ax.fullscreen = false; f.ax.applyFullscreen = false }
        f.time.advance(to: 1.6)
        #expect(f.engine.isRelocatingFullscreen)
        f.time.advance(to: 5.2)
        #expect(!f.engine.isRelocatingFullscreen)
        #expect(f.repeatedRequests == FullscreenVerification.entryReadbacks - 1)
        #expect(f.messages.last { $0.contains("phase=result") }?.contains("failed=1") == true)
        try f.assertPreservedAfterAutomaticCapture()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func failedMaximizeNeverReportsSuccessOrSaves(initiallyFullscreen: Bool) async throws {
        let f = try ResultFixture(initiallyFullscreen: initiallyFullscreen)
        defer { f.close() }
        await f.ready()
        let original = try Data(contentsOf: f.store.url)
        f.engine.queue.sync {
            f.ax.frame = Frame(x: 1100, y: 50, width: 500, height: 400)
            f.ax.applyFrame = false
        }
        await f.status.performing({
            f.engine.maximizeFrontmostWindow(f.env)
            f.engine.queue.sync {}
            f.time.advance(to: 0.3)
        }, accepting: { $0.hasPrefix("Maximize unverified") })
        #expect(!f.status.values.contains { $0.hasPrefix("Maximized window") })
        #expect(try Data(contentsOf: f.store.url) == original)
        try f.assertPreservedAfterAutomaticCapture()
    }
}

struct RestoreProgressTests {
    @Test
    func oneFailureCannotBeOverwrittenByAnotherPendingOrVerifiedWindow() {
        let progress = RestoreProgress(epoch: 1)
        let first = UUID(), second = UUID()
        progress.schedule(first)
        progress.schedule(second)
        progress.finish(first, verified: false)
        #expect(progress.pending == 1)
        #expect(progress.failed == 1)
        #expect(progress.verified == 0)
        progress.applied(second)
        progress.finish(second, verified: true)
        progress.finish(first, verified: true) // Duplicate completion cannot erase failure.
        #expect(progress.pending == 0)
        #expect(progress.failed == 1)
        #expect(progress.verified == 1)
        #expect(progress.message.contains("failed 1"))
    }
}
