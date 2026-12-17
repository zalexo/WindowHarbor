import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

@MainActor
struct ProfileStartupTests {
    private func start(_ url: URL) async -> Result<ProfileWriterLease, Error> {
        await withCheckedContinuation { continuation in
            ProfileStartup.start(profileURL: url, ready: {
                #expect(Thread.isMainThread)
                continuation.resume(returning: .success($0))
            }, failure: {
                #expect(!Thread.isMainThread)
                continuation.resume(returning: .failure($0))
            })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func contenderNeverReachesEngineStartupAndPreservesProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("profiles.json")
        try ProfileStore(url: url).save(ProfileDatabase())
        try ProfileStore(url: url).save(ProfileDatabase())
        let original = try Data(contentsOf: url), backup = try Data(contentsOf: url.appendingPathExtension("backup"))
        let first = await start(url)
        let owner = try first.get()
        let second = await start(url)
        switch second {
        case .success:
            Issue.record("A contender must not create an Engine, AX observers or permission prompts")
        case .failure(let error):
            #expect(error as? ProfileWriterLeaseError == .profileInUse)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try Data(contentsOf: url.appendingPathExtension("backup")) == backup)
        withExtendedLifetime(owner) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func fileErrorDoesNotStartEngine() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not a directory".utf8).write(to: root)
        let result: Bool = await withCheckedContinuation { continuation in
            ProfileStartup.start(profileURL: root.appendingPathComponent("profiles.json"), ready: { _ in
                continuation.resume(returning: false)
            }, failure: { _ in continuation.resume(returning: true) })
        }
        #expect(result)
        #expect(try Data(contentsOf: root) == Data("not a directory".utf8))
    }
}
