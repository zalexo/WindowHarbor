import Darwin
import Foundation
import Testing
@testable import HarborCore

struct ProfileWriterLeaseTests {
    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test
    func onlyOneOwnerPerProfileAndDirectoryAliasesShareTheLock() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("data")
        let url = folder.appendingPathComponent("profiles.json")
        let store = ProfileStore(url: url)
        try store.save(ProfileDatabase())
        try store.save(ProfileDatabase())
        let original = try Data(contentsOf: url), backup = try Data(contentsOf: url.appendingPathExtension("backup"))
        let owner = try ProfileWriterLease.acquire(for: url)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        #expect(throws: ProfileWriterLeaseError.profileInUse) { try ProfileWriterLease.acquire(for: url) }
        #expect(throws: ProfileWriterLeaseError.profileInUse) {
            try ProfileWriterLease.acquire(for: alias.appendingPathComponent("profiles.json"))
        }
        let independent = try ProfileWriterLease.acquire(for: folder.appendingPathComponent("another.json"))
        #expect(independent.profileURL != owner.profileURL)
        #expect(try Data(contentsOf: url) == original)
        #expect(try Data(contentsOf: url.appendingPathExtension("backup")) == backup)
        let attributes = try FileManager.default.attributesOfItem(atPath: owner.profileURL.appendingPathExtension("lock").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        withExtendedLifetime((owner, independent)) {}
    }

    @Test
    func storeRetainsOwnershipAcrossAtomicReplacementAndRejectsAnotherProfile() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("profiles.json")
        var lease: ProfileWriterLease? = try ProfileWriterLease.acquire(for: url)
        let canonical = try #require(lease?.profileURL)
        var writer: ProfileStore? = ProfileStore(url: canonical, writerLease: lease)
        let mismatch = ProfileStore(url: root.appendingPathComponent("other.json"), writerLease: lease)
        #expect(throws: ProfileWriterLeaseError.profileMismatch) { try mismatch.load() }
        #expect(throws: ProfileWriterLeaseError.profileMismatch) { try mismatch.save(ProfileDatabase()) }
        #expect(throws: ProfileWriterLeaseError.profileMismatch) { try mismatch.restoreFromBackup() }
        lease = nil
        try writer?.save(ProfileDatabase())
        try writer?.save(ProfileDatabase()) // Replaces JSON inode; companion lock stays effective.
        #expect(throws: ProfileWriterLeaseError.profileInUse) { try ProfileWriterLease.acquire(for: canonical) }
        writer = nil
        // The deliberately mismatched store is also a live owner, until its scope ends.
        withExtendedLifetime(mismatch) {}
    }

    @Test
    func finalStoreReleaseAllowsNextOwnerWithoutDeletingTheLockFile() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("profiles.json")
        var writer: ProfileStore?
        do {
            let lease = try ProfileWriterLease.acquire(for: url)
            writer = ProfileStore(url: lease.profileURL, writerLease: lease)
        }
        try writer?.save(ProfileDatabase())
        #expect(throws: ProfileWriterLeaseError.profileInUse) { try ProfileWriterLease.acquire(for: url) }
        writer = nil
        let next = try ProfileWriterLease.acquire(for: url)
        #expect(FileManager.default.fileExists(atPath: next.profileURL.appendingPathExtension("lock").path))
        withExtendedLifetime(next) {}
    }

    @Test
    func symlinkAtLockFileFailsWithoutChangingItsTarget() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("profiles.json"), target = root.appendingPathComponent("untouched")
        let original = Data("unchanged".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: url.appendingPathExtension("lock"), withDestinationURL: target)
        #expect(throws: (any Error).self) { try ProfileWriterLease.acquire(for: url) }
        #expect(try Data(contentsOf: target) == original)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    private final class Child {
        let process = Process()
        let input = Pipe(), output = Pipe(), errors = Pipe()
        let exited = DispatchSemaphore(value: 0)
        init(executable: URL, arguments: [String]) throws {
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            process.terminationHandler = { [exited] _ in exited.signal() }
            try process.run()
        }
        func finish(timeout: TimeInterval = 5) throws -> Int32 {
            guard exited.wait(timeout: .now() + timeout) == .success else {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw CocoaError(.executableRuntimeMismatch)
            }
            return process.terminationStatus
        }
        func expectReady() throws {
            let ready = DispatchSemaphore(value: 0)
            DispatchQueue.global().async { [output] in
                if (try? output.fileHandleForReading.read(upToCount: 6)) == Data("ready\n".utf8) { ready.signal() }
            }
            guard ready.wait(timeout: .now() + 5) == .success else { throw CocoaError(.executableRuntimeMismatch) }
        }
        deinit {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? input.fileHandleForWriting.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func separateProcessesRefuseSecondWriterAndRecoverAfterExitOrCrash() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let executable = root.appendingPathComponent("ProfileLeaseProbe")
        let compiler = try Child(executable: URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: [
            "swiftc", repo.appendingPathComponent("Sources/HarborCore/Layout.swift").path,
            repo.appendingPathComponent("Sources/HarborCore/WindowLifetime.swift").path,
            // Layout.swift stores Space evidence, which is built from the typed Space map.
            repo.appendingPathComponent("Sources/HarborCore/SpaceMap.swift").path,
            repo.appendingPathComponent("Sources/HarborCore/SpaceReading.swift").path,
            repo.appendingPathComponent("Sources/HarborCore/ProfileStore.swift").path,
            repo.appendingPathComponent("Sources/HarborCore/ProfileWriterLease.swift").path,
            repo.appendingPathComponent("Tests/Fixtures/ProfileLeaseProbe.swift").path, "-o", executable.path
        ])
        let compileStatus = try compiler.finish(timeout: 25)
        #expect(compileStatus == 0)
        guard compileStatus == 0 else {
            Issue.record("Probe compiler failed: \(String(decoding: compiler.errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))")
            return
        }
        let url = root.appendingPathComponent("profiles.json"), backupURL = url.appendingPathExtension("backup")
        try ProfileStore(url: url).save(ProfileDatabase())
        try ProfileStore(url: url).save(ProfileDatabase())
        let original = try Data(contentsOf: url), backup = try Data(contentsOf: backupURL)
        for crash in [false, true] {
            let owner = try Child(executable: executable, arguments: ["hold", url.path])
            try owner.expectReady()
            let contender = try Child(executable: executable, arguments: ["attempt", url.path])
            #expect(try contender.finish() == 75)
            #expect(try Data(contentsOf: url) == original)
            #expect(try Data(contentsOf: backupURL) == backup)
            let other = try Child(executable: executable, arguments: ["attempt", root.appendingPathComponent("other.json").path])
            #expect(try other.finish() == 0)
            if crash { kill(owner.process.processIdentifier, SIGKILL) }
            else { try owner.input.fileHandleForWriting.write(contentsOf: Data("q".utf8)) }
            _ = try owner.finish()
            let next = try Child(executable: executable, arguments: ["attempt", url.path])
            #expect(try next.finish() == 0)
            #expect(try Data(contentsOf: url) == original)
            #expect(try Data(contentsOf: backupURL) == backup)
        }
    }
}
