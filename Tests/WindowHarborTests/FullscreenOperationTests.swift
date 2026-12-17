import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

struct FullscreenOperationTests {
    @Test(arguments: [true, false])
    func concurrentCompletionsWaitForEveryOwner(firstFinishesFirst: Bool) {
        var operations = FullscreenOperations()
        var gate = LearningGate()
        let first = operations.begin(epoch: 1, generation: gate.begin())
        let second = operations.begin(epoch: 1, generation: gate.begin())
        let order = firstFinishesFirst ? [first, second] : [second, first]
        #expect(operations.finish(order[0], currentEpoch: 1) == .pending)
        #expect(operations.finish(order[0], currentEpoch: 1) == .ignored)
        #expect(operations.count == 1)
        #expect(gate.isTransitioning)
        guard case .finished(let generation) = operations.finish(order[1], currentEpoch: 1) else {
            Issue.record("The last owner must finish the shared suspension")
            return
        }
        let now = Date(timeIntervalSince1970: 100)
        #expect(generation == second.generation)
        let finished = gate.finish(generation: generation, now: now)
        #expect(finished)
        #expect(!gate.canLearn(at: now))
        #expect(gate.canLearn(at: now.addingTimeInterval(5)))
        #expect(operations.finish(order[1], currentEpoch: 1) == .ignored)
    }

    @Test
    func cancelledOrWrongEpochCompletionCannotRemoveCurrentOwner() {
        var operations = FullscreenOperations()
        let old = operations.begin(epoch: 1, generation: 1)
        #expect(operations.finish(old, currentEpoch: 2) == .ignored)
        #expect(operations.count == 1)
        operations.cancelAll()
        // Even reuse of epoch and generation does not reuse operation identity.
        let current = operations.begin(epoch: 1, generation: 1)
        #expect(old != current)
        #expect(operations.finish(old, currentEpoch: 1) == .ignored)
        #expect(operations.contains(current, currentEpoch: 1))
        #expect(operations.finish(current, currentEpoch: 1) == .finished(generation: 1))
    }
}

final class FullscreenStubRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var scans = 0
    var windows: [LiveWindow] = []
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { scans += 1; return windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map { $0.identity.sessionID }) }
    func scanningWindowCount() -> Int? { nil }
}

/// Accessed synchronously by the test and on Engine.queue, never concurrently.
final class VirtualFullscreenTime {
    struct Step {
        let deadline: TimeInterval
        let queue: DispatchQueue
        let work: () -> Void
        func run() { queue.sync(execute: work) }
    }
    var now: TimeInterval = 0
    var pending: [Step] = []
    func schedule(queue: DispatchQueue, delay: TimeInterval, work: @escaping () -> Void) {
        pending.append(Step(deadline: now + delay, queue: queue, work: work))
    }
    func advance(to deadline: TimeInterval) {
        while let index = pending.indices.filter({ pending[$0].deadline <= deadline })
            .min(by: { pending[$0].deadline < pending[$1].deadline }) {
            let step = pending.remove(at: index)
            now = step.deadline
            step.run()
        }
        now = deadline
    }
}

final class FullscreenStubAX {
    // Handle creation performs no AX IPC. All reads and writes below are closures.
    let element: AXUIElement
    init(pid: pid_t = 0) { element = AXUIElementCreateApplication(pid) }
    var fullscreen = true
    var frame = Frame(x: 20, y: 20, width: 500, height: 400)
    var calls = 0
    var frameWrites = 0
    var onRead: (() -> Void)?
    var onFrameRead: (() -> Void)?
    var acceptFullscreen = true
    var applyFullscreen = true
    var acceptFrame = true
    var applyFrame = true
    var minimized: Bool? = false
    var frameReadable = true
    var fullscreenReadable = true
    var adapter: FullscreenAX {
        FullscreenAX(focusedWindow: { _ in self.calls += 1; return self.element },
                     frame: { _ in
                         self.calls += 1
                         self.onFrameRead?()
                         return self.frameReadable ? self.frame : nil
                     },
                     isFullscreen: { _ in
                         self.calls += 1
                         self.onRead?()
                         return self.fullscreenReadable ? self.fullscreen : nil
                     },
                     setFullscreen: { value, _ in
                         self.calls += 1
                         if self.applyFullscreen && self.acceptFullscreen { self.fullscreen = value }
                         return self.acceptFullscreen
                     },
                     setFrame: { frame, _ in
                         self.calls += 1
                         self.frameWrites += 1
                         if self.applyFrame && self.acceptFrame { self.frame = frame }
                         return self.acceptFrame
                     },
                     pressFullscreenButton: { _ in self.calls += 1; return true },
                     isMinimized: { _ in self.minimized })
    }
}

@MainActor
final class FullscreenStatusProbe {
    var values: [String] = []
    private var accept: ((String) -> Bool)?
    private var continuation: CheckedContinuation<Void, Never>?
    func receive(_ value: String) {
        values.append(value)
        guard accept?(value) == true else { return }
        accept = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume()
    }
    func performing(_ action: () -> Void, accepting: @escaping (String) -> Bool) async {
        await withCheckedContinuation { next in
            accept = accepting
            continuation = next
            action()
        }
    }
}

@MainActor
struct EngineFullscreenSafetyTests {
    enum DelayedStage: CaseIterable { case exitPoll, reentry, completion }

    @Test(.timeLimit(.minutes(1)), arguments: DelayedStage.allCases)
    func cancelledRestoreStepCannotTouchNewMaximize(stage: DelayedStage) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("profiles.json")
        try ProfileStore(url: url).save(ProfileDatabase())
        let ax = FullscreenStubAX()
        let time = VirtualFullscreenTime()
        let frame = Frame(x: 0, y: 0, width: 1440, height: 900)
        let display = Display(id: "synthetic", name: "Synthetic", frame: frame, visibleFrame: frame)
        let env = Environment(displays: [display])
        let window = LiveWindow(element: ax.element,
                                identity: WindowIdentity(sessionID: UUID(), bundleID: "example.app"),
                                pid: 0, launchDate: nil)
        let engine = Engine(profileURL: url, registry: FullscreenStubRegistry(),
                            accessibilityTrusted: { true }, trace: { _ in },
                            fullscreenAX: ax.adapter, scheduleFullscreen: time.schedule,
                            scheduleWork: EngineDelays().schedule)
        defer { engine.setPaused(true); engine.queue.sync {} }
        // Enter the production workflow directly, avoiding unrelated live AX enumeration.
        engine.queue.sync {
            if stage == .exitPoll {
                engine.relocateFullscreenWindow(window: window, targetDisplay: display,
                                                fromDisplayID: nil,
                                                environment: env, token: 0)
            } else {
                engine.completeFullscreenRestoreAfterMove(window: window, targetDisplay: display,
                                                fromDisplayID: nil, environment: env, token: 0)
            }
        }
        if stage == .completion { time.advance(to: 0.3) }
        let oldCallback = try #require(time.pending.first)
        time.advance(to: oldCallback.deadline - 0.01)
        engine.freeze(topologyBreak: true)
        engine.queue.sync { ax.fullscreen = true }
        engine.maximizeFrontmostWindow(env)
        engine.queue.sync {}
        let callsBeforeStale = ax.calls
        time.advance(to: oldCallback.deadline)
        oldCallback.run()
        #expect(ax.calls == callsBeforeStale)
        #expect(engine.isRelocatingFullscreen)
        #expect(time.pending.count == 1) // Only the new owner's poll remains.
        time.advance(to: oldCallback.deadline + 1.5)
        #expect(!engine.isRelocatingFullscreen)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func staleAndRepeatedCallbacksCannotFinishNewOperation(topologyBreak: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("profiles.json")
        let store = ProfileStore(url: url)
        try store.save(ProfileDatabase())
        let original = try Data(contentsOf: url)
        let registry = FullscreenStubRegistry()
        let ax = FullscreenStubAX()
        let time = VirtualFullscreenTime()
        let probe = FullscreenStatusProbe()
        var wallNow = Date(timeIntervalSince1970: 100)
        let displayFrame = Frame(x: 0, y: 0, width: 1440, height: 900)
        let env = Environment(displays: [Display(id: "synthetic", name: "Synthetic",
                                                frame: displayFrame, visibleFrame: displayFrame)])
        let engine = Engine(profileURL: url, registry: registry, accessibilityTrusted: { true },
                            trace: { _ in }, now: { wallNow },
                            fullscreenAX: ax.adapter, scheduleFullscreen: time.schedule,
                            scheduleWork: EngineDelays().schedule)
        engine.onStatus = probe.receive
        defer { engine.setPaused(true); engine.queue.sync {} }
        engine.freeze()
        await probe.performing({ engine.settle(env) }, accepting: { $0 == "New display setup — learning after cooldown" })
        engine.maximizeFrontmostWindow(env)
        engine.queue.sync {}
        #expect(engine.isRelocatingFullscreen)
        let oldCallback = try #require(time.pending.first)
        time.advance(to: 0.1)
        if topologyBreak {
            engine.freeze(topologyBreak: true)
        } else {
            engine.setPaused(true)
            engine.setPaused(false)
        }
        engine.queue.sync { ax.fullscreen = true }
        engine.maximizeFrontmostWindow(env)
        engine.queue.sync {}
        let callsBeforeStale = ax.calls
        time.advance(to: 0.25) // Only the cancelled operation is due.
        oldCallback.run() // Deliberately deliver it twice.
        #expect(ax.calls == callsBeforeStale)
        #expect(ax.frameWrites == 0)
        #expect(engine.isRelocatingFullscreen)
        // Withhold the new owner's callback beyond any old 5 s cooldown.
        // Save must still be blocked by active ownership, not merely by the clock.
        engine.queue.sync { wallNow = wallNow.addingTimeInterval(10) }
        await probe.performing({ engine.requestCapture(manual: true) }, accepting: {
            $0.hasPrefix("Save unavailable")
        })
        #expect(registry.scans == 0)
        #expect(try Data(contentsOf: url) == original)
        let currentCallback = try #require(time.pending.first)
        time.advance(to: 0.36)
        #expect(ax.frameWrites == 1)
        #expect(engine.isRelocatingFullscreen)
        time.advance(to: 1.56)
        #expect(!engine.isRelocatingFullscreen)
        let callsAfterFinish = ax.calls
        currentCallback.run()
        oldCallback.run()
        #expect(ax.calls == callsAfterFinish)
        #expect(!engine.isRelocatingFullscreen)
    }

    @Test(.timeLimit(.minutes(1)))
    func freezeDuringAXReadStopsRemainingWrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("profiles.json")
        try ProfileStore(url: url).save(ProfileDatabase())
        let ax = FullscreenStubAX()
        let time = VirtualFullscreenTime()
        let frame = Frame(x: 0, y: 0, width: 1440, height: 900)
        let env = Environment(displays: [Display(id: "synthetic", name: "Synthetic",
                                                frame: frame, visibleFrame: frame)])
        let engine = Engine(profileURL: url, registry: FullscreenStubRegistry(),
                            accessibilityTrusted: { true }, trace: { _ in },
                            fullscreenAX: ax.adapter, scheduleFullscreen: time.schedule,
                            scheduleWork: EngineDelays().schedule)
        defer { engine.setPaused(true); engine.queue.sync { ax.onRead = nil } }
        engine.maximizeFrontmostWindow(env)
        engine.queue.sync { ax.onRead = { engine.freeze(topologyBreak: true) } }
        time.advance(to: 0.25)
        engine.queue.sync {}
        #expect(ax.frameWrites == 0)
        #expect(!engine.isRelocatingFullscreen)
        #expect(time.pending.isEmpty)
    }
}
