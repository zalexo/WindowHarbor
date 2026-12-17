import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

@MainActor
struct SpaceMetadataMonitorTests {
    @Test(.timeLimit(.minutes(1)))
    func stoppingDiscardsPendingReadAndOldCompletionBeforeResume() async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let monitor = SpaceMetadataMonitor { _ in
            calls.withLock { $0 += 1 }
            return .missing
        }
        let environment = Environment(displays: [])
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        ProfileWork.queue.async { held.signal(); _ = release.wait(timeout: .now() + 3) }
        #expect(held.wait(timeout: .now() + 2) == .success)
        monitor.request(environment: environment) { _ in Issue.record("Stopped result delivered") }
        monitor.request(environment: environment) { _ in Issue.record("Pending read survived stop") }
        monitor.stop()
        monitor.request(environment: environment) { _ in Issue.record("Stopped request accepted") }
        release.signal()
        await withCheckedContinuation { continuation in
            ProfileWork.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
        #expect(calls.withLock { $0 } == 1)
        monitor.resume()
        await withCheckedContinuation { continuation in
            monitor.request(environment: environment) { result in
                #expect(result == .missing)
                continuation.resume()
            }
        }
        #expect(calls.withLock { $0 } == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func fileWorkIsAsynchronousAndBurstKeepsOnlyTheLatestPendingRequest() async {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let monitor = SpaceMetadataMonitor { environment in
            dispatchPrecondition(condition: .onQueue(ProfileWork.queue))
            #expect(!Thread.isMainThread)
            let id = environment.displays[0].id
            calls.withLock { $0.append(id) }
            return .records(fullscreen: id == "last" ? 7 : 1, displays: 3, incomplete: 0)
        }
        func env(_ id: String) -> Environment {
            Environment(displays: [Display(id: id, name: "Fixture", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                          visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))])
        }
        let result: SpaceMetadataObservation = await withCheckedContinuation { continuation in
            let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            ProfileWork.queue.async {
                held.signal()
                _ = release.wait(timeout: .now() + 3)
            }
            #expect(held.wait(timeout: .now() + 2) == .success)
            monitor.request(environment: env("first")) { _ in Issue.record("Superseded result delivered") }
            monitor.request(environment: env("middle")) { _ in Issue.record("Superseded result delivered") }
            monitor.request(environment: env("last")) {
                #expect(Thread.isMainThread)
                continuation.resume(returning: $0)
            }
            #expect(calls.withLock { $0.isEmpty }) // Requests returned while IO is held.
            release.signal() // Never yield main with the shared profile queue held.
        }
        #expect(result == .records(fullscreen: 7, displays: 3, incomplete: 0))
        #expect(calls.withLock { $0 } == ["first", "last"])
        withExtendedLifetime(monitor) {}
    }
}
