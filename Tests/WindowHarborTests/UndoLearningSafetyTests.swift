import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class UndoTrace {
    var messages: [String] = [] // On Engine.queue, after startup IO has finished.
    var onEvent: ((String) -> Void)?
    func record(_ event: TraceEvent) {
        messages.append(event.message)
        onEvent?(event.message)
    }
}

@MainActor
private final class UndoFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let ax = FullscreenStubAX()
    let otherAX = FullscreenStubAX(pid: -1)
    let time = VirtualFullscreenTime()
    let registry = FullscreenStubRegistry()
    let status = FullscreenStatusProbe()
    let trace = UndoTrace()
    let delays = EngineDelays()
    let display = Display(id: "synthetic", name: "Synthetic", frame: Frame(x: 0, y: 0, width: 1200, height: 900),
                          visibleFrame: Frame(x: 0, y: 0, width: 1200, height: 900))
    let identity = WindowIdentity(sessionID: UUID(), bundleID: "example.undo", accessibilityID: "fixture-document-handle")
    let otherIdentity = WindowIdentity(sessionID: UUID(), bundleID: "example.other")
    let before = Frame(x: 20, y: 30, width: 300, height: 200)
    let desired = Frame(x: 480, y: 120, width: 360, height: 450)
    var engine: Engine!
    var wallNow = Date(timeIntervalSince1970: 100)
    var undoAvailable = false
    var env: Environment { Environment(displays: [display]) }
    var store: ProfileStore { ProfileStore(url: folder.appendingPathComponent("profiles.json")) }
    var backupURL: URL { store.url.appendingPathExtension("backup") }
    var window: LiveWindow { LiveWindow(element: ax.element, identity: identity, pid: 0, launchDate: nil) }

    init(mode: WindowMode = .floating, includeOther: Bool = false) throws {
        ax.frame = before
        ax.fullscreen = false
        otherAX.frame = Frame(x: 50, y: 100, width: 200, height: 200)
        otherAX.fullscreen = false
        registry.windows = [window]
        if includeOther {
            registry.windows.append(LiveWindow(element: otherAX.element, identity: otherIdentity, pid: -1, launchDate: nil))
        }
        var db = ProfileDatabase()
        db.profiles[env.key] = Profile(environment: env, placements: [Placement(
            window: identity, displayID: display.id, normalizedFrame: desired.normalized(in: display.visibleFrame), mode: mode)])
        try store.save(db)
        try store.save(db)
        let first = ax.adapter, other = otherAX.adapter, element = ax.element
        let adapter = FullscreenAX(
            focusedWindow: first.focusedWindow,
            frame: { (CFEqual($0, element) ? first : other).frame($0) },
            isFullscreen: { (CFEqual($0, element) ? first : other).isFullscreen($0) },
            setFullscreen: { (CFEqual($1, element) ? first : other).setFullscreen($0, $1) },
            setFrame: { (CFEqual($1, element) ? first : other).setFrame($0, $1) },
            pressFullscreenButton: { (CFEqual($0, element) ? first : other).pressFullscreenButton($0) },
            isMinimized: { (CFEqual($0, element) ? first : other).isMinimized($0) })
        let trace = self.trace
        engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                        trace: trace.record, now: { [unowned self] in self.wallNow },
                        fullscreenAX: adapter, scheduleFullscreen: time.schedule,
                        scheduleWork: delays.schedule)
        engine.onStatus = status.receive
        engine.onUndoAvailabilityChanged = { [weak self] in self?.undoAvailable = $0 }
    }

    func readyAndRestore() async {
        engine.freeze()
        await status.performing({ engine.settle(env) }, accepting: { $0 == "Monitoring windows" })
        await status.performing({ engine.restoreNow(env) }, accepting: { $0.hasPrefix("Applied geometry") })
        engine.queue.sync {}
    }

    func undo() async {
        await status.performing({ engine.undoLastRestore(env) }, accepting: { $0.hasPrefix("Undid geometry") })
        engine.queue.sync {}
    }

    func close() {
        engine.setPaused(true)
        engine.queue.sync { ax.onRead = nil; ax.onFrameRead = nil; trace.onEvent = nil }
        ProfileWork.queue.sync {}
        engine.queue.sync {}
        try? FileManager.default.removeItem(at: folder)
    }

    func capture(manual: Bool = false, reconcile: Bool = false) {
        let done = DispatchSemaphore(value: 0)
        engine.queue.sync {
            trace.onEvent = { message in
                if message.contains("outcome=") && !message.contains("outcome=queued") &&
                    message.contains("manual=\(manual)") { done.signal() }
            }
        }
        if reconcile {
            engine.reconcile(env)
            engine.queue.sync {}; engine.queue.sync {} // The reconcile, then the capture it requests.
            delays.advance(by: 0.6)
        }
        else { engine.requestCapture(manual: manual, delay: 0) }
        let captured = done.wait(timeout: .now() + 3)
        #expect(captured == .success)
        engine.queue.sync { trace.onEvent = nil }
        ProfileWork.queue.sync {}
        engine.queue.sync {}
    }

    func finishCooldown() { engine.queue.sync { wallNow = wallNow.addingTimeInterval(20) } }
    var messages: [String] { engine.queue.sync { trace.messages } }
}

@MainActor
struct UndoLearningSafetyTests {
    @Test(.timeLimit(.minutes(1)))
    func restoreUndoCooldownAndRepeatedReconcilePreserveProfileAndBackup() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        #expect(f.ax.frame.approximatelyEquals(f.desired))
        #expect(f.undoAvailable)
        let profile = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        await f.undo()
        #expect(f.ax.frame == f.before)
        #expect(!f.undoAvailable)
        f.finishCooldown()
        for _ in 0..<2 { f.capture(reconcile: true) }
        #expect(try Data(contentsOf: f.store.url) == profile)
        #expect(try Data(contentsOf: f.backupURL) == backup)
        #expect(f.messages.last { $0.contains("outcome=") }?.contains("updates=0") == true)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func explicitSaveReleasesHoldOnlyAfterSuccessfulWriteOrNoOp(needsWrite: Bool) async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        f.finishCooldown()
        if !needsWrite { f.engine.queue.sync { f.ax.frame = f.desired } }
        f.capture(manual: true)
        #expect(f.messages.last { $0.contains("outcome=") }?.contains(needsWrite ? "outcome=saved" : "outcome=unchanged") == true)
        let moved = Frame(x: 180, y: 90, width: 400, height: 300)
        f.engine.queue.sync { f.ax.frame = moved }
        f.capture()
        let placement = try #require(f.store.load().profiles[f.env.key]?.placements.first)
        #expect(placement.normalizedFrame == moved.normalized(in: f.display.visibleFrame))
    }

    @Test(.timeLimit(.minutes(1)))
    func failedSaveKeepsUndoHold() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        f.finishCooldown()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        // A directory at the backup destination makes atomic backup writing fail deterministically.
        try FileManager.default.removeItem(at: f.backupURL)
        try FileManager.default.createDirectory(at: f.backupURL, withIntermediateDirectories: false)
        f.capture(manual: true)
        #expect(f.messages.last { $0.contains("outcome=") }?.contains("outcome=saveFailed") == true)
        #expect(try Data(contentsOf: f.store.url) == original)
        try FileManager.default.removeItem(at: f.backupURL)
        try backup.write(to: f.backupURL)
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func saveCannotReleaseAnUnreadableWindow() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        f.finishCooldown()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.engine.queue.sync { f.ax.frameReadable = false }
        f.capture(manual: true)
        f.engine.queue.sync {
            f.ax.frameReadable = true
            f.ax.frame = Frame(x: 200, y: 50, width: 500, height: 300)
        }
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func holdSurvivesPauseAndResume() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.engine.setPaused(true)
        f.engine.setPaused(false)
        f.engine.queue.sync {}
        f.finishCooldown()
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func verifiedRebindTransfersTheUndoHoldToTheNewLiveUUID() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        f.finishCooldown()
        var replacement = f.identity
        replacement.sessionID = UUID()
        f.engine.queue.sync {
            f.ax.frame = f.desired // The conservative rebind needs mode/geometry agreement.
            f.registry.windows = [LiveWindow(element: f.ax.element, identity: replacement, pid: 0, launchDate: nil)]
        }
        f.capture()
        #expect(try f.store.load().profiles[f.env.key]?.placements.first?.window.sessionID == replacement.sessionID)
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.engine.queue.sync { f.ax.frame = f.before }
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func freezeDuringUndoReadPreventsFurtherWrites() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        let writes = f.ax.frameWrites
        f.engine.queue.sync { f.ax.onRead = { f.engine.freeze(topologyBreak: true) } }
        await f.status.performing({ f.engine.undoLastRestore(f.env) }, accepting: { $0.hasPrefix("Waiting for displays") })
        f.engine.queue.sync { f.ax.onRead = nil }
        #expect(f.ax.frameWrites == writes)
        #expect(f.ax.frame.approximatelyEquals(f.desired))
        #expect(!f.status.values.contains { $0.hasPrefix("Undid geometry") })
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledRestoreCannotReleaseAnExistingUndoHold() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        let writes = f.ax.frameWrites
        f.engine.queue.sync {
            f.ax.onFrameRead = {
                if f.ax.frameWrites > writes {
                    f.ax.onFrameRead = nil
                    f.engine.freeze(topologyBreak: true)
                }
            }
        }
        await f.status.performing({ f.engine.restoreNow(f.env) }, accepting: { $0.hasPrefix("Waiting for displays") })
        // The new environment pass skips a temporarily minimized window; it cannot verify a restore.
        f.engine.queue.sync { f.ax.minimized = true }
        await f.status.performing({ f.engine.settle(f.env) }, accepting: { $0.hasPrefix("Applied geometry") })
        f.engine.queue.sync { f.ax.minimized = false; f.ax.frame = f.before }
        f.finishCooldown()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func oldQueuedManualRequestCannotConfirmUndoPositions() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let stale = DispatchSemaphore(value: 0)
        f.engine.queue.sync { f.trace.onEvent = { if $0.contains("reason=staleConfirmation") { stale.signal() } } }
        f.engine.queue.async { started.signal(); release.wait() }
        #expect(started.wait(timeout: .now() + 2) == .success)
        f.engine.undoLastRestore(f.env)
        // Captures the old confirmation revision, but its registration runs after Undo.
        f.engine.requestCapture(manual: true, delay: 0)
        release.signal()
        #expect(stale.wait(timeout: .now() + 2) == .success)
        ProfileWork.queue.sync {}
        f.engine.queue.sync { f.trace.onEvent = nil }
        #expect(f.ax.frame == f.before)
        f.finishCooldown()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func saveAlreadyInFlightSettlesBeforeUndoAndCannotReleaseHold() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        f.finishCooldown()
        let saved = Frame(x: 240, y: 80, width: 420, height: 320)
        f.engine.queue.sync { f.ax.frame = saved }
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let queued = DispatchSemaphore(value: 0)
        f.engine.queue.sync { f.trace.onEvent = { if $0.contains("outcome=queued") { queued.signal() } } }
        ProfileWork.queue.async { started.signal(); release.wait() }
        #expect(started.wait(timeout: .now() + 2) == .success)
        // Do not await/yield main while the shared profile queue is held.
        f.engine.requestCapture(manual: true, delay: 0)
        #expect(queued.wait(timeout: .now() + 2) == .success)
        f.engine.undoLastRestore(f.env)
        f.engine.queue.sync {}
        #expect(f.ax.frame == saved) // Undo is waiting for storage without blocking the AX queue.
        release.signal()
        ProfileWork.queue.sync {}
        f.engine.queue.sync { f.trace.onEvent = nil }
        #expect(f.ax.frame == f.before)
        let placement = try #require(f.store.load().profiles[f.env.key]?.placements.first)
        #expect(placement.normalizedFrame == saved.normalized(in: f.display.visibleFrame))
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.finishCooldown()
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    enum Unavailable: CaseIterable { case rejectedWrite, unreadableMode, missingWindow }

    @Test(.timeLimit(.minutes(1)), arguments: Unavailable.allCases)
    func failedOrSkippedUndoStillProtectsTheSavedLayout(reason: Unavailable) async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        f.engine.queue.sync {
            f.ax.frame = Frame(x: 200, y: 50, width: 500, height: 300)
            switch reason {
            case .rejectedWrite: f.ax.applyFrame = false
            case .unreadableMode: f.ax.fullscreenReadable = false
            case .missingWindow: f.registry.windows = []
            }
        }
        await f.undo()
        f.engine.queue.sync { f.ax.applyFrame = true; f.ax.fullscreenReadable = true; f.registry.windows = [f.window] }
        f.finishCooldown()
        let original = try Data(contentsOf: f.store.url), backup = try Data(contentsOf: f.backupURL)
        f.capture()
        #expect(try Data(contentsOf: f.store.url) == original)
        #expect(try Data(contentsOf: f.backupURL) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func protectionIsPerWindowAndDoesNotBlockUnrelatedLearning() async throws {
        let f = try UndoFixture(includeOther: true)
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        f.finishCooldown()
        f.capture()
        let placements = try #require(f.store.load().profiles[f.env.key]?.placements)
        #expect(placements.count == 2)
        #expect(placements.first { $0.window.sessionID == f.identity.sessionID }?.normalizedFrame == f.desired.normalized(in: f.display.visibleFrame))
        #expect(placements.contains { $0.window.sessionID == f.otherIdentity.sessionID })
    }

    @Test(.timeLimit(.minutes(1)))
    func successfulRestoreReleasesUndoHold() async throws {
        let f = try UndoFixture()
        defer { f.close() }
        await f.readyAndRestore()
        await f.undo()
        await f.status.performing({ f.engine.restoreNow(f.env) }, accepting: { $0.hasPrefix("Applied geometry") })
        #expect(f.ax.frame.approximatelyEquals(f.desired))
        f.finishCooldown()
        let moved = Frame(x: 180, y: 90, width: 400, height: 300)
        f.engine.queue.sync { f.ax.frame = moved }
        f.capture()
        #expect(try f.store.load().profiles[f.env.key]?.placements.first?.normalizedFrame == moved.normalized(in: f.display.visibleFrame))
    }

    @Test(.timeLimit(.minutes(1)))
    func fullscreenOnlyRestoreDoesNotOfferGeometryUndo() async throws {
        let f = try UndoFixture(mode: .nativeFullScreen)
        defer { f.close() }
        await f.readyAndRestore()
        f.time.advance(to: 1.6)
        #expect(!f.undoAvailable)
        await f.status.performing({ f.engine.undoLastRestore(f.env) }, accepting: { $0.hasPrefix("Nothing to undo") })
        #expect(f.ax.fullscreen)
    }
}
