import Foundation
import HarborCore

/// Main owns request state; immutable reader executes on the existing profile queue.
/// Coalesces to one in-flight and one latest pending read, with no timer or AX calls.
final class SpaceMetadataMonitor: @unchecked Sendable {
    private let read: (Environment) -> SpaceMetadataObservation
    private var running = false
    private var stopped = false
    private var generation = 0
    private var pending: (Environment, (SpaceMetadataObservation) -> Void)?

    init(read: @escaping (Environment) -> SpaceMetadataObservation = { SpaceMetadataObservation.read(environment: $0) }) {
        self.read = read
    }

    func request(environment: Environment, completion: @escaping (SpaceMetadataObservation) -> Void) {
        precondition(Thread.isMainThread)
        guard !stopped else { return }
        pending = (environment, completion)
        startNext()
    }

    func stop() {
        precondition(Thread.isMainThread)
        stopped = true
        generation += 1
        pending = nil
    }

    func resume() {
        precondition(Thread.isMainThread)
        stopped = false
        startNext()
    }

    private func startNext() {
        precondition(Thread.isMainThread)
        guard !stopped, !running, let (environment, completion) = pending else { return }
        pending = nil
        running = true
        let reader = read
        let requestGeneration = generation
        ProfileWork.queue.async { [weak self] in
            let result = reader(environment)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = false
                if !self.stopped, self.generation == requestGeneration, self.pending == nil { completion(result) }
                self.startNext()
            }
        }
    }

    static func description(_ observation: SpaceMetadataObservation) -> String {
        switch observation {
        case let .records(fullscreen, displays, incomplete):
            let counts = "\(fullscreen) fullscreen entries · \(displays) display entries"
            return incomplete > 0 ? "\(counts) (partial)" : counts
        case .missing: return "Unavailable (Spaces file missing)"
        case .unreadable: return "Unavailable (read failed)"
        case .invalidData: return "Unavailable (invalid data)"
        case .unsupportedSchema: return "Unavailable (unknown format)"
        case .oversized: return "Unavailable (file exceeds read limit)"
        }
    }
}
