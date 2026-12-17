import Foundation
import Darwin
import HarborCore

/// Admission lock protects counters and enqueue order only; it never covers sampling or IO.
/// Main samples AppKit asynchronously, then the existing profile queue encodes/writes.
// Sendable: counters/admission are locked, sampling is main-only, storage/lease/error
// delivery are profile-queue-only. The injected clock must be safe on either thread.
final class TopologyRecordingPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var sequence: UInt64 = 0
    private var epoch: UInt64 = 0
    private var inBeginBurst = false
    private var pending = 0
    private var dropped: UInt64 = 0
    private let maxPending: Int
    private let store: TopologyLogStore
    private let clock: () -> Double
    private let sample: (inout TopologyEvent) -> Void
    private let reportError: (Error) -> Void
    // Accessed only on ProfileWork.queue, including release.
    private var lease: ProfileWriterLease?

    init(store: TopologyLogStore, maxPending: Int = 256,
         clock: @escaping () -> Double = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 },
         sample: @escaping (inout TopologyEvent) -> Void,
         reportError: @escaping (Error) -> Void) {
        self.store = store
        self.maxPending = max(1, maxPending)
        self.clock = clock
        self.sample = sample
        self.reportError = reportError
    }

    func start(completion: @escaping (Result<Void, Error>) -> Void) {
        ProfileWork.queue.async {
            let result = Result {
                self.lease = try ProfileWriterLease.acquire(for: self.store.logURL)
                try self.store.prepare()
                self.lock.lock()
                self.ready = true
                self.lock.unlock()
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func recordDisplay(_ display: UInt32, flags: UInt32) {
        submit(display: display, flags: flags, workspace: nil)
    }

    func recordWorkspace(_ name: String) {
        submit(display: nil, flags: nil, workspace: name)
    }

    private func submit(display: UInt32?, flags: UInt32?, workspace: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard ready else { return }
        let now = clock()
        if let flags {
            // kCGDisplayBeginConfigurationFlag (1 << 0).
            if flags & 1 != 0 {
                if !inBeginBurst { epoch += 1; inBeginBurst = true }
            } else { inBeginBurst = false }
        }
        sequence += 1
        guard pending < maxPending else { dropped += 1; return }
        pending += 1
        let event = TopologyEvent(monotonicTime: now, sequence: sequence, epoch: epoch,
                                  reconfigurationFlags: flags, runtimeDisplayID: display,
                                  workspaceNotification: workspace,
                                  workspaceNotificationTime: workspace == nil ? nil : now,
                                  droppedEventsBefore: dropped == 0 ? nil : dropped)
        dropped = 0
        // Enqueue under the short lock to keep mixed callback/main arrivals in order.
        DispatchQueue.main.async {
            var sampled = event
            if display != nil {
                self.sample(&sampled)
                sampled.sampledMonotonicTime = self.clock()
            }
            ProfileWork.queue.async { [sampled] in
                do { try self.store.append(sampled) }
                catch { self.reportError(error) }
                self.lock.lock()
                self.pending -= 1
                self.lock.unlock()
            }
        }
    }

    deinit {
        // Closing the lease descriptor is file IO as well.
        let retainedLease = lease
        ProfileWork.queue.async { withExtendedLifetime(retainedLease) {} }
    }
}
