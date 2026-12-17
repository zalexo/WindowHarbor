import Foundation

public enum TopologyLogError: Error {
    case eventTooLarge, invalidLogFile
}

/// Two bounded JSONL generations. Invoke only on the serial profile IO queue.
/// A cooperating recorder must hold a separate writer lease for logURL.
public struct TopologyLogStore: Sendable {
    public static let defaultMaxBytes = 2 * 1024 * 1024
    public let directoryURL: URL
    public let maxBytes: Int
    public var logURL: URL { directoryURL.appendingPathComponent("topology-log.jsonl") }
    public var rotatedLogURL: URL { logURL.appendingPathExtension("1") }

    public init(directoryURL: URL, maxBytes: Int = Self.defaultMaxBytes) {
        self.directoryURL = directoryURL
        self.maxBytes = max(1, maxBytes)
    }

    public func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        for url in [logURL, rotatedLogURL] {
            let attributes: [FileAttributeKey: Any]
            do { attributes = try fm.attributesOfItem(atPath: url.path) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw TopologyLogError.invalidLogFile
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            if size > UInt64(maxBytes) {
                // Migrate an old unbounded journal reading at most maxBytes from the file.
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: size - UInt64(maxBytes))
                var tail = try handle.read(upToCount: maxBytes) ?? Data()
                if let newline = tail.firstIndex(of: 0x0A) { tail.removeSubrange(...newline) }
                else { tail.removeAll() }
                // Retain whole rows only, including when an old writer was interrupted.
                if tail.last != 0x0A {
                    if let newline = tail.lastIndex(of: 0x0A) { tail = Data(tail[...newline]) }
                    else { tail.removeAll() }
                }
                try tail.write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    public func append(_ event: TopologyEvent) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(event)
        data.append(0x0A)
        guard data.count <= maxBytes else { throw TopologyLogError.eventTooLarge }
        try prepare()
        let fm = FileManager.default
        if fm.fileExists(atPath: logURL.path) {
            let size = (try fm.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if size + data.count > maxBytes {
                if fm.fileExists(atPath: rotatedLogURL.path) { try fm.removeItem(at: rotatedLogURL) }
                try fm.moveItem(at: logURL, to: rotatedLogURL)
            }
        }
        if !fm.fileExists(atPath: logURL.path) {
            // Set private permissions at creation, before writing any event bytes.
            guard fm.createFile(atPath: logURL.path, contents: nil,
                                attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: logURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }
}
