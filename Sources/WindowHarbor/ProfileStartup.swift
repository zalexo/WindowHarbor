import Foundation
import HarborCore

enum ProfileStartup {
    /// The successful main-thread callback is the only path that may create the Engine.
    /// Failure runs on ProfileWork.queue, so reporting to stderr does not block main.
    static func start(profileURL: URL, ready: @escaping (ProfileWriterLease) -> Void,
                      failure: @escaping (Error) -> Void) {
        ProfileWork.queue.async {
            do {
                let lease = try ProfileWriterLease.acquire(for: profileURL)
                DispatchQueue.main.async { ready(lease) }
            } catch {
                failure(error)
            }
        }
    }
}
