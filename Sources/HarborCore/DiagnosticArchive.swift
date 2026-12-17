import Foundation
import Darwin

public enum DiagnosticArchiveError: Error, LocalizedError {
    case nonRegularLog

    public var errorDescription: String? { "A diagnostic log is not a regular file. Archive creation cancelled." }
}

/// Bounded local operational trace log (`trace.log` + `trace.log.1`).
/// All file operations must be invoked on `ProfileWork.queue`, never on main or the AX queue.
public struct DiagnosticLogStore: Sendable {
    public static let defaultMaxBytes = 2 * 1024 * 1024

    public let directoryURL: URL
    public let maxBytes: Int

    public var logURL: URL {
        directoryURL.appendingPathComponent("trace.log")
    }

    public var rotatedLogURL: URL {
        directoryURL.appendingPathComponent("trace.log.1")
    }

    public init(directoryURL: URL, maxBytes: Int = DiagnosticLogStore.defaultMaxBytes) {
        self.directoryURL = directoryURL
        self.maxBytes = max(1, maxBytes)
    }

    public static func formatLine(_ event: TraceEvent, at date: Date = Date()) -> String {
        let timestamp = iso8601String(from: date)
        return "\(timestamp) [\(event.category)] \(event.message)\n"
    }

    public func append(_ event: TraceEvent, at date: Date = Date()) throws {
        try appendRawLine(Self.formatLine(event, at: date))
    }

    private func appendRawLine(_ line: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)

        let normalized = line.hasSuffix("\n") ? line : line + "\n"
        let data = Data(normalized.utf8)

        if fm.fileExists(atPath: logURL.path) {
            let attributes = try fm.attributesOfItem(atPath: logURL.path)
            let currentSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
            if currentSize > maxBytes || (currentSize > 0 && currentSize + data.count > maxBytes) {
                try rotateLogFile(using: fm)
            }
        }

        if !fm.fileExists(atPath: logURL.path) {
            guard fm.createFile(atPath: logURL.path, contents: data,
                                attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
        } else {
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
        }
    }

    private func rotateLogFile(using fm: FileManager) throws {
        if fm.fileExists(atPath: rotatedLogURL.path) {
            try fm.removeItem(at: rotatedLogURL)
        }
        try fm.moveItem(at: logURL, to: rotatedLogURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rotatedLogURL.path)
    }
}

/// Operational metadata captured on main before archiving on `ProfileWork.queue`.
/// Includes display/environment identifiers; it is not anonymized.
public struct DiagnosticMetadata: Equatable, Sendable {
    public var timestamp: Date
    public var macOSVersion: String
    public var accessibilityTrusted: Bool
    public var engineStatus: String
    public var environment: Environment

    public init(timestamp: Date = Date(),
                macOSVersion: String,
                accessibilityTrusted: Bool,
                engineStatus: String,
                environment: Environment) {
        self.timestamp = timestamp
        self.macOSVersion = macOSVersion
        self.accessibilityTrusted = accessibilityTrusted
        self.engineStatus = engineStatus
        self.environment = environment
    }
}

/// Builds a local, non-anonymized `.zip` of operational logs and summary metadata.
/// No upload occurs. Existing logs are copied verbatim, including legacy contents.
public enum DiagnosticArchiver {
    private static let includedLogFiles = [
        "trace.log",
        "trace.log.1",
        "topology-log.jsonl",
        "topology-log.jsonl.1"
    ]

    public static func summaryText(metadata: DiagnosticMetadata, directoryURL: URL) -> String {
        var lines: [String] = []
        lines.append("timestamp: \(iso8601String(from: metadata.timestamp))")
        lines.append("macOSVersion: \(sanitizeSingleLine(metadata.macOSVersion))")
        lines.append("AXIsProcessTrusted: \(metadata.accessibilityTrusted ? "true" : "false")")
        lines.append("engineStatus: \(sanitizeSingleLine(metadata.engineStatus))")
        lines.append("displayCount: \(metadata.environment.displays.count)")
        lines.append("displaysUsable: \(metadata.environment.isUsable ? "true" : "false")")
        lines.append("environmentKey: \(sanitizeSingleLine(metadata.environment.key))")

        let profilesURL = directoryURL.appendingPathComponent("profiles.json")
        if !FileManager.default.fileExists(atPath: profilesURL.path) {
            lines.append("profileLoadStatus: absent")
            lines.append("profileCount: 0")
        } else {
            let store = ProfileStore(url: profilesURL)
            do {
                let db = try store.load()
                lines.append("profileLoadStatus: ok")
                lines.append("profileCount: \(db.profiles.count)")
                for (index, key) in db.profiles.keys.sorted().enumerated() {
                    let count = db.profiles[key]?.placements.count ?? 0
                    lines.append("profile[\(index)]: key=\(sanitizeSingleLine(key)) placements=\(count)")
                }
            } catch {
                lines.append("profileLoadStatus: error(\((error as NSError).code))")
                lines.append("profileCount: unknown")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public static func createArchive(in directoryURL: URL, metadata: DiagnosticMetadata) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)

        let stamp = archiveTimestampString(from: metadata.timestamp)
        let baseName = "WindowHarbor-diagnostics-\(stamp)"
        let zipURL = uniqueArchiveURL(in: directoryURL, baseName: baseName)

        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("WindowHarbor-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempRoot) }

        let stagingFolder = tempRoot.appendingPathComponent(baseName, isDirectory: true)
        try fm.createDirectory(at: stagingFolder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])

        var copiedLogFiles: [String] = []
        for fileName in includedLogFiles {
            let sourceURL = directoryURL.appendingPathComponent(fileName)
            let destinationURL = stagingFolder.appendingPathComponent(fileName)
            if try copyLogContents(from: sourceURL, to: destinationURL) {
                copiedLogFiles.append(fileName)
            }
        }

        let summaryURL = stagingFolder.appendingPathComponent("diagnostics-summary.txt")
        let summaryData = Data(summaryText(metadata: metadata, directoryURL: directoryURL).utf8)
        try summaryData.write(to: summaryURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: summaryURL.path)

        let readmeURL = stagingFolder.appendingPathComponent("README-PRIVACY.txt")
        try Data(archiveReadme(copiedLogFiles: copiedLogFiles).utf8).write(to: readmeURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: readmeURL.path)

        try runDittoArchive(sourceFolder: stagingFolder, destinationZip: zipURL)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zipURL.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        return zipURL
    }

    /// Copy only the data fork of an opened regular file, never a directory/link or xattrs.
    /// Nonblocking open also prevents an accidental FIFO from hanging the profile queue.
    private static func copyLogContents(from sourceURL: URL, to destinationURL: URL) throws -> Bool {
        let descriptor = sourceURL.path.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        let source = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? source.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw DiagnosticArchiveError.nonRegularLog }
        let fm = FileManager.default
        guard fm.createFile(atPath: destinationURL.path, contents: nil,
                            attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let destination = try FileHandle(forWritingTo: destinationURL)
        defer { try? destination.close() }
        while let chunk = try source.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try destination.write(contentsOf: chunk)
        }
        return true
    }

    private static func archiveReadme(copiedLogFiles: [String]) -> String {
        let inventory = (copiedLogFiles + ["diagnostics-summary.txt", "README-PRIVACY.txt"])
            .map { "- \($0)" }.joined(separator: "\n")
        return """
        WindowHarbor local diagnostics — contains identifiers, NOT anonymized

        This archive was created locally at the user's request. WindowHarbor does not
        upload it. Sharing is optional; creating this ZIP does not send it anywhere.

        Included files in this archive:
        \(inventory)

        Existing logs are copied verbatim, without redaction or pseudonymization.
        Only regular log file contents are selected; source extended attributes,
        resource forks and ACLs are not copied. Links/directories are rejected.
        trace.log / trace.log.1 may contain timestamps, application bundle IDs,
        shortened session IDs, display UUIDs, operation results and session counters.
        topology-log.jsonl / .1 may contain display UUIDs/runtime IDs, serial/vendor/model,
        geometry/modes, notification names, timing and sequence/epoch/drop counters.
        diagnostics-summary.txt contains OS/AX status, engine status, display/environment
        keys, profile read status and placement counts. It reads local profiles for
        this summary, but does not copy their window records into the archive.

        profiles.json, backups, recovery copies and lock files are not selected for
        archiving. The current AX adapter does not request window titles, document
        URLs, screenshots or document contents. This is not a promise about old or
        manually edited logs: inspect every included file before sharing it.

        Start a public issue with a description, versions and reproduction steps.
        If diagnostics are needed, extract this ZIP, review the relevant files, and
        share only a minimal excerpt you have chosen and redacted. Replace recurring
        app/display identifiers consistently when correlation is needed. Do not attach
        a raw ZIP to a public issue on the assumption that it is anonymous.
        Removing a few identifiers does not guarantee anonymity. A private recipient
        and sharing channel must be explicitly agreed before sending a full archive.
        Do not send profiles.json or its backups as routine diagnostic material;
        AXIdentifier values there are opaque strings supplied by other applications.

        """
    }

    private static func uniqueArchiveURL(in directoryURL: URL, baseName: String) -> URL {
        let fm = FileManager.default
        let primary = directoryURL.appendingPathComponent("\(baseName).zip")
        if !fm.fileExists(atPath: primary.path) {
            return primary
        }
        var suffix = 2
        while true {
            let candidate = directoryURL.appendingPathComponent("\(baseName)-\(suffix).zip")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private static func runDittoArchive(sourceFolder: URL, destinationZip: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [
            "-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent",
            sourceFolder.path,
            destinationZip.path
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let stderr = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: stderr.isEmpty ? "ditto exited with status \(process.terminationStatus)" : stderr]
            )
        }
    }

    private static func sanitizeSingleLine(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

private func iso8601String(from date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
}

private func archiveTimestampString(from date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
}
