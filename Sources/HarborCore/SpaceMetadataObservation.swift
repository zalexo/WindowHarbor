import Foundation

/// Read-only record counts, never window identities or evidence of successful restoration.
/// Records can overlap AX observations or describe stale/disconnected display state.
public enum SpaceMetadataObservation: Equatable, Sendable {
    case records(fullscreen: Int, displays: Int, incomplete: Int)
    case missing, unreadable, invalidData, unsupportedSchema, oversized

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.spaces.plist")
    }

    /// Invoke on the file queue. Only aggregate counts escape; title fields are ignored.
    public static func read(from url: URL = defaultURL, environment: Environment) -> Self {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch { return .unreadable }
        defer { try? handle.close() }
        let limit = 2 * 1024 * 1024
        var data = Data()
        do {
            while let chunk = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !chunk.isEmpty {
                data.append(chunk)
                if data.count > limit { return .oversized }
            }
        } catch { return .unreadable }
        let decoded: Any
        do { decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) }
        catch { return .invalidData }
        guard let root = decoded as? [String: Any],
              case .unverifiedMetadata(let tiles, let incomplete) = PassiveSpaceInspector.parseMetadata(
                from: root, environment: environment, bundleIDByPID: [:]),
              let configuration = root["SpacesDisplayConfiguration"] as? [String: Any],
              let management = configuration["Management Data"] as? [String: Any],
              let monitors = management["Monitors"] as? [[String: Any]] else { return .unsupportedSchema }
        return .records(fullscreen: tiles.count, displays: monitors.count, incomplete: incomplete)
    }
}
