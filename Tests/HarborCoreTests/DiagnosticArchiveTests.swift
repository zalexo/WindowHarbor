import Foundation
import Darwin
import Testing
@testable import HarborCore

struct DiagnosticArchiveTests {
    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WindowHarborTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func posixMode(_ url: URL) throws -> Int {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        guard let mode = (value as? NSNumber)?.intValue else { return -1 }
        return mode & 0o777
    }

    @Test func testAppendFormatsTimestampedLinesAndEnforcesPermissions() throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        let store = DiagnosticLogStore(directoryURL: folder)
        let firstDate = Date(timeIntervalSince1970: 1_793_920_000) // 2026-11-05T23:06:40Z
        let secondDate = Date(timeIntervalSince1970: 1_793_920_005) // 2026-11-05T23:06:45Z

        try store.append(TraceEvent.launch(trusted: true), at: firstDate)
        try store.append(TraceEvent.loadSucceeded(profileCount: 2), at: secondDate)

        #expect(try posixMode(folder) == 0o700)
        #expect(try posixMode(store.logURL) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: store.rotatedLogURL.path))

        let contents = try String(contentsOf: store.logURL, encoding: .utf8)
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 3)
        #expect(lines[0] == "2026-11-05T23:06:40Z [launch] phase=start trusted=true")
        #expect(lines[1] == "2026-11-05T23:06:45Z [profile] phase=ok profiles=2")
        #expect(lines[2].isEmpty)
    }

    @Test func testTwoMegabyteRotationOverwritesPreviousBackupAndStartsFreshLog() throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let store = DiagnosticLogStore(directoryURL: folder)
        #expect(store.maxBytes == 2 * 1024 * 1024)

        let t0 = Date(timeIntervalSince1970: 1_793_920_000)
        try store.append(TraceEvent.launch(trusted: false), at: t0)

        // Write an old rotated file to verify it gets replaced on rotation.
        let staleRotated = Data("stale-rotated-log\n".utf8)
        try staleRotated.write(to: store.rotatedLogURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.rotatedLogURL.path)

        // Grow trace.log just up to 2 MB so the next append exceeds 2 * 1024 * 1024 bytes.
        let firstGenerationMarker = "2026-11-05T23:06:40Z [engine] phase=first-generation\n"
        let fillerCount = (2 * 1024 * 1024) - firstGenerationMarker.utf8.count - 10
        var largeData = Data(firstGenerationMarker.utf8)
        largeData.append(Data(repeating: 0x61, count: fillerCount))
        largeData.append(0x0A)
        try largeData.write(to: store.logURL)

        let t1 = Date(timeIntervalSince1970: 1_793_920_010)
        try store.append(TraceEvent.freeze(), at: t1)

        #expect(FileManager.default.fileExists(atPath: store.rotatedLogURL.path))
        #expect(try posixMode(store.rotatedLogURL) == 0o600)
        #expect(try posixMode(store.logURL) == 0o600)

        let rotatedData = try Data(contentsOf: store.rotatedLogURL)
        #expect(rotatedData == largeData)
        #expect(rotatedData != staleRotated)

        let freshContents = try String(contentsOf: store.logURL, encoding: .utf8)
        #expect(freshContents == "2026-11-05T23:06:50Z [launch] phase=freeze\n")
    }

    @Test func testArchiveContainsVerbatimLogsInventoryAndNoProfileFiles() throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let logStore = DiagnosticLogStore(directoryURL: folder)
        let timestamp = Date(timeIntervalSince1970: 1_793_920_100) // 2026-11-05T23:08:20Z
        try logStore.append(TraceEvent.launch(trusted: true), at: timestamp)
        try Data("2026-11-05T22:00:00Z [launch] phase=start trusted=true\n".utf8).write(to: logStore.rotatedLogURL)
        try Data("{\"epoch\":1,\"monotonicTime\":12.5,\"sequence\":1}\n".utf8)
            .write(to: folder.appendingPathComponent("topology-log.jsonl"))

        try Data("{\"epoch\":0,\"monotonicTime\":10,\"sequence\":1}\n".utf8)
            .write(to: folder.appendingPathComponent("topology-log.jsonl.1"))

        try logStore.append(TraceEvent.fullscreenRelocation(
            phase: "verified", bundleID: "com.example.fixture", sessionID: UUID(),
            toDisplayID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", epoch: 1, generation: 1), at: timestamp)
        let topology = TopologyEvent(monotonicTime: 12.5, sequence: 1, epoch: 1,
                                     uuid: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", serial: 123456)
        try JSONEncoder().encode(topology).write(to: folder.appendingPathComponent("topology-log.jsonl"))
        let omitted = ["profiles.json.backup", "profiles.json.corrupt", "profiles.json.lock",
                       "topology-log.jsonl.lock", "unrelated-private.txt", "old-diagnostics.zip"]
        for name in omitted { try Data("not diagnostic material".utf8).write(to: folder.appendingPathComponent(name)) }
        // Source filesystem metadata must not hitchhike into a diagnostic archive.
        _ = try runTool("/usr/bin/xattr", ["-w", "com.windowharbor.fixture", "private metadata", logStore.logURL.path])

        let displayA = Display(
            id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            name: "Secret Studio Display Name",
            frame: Frame(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: Frame(x: 0, y: 25, width: 1440, height: 850)
        )
        let environment = Environment(displays: [displayA])
        var database = ProfileDatabase()
        let placement = Placement(
            window: WindowIdentity(
                sessionID: UUID(),
                bundleID: "com.secret.app",
                accessibilityID: "SecretDocumentWindow"
            ),
            displayID: displayA.id,
            normalizedFrame: Frame(x: 0.123, y: 0.234, width: 0.567, height: 0.678),
            mode: .floating,
            updatedAt: timestamp
        )
        database.profiles[environment.key] = Profile(environment: environment, placements: [placement])
        try ProfileStore(url: folder.appendingPathComponent("profiles.json")).save(database)

        let metadata = DiagnosticMetadata(
            timestamp: timestamp,
            macOSVersion: "Version 15.1 (Build 24B83)",
            accessibilityTrusted: true,
            engineStatus: "Monitoring · 1 displays · 1 windows",
            environment: environment
        )
        let zipURL = try DiagnosticArchiver.createArchive(in: folder, metadata: metadata)
        #expect(FileManager.default.fileExists(atPath: zipURL.path))
        #expect(zipURL.lastPathComponent == "WindowHarbor-diagnostics-20261105-230820.zip")
        #expect(try posixMode(zipURL) == 0o600)
        #expect(try posixMode(folder) == 0o700)

        let unpackDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: unpackDir) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, unpackDir.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let archivedFolder = unpackDir.appendingPathComponent("WindowHarbor-diagnostics-20261105-230820", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: archivedFolder.appendingPathComponent("trace.log").path))
        #expect(FileManager.default.fileExists(atPath: archivedFolder.appendingPathComponent("trace.log.1").path))
        #expect(FileManager.default.fileExists(atPath: archivedFolder.appendingPathComponent("topology-log.jsonl").path))

        #expect(FileManager.default.fileExists(atPath: archivedFolder.appendingPathComponent("topology-log.jsonl.1").path))
        #expect(!FileManager.default.fileExists(atPath: archivedFolder.appendingPathComponent("topology-log.jsonl.lock").path))

        let expected = ["trace.log", "trace.log.1", "topology-log.jsonl", "topology-log.jsonl.1",
                        "diagnostics-summary.txt", "README-PRIVACY.txt"]
        #expect(try FileManager.default.contentsOfDirectory(atPath: archivedFolder.path).sorted() == expected.sorted())
        for name in expected.prefix(4) {
            #expect(try Data(contentsOf: archivedFolder.appendingPathComponent(name)) ==
                    Data(contentsOf: folder.appendingPathComponent(name)))
        }
        let trace = try String(contentsOf: archivedFolder.appendingPathComponent("trace.log"), encoding: .utf8)
        #expect(trace.contains("com.example.fixture")) // Identifiers are deliberately retained.
        #expect(trace.contains("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))
        let attributes = try runTool("/usr/bin/xattr", [archivedFolder.appendingPathComponent("trace.log").path])
        #expect(!attributes.contains("com.windowharbor.fixture"))
        let readmeURL = archivedFolder.appendingPathComponent("README-PRIVACY.txt")
        let readme = try String(contentsOf: readmeURL, encoding: .utf8)
        let inventory = readme.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        #expect(inventory.sorted() == expected.sorted())
        #expect(readme.contains("NOT anonymized"))
        #expect(readme.contains("Sharing is optional"))
        #expect(try posixMode(readmeURL) == 0o600)

        let summaryURL = archivedFolder.appendingPathComponent("diagnostics-summary.txt")
        let summary = try String(contentsOf: summaryURL, encoding: .utf8)
        #expect(summary.contains("timestamp: 2026-11-05T23:08:20Z"))
        #expect(summary.contains("macOSVersion: Version 15.1 (Build 24B83)"))
        #expect(summary.contains("AXIsProcessTrusted: true"))
        #expect(summary.contains("engineStatus: Monitoring · 1 displays · 1 windows"))
        #expect(summary.contains("displayCount: 1"))
        #expect(summary.contains("displaysUsable: true"))
        #expect(summary.contains("environmentKey: AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA:0,0,1440,900"))
        #expect(summary.contains("profileLoadStatus: ok"))
        #expect(summary.contains("profileCount: 1"))
        #expect(summary.contains("profile[0]: key=AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA:0,0,1440,900 placements=1"))

        // Summary excludes profile window records; the archive as a whole retains log identifiers.
        #expect(!summary.contains("Secret Studio Display Name"))
        #expect(!summary.contains("com.secret.app"))
        #expect(!summary.contains("SecretDocumentWindow"))
        #expect(!summary.contains("0.123"))
        #expect(!summary.contains("0.567"))
    }
    private func runTool(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    @Test func archiveWithoutLogsListsOnlyGeneratedFiles() throws {
        let folder = try makeTempDirectory(), unpacked = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: unpacked) }
        let metadata = DiagnosticMetadata(timestamp: Date(timeIntervalSince1970: 0), macOSVersion: "FixtureOS",
                                          accessibilityTrusted: false, engineStatus: "fixture",
                                          environment: Environment(displays: []))
        let zip = try DiagnosticArchiver.createArchive(in: folder, metadata: metadata)
        _ = try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        let archived = unpacked.appendingPathComponent(zip.deletingPathExtension().lastPathComponent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: archived.path).sorted() ==
                ["README-PRIVACY.txt", "diagnostics-summary.txt"])
        let readme = try String(contentsOf: archived.appendingPathComponent("README-PRIVACY.txt"), encoding: .utf8)
        let inventory = readme.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        #expect(inventory.sorted() == ["README-PRIVACY.txt", "diagnostics-summary.txt"])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("profiles.json").path))
    }

    enum InvalidLog: CaseIterable { case directory, symlink, danglingSymlink, fifo }

    @Test(.timeLimit(.minutes(1)), arguments: InvalidLog.allCases)
    func nonRegularInputsAreRejectedBeforePackaging(kind: InvalidLog) throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("trace.log")
        let target = folder.appendingPathComponent("private-file")
        let privateData = Data("must remain private".utf8)
        switch kind {
        case .directory:
            try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
            try privateData.write(to: log.appendingPathComponent("profiles.json"))
        case .symlink, .danglingSymlink:
            if kind == .symlink { try privateData.write(to: target) }
            try FileManager.default.createSymbolicLink(at: log, withDestinationURL: target)
        case .fifo:
            #expect(log.path.withCString { Darwin.mkfifo($0, 0o600) } == 0)
        }
        let metadata = DiagnosticMetadata(macOSVersion: "FixtureOS", accessibilityTrusted: false,
                                          engineStatus: "fixture", environment: Environment(displays: []))
        #expect(throws: (any Error).self) { try DiagnosticArchiver.createArchive(in: folder, metadata: metadata) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".zip") }.isEmpty)
        if kind == .symlink { #expect(try Data(contentsOf: target) == privateData) }
        if kind == .directory { #expect(try Data(contentsOf: log.appendingPathComponent("profiles.json")) == privateData) }
    }

}
