import Testing
import Foundation
@testable import HarborCore

struct BackupRecoveryTests {
    enum InvalidBackup: CaseIterable { case json, schema, environmentKey, geometry, environment }

    @Test(arguments: InvalidBackup.allCases)
    func invalidBackupDoesNotChangeMainBackupOrCreatePreservedCopy(kind: InvalidBackup) throws {
        let (folder, store, environment, originalDB) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Data("broken original remains intact".utf8)
        try original.write(to: store.url)
        var invalid = originalDB
        switch kind {
        case .json: break
        case .schema: invalid.schemaVersion = 99
        case .environmentKey:
            invalid.profiles["incorrect-key"] = invalid.profiles.removeValue(forKey: environment.key)
        case .geometry:
            invalid.profiles[environment.key]?.placements = [Placement(
                window: WindowIdentity(sessionID: UUID(), bundleID: "example.app"), displayID: "A",
                normalizedFrame: Frame(x: 0, y: 0, width: 0, height: 1), mode: .floating)]
        case .environment:
            invalid.profiles = ["": Profile(environment: Environment(displays: []))]
        }
        let backup = kind == .json ? Data("not-json".utf8) : try JSONEncoder().encode(invalid)
        let backupURL = store.url.appendingPathExtension("backup")
        try backup.write(to: backupURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(throws: (any Error).self) { try store.restoreFromBackup() }
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == files)
    }

    @Test
    func missingMainWithBackupRequiresExplicitRecoveryAndReturnsValidatedDatabase() throws {
        let (folder, store, environment, database) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(database)
        let backup = try Data(contentsOf: store.url.appendingPathExtension("backup"))
        try FileManager.default.removeItem(at: store.url)
        #expect(throws: CocoaError.self) { try store.load() }
        let recovered = try store.restoreFromBackup()
        #expect(recovered.profiles[environment.key]?.environment == environment)
        #expect(try Data(contentsOf: store.url) == backup)
        #expect(!FileManager.default.fileExists(atPath: store.url.appendingPathExtension("corrupt").path))
    }

    @Test
    func nonRegularMainIsNotMovedOrRecursivelyCopied() throws {
        let (folder, store, _, database) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(database)
        try FileManager.default.removeItem(at: store.url)
        try FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)
        let sentinel = store.url.appendingPathComponent("keep")
        let bytes = Data("untouched".utf8)
        try bytes.write(to: sentinel)
        let backupURL = store.url.appendingPathExtension("backup"), backup = try Data(contentsOf: store.url.appendingPathExtension("backup"))
        #expect(throws: CocoaError.self) { try store.restoreFromBackup() }
        #expect(try Data(contentsOf: sentinel) == bytes)
        #expect(try Data(contentsOf: backupURL) == backup)
        #expect(!FileManager.default.fileExists(atPath: store.url.appendingPathExtension("corrupt").path))
    }
    private func display(_ id: String) -> Display {
        let frame = Frame(x: 0, y: 0, width: 1440, height: 900)
        return Display(id: id, name: id, frame: frame,
                       visibleFrame: Frame(x: 0, y: 25, width: 1440, height: 850))
    }

    private func makeStore() throws -> (folder: URL, store: ProfileStore, environment: Environment, database: ProfileDatabase) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let environment = Environment(displays: [display("A")])
        var database = ProfileDatabase()
        database.profiles[environment.key] = Profile(environment: environment)
        try store.save(database)
        return (folder, store, environment, database)
    }

    private func posixMode(_ url: URL) throws -> Int {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        guard let mode = (value as? NSNumber)?.intValue else { return -1 }
        return mode & 0o777
    }

    @Test func testLoadLeavesCorruptFileAndBackupUntouched() throws {
        let (folder, store, _, database) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(database)
        let backupURL = store.url.appendingPathExtension("backup")
        let good = try Data(contentsOf: backupURL)
        let broken = Data("{\"schemaVersion\":99,\"profiles\":{}}".utf8)
        try broken.write(to: store.url)
        #expect(throws: CocoaError.self) { try store.load() }
        #expect(try Data(contentsOf: store.url) == broken)
        #expect(try Data(contentsOf: backupURL) == good)
    }

    @Test func testRestoreFromBackupKeepsBrokenOriginalAndLoadsBackup() throws {
        let (folder, store, environment, database) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(database)
        let backupURL = store.url.appendingPathExtension("backup")
        let good = try Data(contentsOf: backupURL)
        let broken = Data("{\"schemaVersion\":99,\"profiles\":{}}".utf8)
        try broken.write(to: store.url)
        try store.restoreFromBackup()
        #expect(try Data(contentsOf: store.url) == good)
        #expect(try Data(contentsOf: backupURL) == good)
        #expect(try Data(contentsOf: store.url.appendingPathExtension("corrupt")) == broken)
        #expect(try posixMode(store.url) == 0o600)
        #expect(try posixMode(folder) == 0o700)
        let loaded = try store.load()
        #expect(loaded.schemaVersion == 1)
        #expect(loaded.profiles[environment.key]?.environment == environment)
    }

    @Test func testRestoreFromBackupWithoutBackupLeavesOriginal() throws {
        let (folder, store, _, _) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try Data(contentsOf: store.url)
        #expect(throws: CocoaError.self) { try store.restoreFromBackup() }
        #expect(try Data(contentsOf: store.url) == original)
        #expect(!FileManager.default.fileExists(atPath: store.url.appendingPathExtension("backup").path))
        #expect(!FileManager.default.fileExists(atPath: store.url.appendingPathExtension("corrupt").path))
    }

    @Test func testRestoreFromBackupDoesNotOverwritePreservedOriginalOrBackup() throws {
        let (folder, store, environment, database) = try makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(database)
        let backupURL = store.url.appendingPathExtension("backup")
        let good = try Data(contentsOf: backupURL)
        let earlier = Data("earlier-corrupt".utf8)
        try earlier.write(to: store.url.appendingPathExtension("corrupt"))
        let broken = Data("{\"schemaVersion\":99,\"profiles\":{}}".utf8)
        try broken.write(to: store.url)
        try store.restoreFromBackup()
        #expect(try Data(contentsOf: store.url) == good)
        #expect(try Data(contentsOf: backupURL) == good)
        #expect(try Data(contentsOf: store.url.appendingPathExtension("corrupt")) == earlier)
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let moved = urls.filter { candidate in
            let name = candidate.lastPathComponent
            guard name != "profiles.json", name != "profiles.json.backup", name != "profiles.json.corrupt" else {
                return false
            }
            return (try? Data(contentsOf: candidate)) == broken
        }
        #expect(moved.count == 1)
        #expect(try store.load().profiles[environment.key]?.environment == environment)
    }
}
