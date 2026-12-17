import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

@MainActor
struct ProfileFolderTests {
    @Test(.timeLimit(.minutes(1)))
    func queuedFolderPreparationReturnsWithoutBlockingMainOrAX() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("folder")
        let engine = Engine(profileURL: root.appendingPathComponent("engine.json"), registry: FullscreenStubRegistry(),
                            accessibilityTrusted: { false }, trace: { _ in },
                            scheduleWork: EngineDelays().schedule)
        defer {
            engine.setPaused(true)
            ProfileWork.queue.sync {}
            engine.queue.sync {}
            try? FileManager.default.removeItem(at: root)
        }
        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let axAvailable = DispatchSemaphore(value: 0)
            ProfileWork.queue.async {
                held.signal()
                _ = release.wait(timeout: .now() + 3)
            }
            #expect(held.wait(timeout: .now() + 2) == .success)
            ProfileFolder.prepareForOpening(at: folder) {
                #expect(Thread.isMainThread)
                continuation.resume(returning: $0)
            }
            // While file IO is held, the menu action returns and Engine.queue still runs.
            engine.queue.async { axAvailable.signal() }
            #expect(axAvailable.wait(timeout: .now() + 2) == .success)
            #expect(!FileManager.default.fileExists(atPath: folder.path))
            release.signal() // Do not yield main with the shared file queue held.
        }
        #expect(try result.get() == folder)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
    }

    @Test(.timeLimit(.minutes(1)))
    func existingFolderGetsPrivatePermissionsWithoutChangingProfileOrBackup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        try store.save(ProfileDatabase())
        try store.save(ProfileDatabase())
        let profile = try Data(contentsOf: store.url), backup = try Data(contentsOf: store.url.appendingPathExtension("backup"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            ProfileFolder.prepareForOpening(at: folder) {
                #expect(Thread.isMainThread)
                continuation.resume(returning: $0)
            }
        }
        #expect(try result.get() == folder)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
        #expect(try Data(contentsOf: store.url) == profile)
        #expect(try Data(contentsOf: store.url.appendingPathExtension("backup")) == backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func failureIsDeliveredOnMainWithoutReplacingAnExistingFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data("keep existing file".utf8)
        try original.write(to: file)
        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            ProfileFolder.prepareForOpening(at: file) {
                #expect(Thread.isMainThread)
                continuation.resume(returning: $0)
            }
        }
        if case .success = result { Issue.record("A regular file cannot be opened as a prepared directory") }
        #expect(try Data(contentsOf: file) == original)
    }
}
