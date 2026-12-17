import Foundation
import HarborCore
import Testing
import os
@testable import WindowHarbor

@MainActor
struct TopologyRecordingPipelineTests {
    private func start(_ pipeline: TopologyRecordingPipeline) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            pipeline.start {
                #expect(Thread.isMainThread)
                continuation.resume(returning: $0)
            }
        }
    }
    /// A main barrier followed by an IO barrier, without synchronously waiting for main.
    private func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                ProfileWork.queue.async { continuation.resume() }
            }
        }
    }
    private func returned(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 2) == .success
    }
    private func events(_ url: URL) throws -> [TopologyEvent] {
        try Data(contentsOf: url).split(separator: 0x0A).map {
            try JSONDecoder().decode(TopologyEvent.self, from: Data($0))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func blockedIOAndMainDoNotBlockCallbackAndOverflowIsReportedInOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = TopologyLogStore(directoryURL: root)
        defer { ProfileWork.queue.sync {}; try? FileManager.default.removeItem(at: root) }
        let time = OSAllocatedUnfairLock(initialState: 42.0)
        let pipeline = TopologyRecordingPipeline(store: store, maxPending: 3, clock: { time.withLock { $0 } }, sample: { event in
            #expect(Thread.isMainThread)
            event.vendor = 123
        }, reportError: { _ in Issue.record("Unexpected write failure") })
        try await start(pipeline).get()
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let callbackReturned = DispatchSemaphore(value: 0)
        ProfileWork.queue.async {
            held.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        #expect(returned(held))
        DispatchQueue.global().async {
            pipeline.recordDisplay(7, flags: 1)
            callbackReturned.signal()
        }
        // Main is synchronously occupied here; the callback must still return.
        #expect(returned(callbackReturned))
        pipeline.recordDisplay(7, flags: 1)
        pipeline.recordWorkspace("fixture.workspace")
        pipeline.recordDisplay(7, flags: 0) // Full queue: drop, but advance burst state.
        #expect(!FileManager.default.fileExists(atPath: store.logURL.path))
        time.withLock { $0 = 99 } // Sampling is later than callback receipt.
        release.signal()
        await drain()
        pipeline.recordDisplay(7, flags: 1)
        await drain()
        let rows = try events(store.logURL)
        #expect(rows.map(\.sequence) == [1, 2, 3, 5])
        #expect(rows.map(\.epoch) == [1, 1, 1, 2])
        #expect(rows.map(\.monotonicTime) == [42, 42, 42, 99])
        #expect(rows[0].sampledMonotonicTime == 99)
        #expect(rows[0].vendor == 123)
        #expect(rows[2].workspaceNotificationTime == 42)
        #expect(rows[2].sampledMonotonicTime == nil)
        #expect(rows.last?.droppedEventsBefore == 1)
        withExtendedLifetime(pipeline) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func writeFailureRunsOffMainAndDoesNotPreventLaterEvents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = TopologyLogStore(directoryURL: root)
        defer { ProfileWork.queue.sync {}; try? FileManager.default.removeItem(at: root) }
        let errors = DispatchSemaphore(value: 0)
        let pipeline = TopologyRecordingPipeline(store: store, sample: { _ in }, reportError: { _ in
            dispatchPrecondition(condition: .onQueue(ProfileWork.queue))
            #expect(!Thread.isMainThread)
            errors.signal()
        })
        try await start(pipeline).get()
        try FileManager.default.createDirectory(at: store.logURL, withIntermediateDirectories: true)
        pipeline.recordWorkspace("first")
        await drain()
        #expect(returned(errors))
        try FileManager.default.removeItem(at: store.logURL)
        pipeline.recordWorkspace("second")
        await drain()
        #expect(try events(store.logURL).map(\.sequence) == [2])
        withExtendedLifetime(pipeline) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func secondRecorderCannotRotateTheSameJournal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = TopologyLogStore(directoryURL: root)
        defer { ProfileWork.queue.sync {}; try? FileManager.default.removeItem(at: root) }
        let first = TopologyRecordingPipeline(store: store, sample: { _ in }, reportError: { _ in })
        let second = TopologyRecordingPipeline(store: store, sample: { _ in }, reportError: { _ in })
        try await start(first).get()
        let result = await start(second)
        if case .success = result { Issue.record("A second recorder must not own the same journal") }
        second.recordWorkspace("must not write after failed startup")
        first.recordWorkspace("first")
        await drain()
        #expect(try events(store.logURL).count == 1)
        withExtendedLifetime(first) {}
    }
}
