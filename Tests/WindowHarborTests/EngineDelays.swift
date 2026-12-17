import Foundation
import os

/// Virtual time for the delayed work of an Engine: the capture after the learning cooldown, the
/// debounce of a requested capture and the delayed restore check. Nothing here waits for the
/// clock on the wall, so the speed of the machine cannot change what a test sees. Work without
/// a delay goes straight to its queue; the rest runs only when the test moves time forward.
final class EngineDelays: Sendable {
    private struct Step: @unchecked Sendable {
        let deadline: TimeInterval
        let queue: DispatchQueue
        let work: DispatchWorkItem
    }
    private let state = OSAllocatedUnfairLock(initialState: (now: TimeInterval(0), pending: [Step]()))

    func schedule(queue: DispatchQueue, delay: TimeInterval, work: DispatchWorkItem) {
        guard delay > 0 else { queue.async(execute: work); return }
        state.withLockUnchecked { $0.pending.append(Step(deadline: $0.now + delay, queue: queue, work: work)) }
    }

    /// Runs the work that falls due, in order, and returns when it is done. Call it off the
    /// Engine queue. Cancelled work does not run.
    func advance(by interval: TimeInterval) {
        let end = state.withLockUnchecked { $0.now + interval }
        while let step = next(until: end) { step.queue.sync(execute: step.work) }
        state.withLockUnchecked { $0.now = end }
    }

    private func next(until end: TimeInterval) -> Step? {
        state.withLockUnchecked { state in
            guard let index = state.pending.indices.filter({ state.pending[$0].deadline <= end })
                .min(by: { state.pending[$0].deadline < state.pending[$1].deadline }) else { return nil }
            let step = state.pending.remove(at: index)
            state.now = step.deadline
            return step
        }
    }
}
