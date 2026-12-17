import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

private final class TerminationRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    var scans = 0
    var stops = 0
    func configureMessagingTimeout() {}
    func stopObserving() { stops += 1 }
    func scan(observation: TraceObservation) -> [LiveWindow] { scans += 1; return windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map(\.identity.sessionID)) }
    func scanningWindowCount() -> Int? { nil }
}

@MainActor
private final class TerminationFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let registry = TerminationRegistry()
    let ax = FullscreenStubAX(pid: -920)
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 100))
    let events = OSAllocatedUnfairLock(initialState: [String]())
    let queued = DispatchSemaphore(value: 0)
    let io = DispatchQueue(label: "test.termination.profile")
    let environment: Environment
    let store: ProfileStore
    var engine: Engine!

    init() throws {
        let frame = Frame(x: 0, y: 0, width: 1000, height: 800)
        environment = Environment(displays: [Display(id: "fixture", name: "Fixture", frame: frame, visibleFrame: frame)])
        store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        var database = ProfileDatabase()
        database.profiles[environment.key] = Profile(environment: environment, placements: [])
        try store.save(database); try store.save(database)
        ax.fullscreen = false
        registry.windows = [LiveWindow(element: ax.element,
            identity: WindowIdentity(sessionID: UUID(), bundleID: "example.termination"), pid: -920, launchDate: nil)]
        let events = events, clock = clock, queued = queued, io = io
        engine = Engine(profileURL: store.url, profileQueue: io, registry: registry, accessibilityTrusted: { true },
                        trace: { event in
                            if event.message.contains("outcome=queued") { queued.signal() }
                            io.async { events.withLock { $0.append(event.message) } }
                        }, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                        scheduleWork: EngineDelays().schedule,
                        runningLaunches: { [] })
    }

    func ready() async {
        await withCheckedContinuation { continuation in
            engine.onStatus = { message in
                if message == "Monitoring windows" {
                    self.engine.onStatus = nil
                    continuation.resume()
                }
            }
            engine.freeze()
            engine.settle(environment)
        }
        engine.queue.sync { clock.withLock { $0 = $0.addingTimeInterval(20) } }
        io.sync {}
    }

    func prepare(stop: @escaping () -> Void = {}) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            engine.prepareForTermination(stopProducers: stop) { continuation.resume(returning: $0) }
        }
    }

    func close() {
        engine.setPaused(true)
        engine.queue.sync {}; io.sync {}; engine.queue.sync {}; io.sync {}
        try? FileManager.default.removeItem(at: folder)
    }
}

@Suite(.serialized) @MainActor
struct EngineTerminationTests {
    @Test(.timeLimit(.minutes(1)))
    func acceptedSaveAndAcknowledgementTraceFinishBeforeBothTerminationReplies() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        let original = try Data(contentsOf: f.store.url)
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        f.io.async { held.signal(); _ = release.wait(timeout: .now() + 5) }
        #expect(held.wait(timeout: .now() + 2) == .success)
        f.engine.requestCapture(manual: true, delay: 0)
        #expect(f.queued.wait(timeout: .now() + 2) == .success)
        f.engine.queue.sync {}
        var stops = 0, replies = 0
        await withCheckedContinuation { continuation in
            let finished: (Result<Void, Error>) -> Void = { result in
                #expect(Thread.isMainThread)
                if case .failure(let error) = result { Issue.record("Unexpected failure: \(error)") }
                #expect(f.events.withLock { $0.contains { $0.contains("outcome=saved") } })
                replies += 1
                if replies == 2 { continuation.resume() }
            }
            f.engine.prepareForTermination(stopProducers: {
                stops += 1
                // A second main-queue turn proves no blocking wait is used by drain.
                DispatchQueue.main.async {
                    #expect(replies == 0)
                    release.signal()
                }
            }, completion: finished)
            f.engine.prepareForTermination(stopProducers: { Issue.record("Producers stopped twice") }, completion: finished)
        }
        #expect(stops == 1)
        #expect(f.engine.queue.sync { f.registry.stops } == 1)
        #expect(try Data(contentsOf: f.store.url) != original)
        #expect(try Data(contentsOf: f.store.url.appendingPathExtension("backup")) == original)
        let saved = try Data(contentsOf: f.store.url)
        let scans = f.engine.queue.sync { f.registry.scans }
        let events = f.events.withLock { $0 }
        f.engine.requestCapture(manual: true, delay: 0)
        f.engine.restoreNow(f.environment)
        f.engine.setPaused(false)
        f.engine.reconcile(f.environment)
        f.engine.freeze(); f.engine.settle(f.environment)
        _ = await f.prepare()
        f.engine.queue.sync {}; f.io.sync {}
        #expect(f.engine.queue.sync { f.registry.scans } == scans)
        #expect(f.events.withLock { $0 } == events)
        #expect(try Data(contentsOf: f.store.url) == saved)
        let recovery = await withCheckedContinuation { continuation in
            f.engine.recoverProfileFromBackup { continuation.resume(returning: $0) }
        }
        if case .success = recovery { Issue.record("Recovery admitted during termination") }
    }

    @Test(.timeLimit(.minutes(1)))
    func busyRefusalDoesNotStopSourcesAndCanBeRetriedAfterSettling() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        let original = try Data(contentsOf: f.store.url)
        f.engine.freeze()
        let refused = await f.prepare { Issue.record("Sources stopped during busy refusal") }
        if case .success = refused { Issue.record("Transition admitted termination") }
        #expect(f.engine.queue.sync { f.registry.stops } == 0)
        #expect(try Data(contentsOf: f.store.url) == original)
        await f.ready()
        let accepted = await f.prepare()
        if case .failure(let error) = accepted { Issue.record("Retry failed: \(error)") }
    }

    @Test(.timeLimit(.minutes(1)))
    func failedAcceptedWriteCancelsTerminationAndSuccessfulSaveAllowsRetry() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        let original = try Data(contentsOf: f.store.url)
        let backup = f.store.url.appendingPathExtension("backup")
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        f.engine.requestCapture(manual: true, delay: 0)
        #expect(f.queued.wait(timeout: .now() + 2) == .success)
        let refused = await f.prepare()
        if case .success = refused { Issue.record("Failed profile write allowed termination") }
        #expect(try Data(contentsOf: f.store.url) == original)
        try FileManager.default.removeItem(at: backup)
        try original.write(to: backup)
        // No forced Save is performed by shutdown; this explicit new command is required.
        f.engine.requestCapture(manual: true, delay: 0)
        #expect(f.queued.wait(timeout: .now() + 2) == .success)
        let accepted = await f.prepare()
        if case .failure(let error) = accepted { Issue.record("Successful save did not clear failure: \(error)") }
        #expect(try f.store.load().profiles[f.environment.key]?.placements.count == 1)
    }

    /// Makes the next profile write fail: the backup cannot replace a folder.
    private func breakBackup(_ f: TerminationFixture) throws {
        let backup = f.store.url.appendingPathExtension("backup")
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
    }

    private func repairBackup(_ f: TerminationFixture) throws {
        try FileManager.default.removeItem(at: f.store.url.appendingPathExtension("backup"))
    }

    private func drain(_ f: TerminationFixture) {
        for _ in 0..<4 { f.engine.queue.sync {}; f.io.sync {} }
    }

    private func count(_ f: TerminationFixture, _ text: String) -> Int {
        f.events.withLock { $0.filter { $0.contains(text) }.count }
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedSaveStopsBlockingQuitOnceTheFileMatchesTheLayoutAgain() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        f.engine.requestCapture(manual: true, delay: 0); drain(f)
        f.engine.queue.sync { f.ax.frame.x = 300 }
        try breakBackup(f)
        f.engine.requestCapture(manual: true, delay: 0); drain(f)
        #expect(count(f, "outcome=saveFailed") == 1)
        if case .success = await f.prepare() { Issue.record("An unsaved layout allowed termination") }
        try repairBackup(f)
        // The window went back, so there is nothing to write and nothing to lose.
        f.engine.queue.sync { f.ax.frame.x = 20 }
        f.engine.requestCapture(manual: true, delay: 0); drain(f)
        if case .failure(let error) = await f.prepare() { Issue.record("Still blocked: \(error)") }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCaptureSkippedDuringAFailedSaveIsRetriedOnce() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        try breakBackup(f)
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        f.io.async { held.signal(); _ = release.wait(timeout: .now() + 5) }
        #expect(held.wait(timeout: .now() + 2) == .success)
        f.engine.requestCapture(manual: true, delay: 0)
        #expect(f.queued.wait(timeout: .now() + 2) == .success)
        let scans = f.engine.queue.sync { f.registry.scans }
        f.engine.requestCapture(manual: true, delay: 0)
        while f.engine.queue.sync(execute: { f.registry.scans }) == scans { try await Task.sleep(for: .milliseconds(5)) }
        release.signal()
        #expect(f.queued.wait(timeout: .now() + 3) == .success)
        drain(f)
        #expect(count(f, "outcome=saveFailed") == 2)
        // The retry fails too and does not start another.
        #expect(f.queued.wait(timeout: .now() + 1) == .timedOut)
    }

    @Test(.timeLimit(.minutes(1)))
    func pausingInTheMiddleOfAWindowMoveDoesNotBlockQuit() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        f.engine.maximizeFrontmostWindow(f.environment)
        while f.engine.queue.sync(execute: { f.ax.calls }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        if case .success = await f.prepare() { Issue.record("The move was not under way") }
        f.engine.setPaused(true); drain(f)
        if case .failure(let error) = await f.prepare() { Issue.record("Pause left the gate closed: \(error)") }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aPauseThatLandsOnASettleFinishesItUnlessTheDisplaysChangedAgain(changedAgain: Bool) async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        f.engine.queue.async { held.signal(); _ = release.wait(timeout: .now() + 5) }
        #expect(held.wait(timeout: .now() + 2) == .success)
        f.engine.freeze()
        f.engine.settle(f.environment)
        f.engine.setPaused(true)
        if changedAgain { f.engine.freeze(topologyBreak: true) }
        release.signal(); drain(f)
        #expect(count(f, "outcome=skippedPaused") == (changedAgain ? 0 : 1))
        #expect(count(f, "outcome=restored") == 0)
        let result = await f.prepare()
        switch result {
        case .success: if changedAgain { Issue.record("Quit during a display change") }
        case .failure(let error): if !changedAgain { Issue.record("Pause left the gate closed: \(error)") }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSettleInterruptedByAPauseIsNotFinishedAsPausedAfterResuming() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        f.engine.queue.async { held.signal(); _ = release.wait(timeout: .now() + 5) }
        #expect(held.wait(timeout: .now() + 2) == .success)
        f.engine.freeze()
        f.engine.settle(f.environment)
        f.engine.setPaused(true)
        f.engine.setPaused(false)
        release.signal(); drain(f)
        #expect(count(f, "outcome=skippedPaused") == 0)
        // Resuming settles by itself, as the menu command does.
        f.engine.freeze(); f.engine.settle(f.environment); drain(f)
        if case .failure(let error) = await f.prepare() { Issue.record("The gate stayed closed: \(error)") }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPausedSettleSaysItIsPaused() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        await f.ready()
        f.engine.setPaused(true); drain(f)
        // Let the status of the pause itself reach main before listening.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let statuses = OSAllocatedUnfairLock(initialState: [String]())
        f.engine.onStatus = { text in statuses.withLock { $0.append(text) } }
        f.engine.freeze(); f.engine.settle(f.environment); drain(f)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(statuses.withLock { $0 } == ["Waiting for displays to settle…", "Automatic learning and restore paused"])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreadableProfileKeepsSayingSoAndSaveAnswers() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        let damaged = f.folder.appendingPathComponent("damaged.json")
        try Data("{".utf8).write(to: damaged)
        let io = f.io
        let engine = Engine(profileURL: damaged, profileQueue: io, registry: f.registry, accessibilityTrusted: { true },
                            fullscreenAX: f.ax.adapter, scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] })
        func settleDown() async {
            for _ in 0..<4 { engine.queue.sync {}; io.sync {} }
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        let statuses = OSAllocatedUnfairLock(initialState: [String]())
        await settleDown()
        engine.onStatus = { text in statuses.withLock { $0.append(text) } }
        engine.freeze(); engine.settle(f.environment); await settleDown()
        #expect(statuses.withLock { $0.last } == "Profile read failed — file preserved")
        engine.requestCapture(manual: true, delay: 0); await settleDown()
        #expect(statuses.withLock { $0.last }?.hasPrefix("Save unavailable") == true)
        engine.setPaused(true); engine.setPaused(false); await settleDown()
        #expect(statuses.withLock { $0.last } == "Profile read failed — file preserved")
        #expect(try Data(contentsOf: damaged) == Data("{".utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func restoreNowWhilePausedPutsAFullscreenWindowBackIntoFullscreen() async throws {
        let f = try TerminationFixture()
        defer { f.close() }
        var database = try f.store.load()
        database.profiles[f.environment.key]?.placements = [Placement(
            window: f.registry.windows[0].identity, displayID: "fixture",
            normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)]
        let url = f.folder.appendingPathComponent("paused.json")
        try ProfileStore(url: url).save(database)
        let io = f.io, clock = f.clock
        let engine = Engine(profileURL: url, profileQueue: io, registry: f.registry, accessibilityTrusted: { true },
                            now: { clock.withLock { $0 } }, fullscreenAX: f.ax.adapter,
                            scheduleFullscreen: { queue, _, work in queue.async(execute: work) },
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] })
        func settleDown() { for _ in 0..<12 { engine.queue.sync {}; io.sync {} } }
        settleDown(); engine.freeze(); engine.settle(f.environment); settleDown()
        engine.setPaused(true); settleDown()
        #expect(engine.queue.sync { f.ax.fullscreen } == false)
        engine.restoreNow(f.environment); settleDown()
        #expect(engine.queue.sync { f.ax.fullscreen })
        let result = await withCheckedContinuation { done in
            engine.prepareForTermination { done.resume(returning: $0) }
        }
        if case .failure(let error) = result { Issue.record("The finished command left the gate closed: \(error)") }
    }
}
