import Foundation

public struct ProfileDatabase: Codable, Sendable {
    public var schemaVersion = 1
    public var profiles: [String: Profile] = [:]
    public init() {}
}

public final class ProfileStore {
    public let url: URL
    // Retained by queued file operations even if the app/Engine is being torn down.
    private let writerLease: ProfileWriterLease?
    /// Production writers pass the startup lease. Unleased stores support read-only
    /// diagnostics and isolated fixtures; they do not provide interprocess coordination.
    public init(url: URL, writerLease: ProfileWriterLease? = nil) {
        self.url = url
        self.writerLease = writerLease
    }
    private func validateLease() throws {
        if let writerLease, writerLease.profileURL != url {
            throw ProfileWriterLeaseError.profileMismatch
        }
    }
    public func load() throws -> ProfileDatabase {
        try validateLease()
        guard FileManager.default.fileExists(atPath: url.path) else {
            // A surviving backup is recoverable data, not a brand-new empty installation.
            if FileManager.default.fileExists(atPath: url.appendingPathExtension("backup").path) {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return ProfileDatabase()
        }
        return try Self.decode(Data(contentsOf: url))
    }
    private static func decode(_ data: Data) throws -> ProfileDatabase {
        let database = try JSONDecoder().decode(ProfileDatabase.self, from: data)
        guard database.schemaVersion == 1,
              database.profiles.allSatisfy({ key, profile in
                  key == profile.environment.key && profile.environment.isUsable &&
                  profile.placements.allSatisfy { $0.normalizedFrame.isValid }
              }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return database
    }
    public func save(_ database: ProfileDatabase) throws {
        try validateLease()
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(database)
        // Keep a last-good file. A read error is surfaced by the app, never replaced by an empty DB.
        if FileManager.default.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("backup")
            try Data(contentsOf: url).write(to: backup, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    /// Explicit recovery only. Validate before any mutation, preserve the original,
    /// then atomically replace it. The returned snapshot is exactly the validated backup.
    @discardableResult
    public func restoreFromBackup() throws -> ProfileDatabase {
        try validateLease()
        let backupURL = url.appendingPathExtension("backup")
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let backup = try Data(contentsOf: backupURL)
        let validated = try Self.decode(backup)
        try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: url.deletingLastPathComponent().path)
        try preserveCurrentFile()
        try backup.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return validated
    }
    private func preserveCurrentFile() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let destination = preservedOriginalURL()
        guard destination.standardizedFileURL != url.appendingPathExtension("backup").standardizedFileURL else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Keep the original in place until the atomic write succeeds; no rollback gap.
        try FileManager.default.copyItem(at: url, to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }
    private func preservedOriginalURL() -> URL {
        let preferred = url.appendingPathExtension("corrupt")
        if !FileManager.default.fileExists(atPath: preferred.path) { return preferred }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        var candidate = folder.appendingPathComponent("\(name).\(stamp).corrupt")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) ||
                candidate.standardizedFileURL == url.appendingPathExtension("backup").standardizedFileURL {
            candidate = folder.appendingPathComponent("\(name).\(stamp)-\(suffix).corrupt")
            suffix += 1
        }
        return candidate
    }
}
