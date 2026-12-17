import Foundation

/// One fullscreen tile entry parsed from `com.apple.spaces.plist` (`SpacesDisplayConfiguration`).
/// Contains no window titles (`name`), document URLs, or user text.
public struct FullscreenSpaceTile: Equatable, Sendable {
    /// Raw `"Display Identifier"` from `Monitors` (`"Main"` or a display UUID string).
    public var rawDisplayIdentifier: String
    /// Tentative display association, not verified Space membership or durable identity.
    public var displayID: String?
    public var pid: Int32
    /// Caller-supplied PID mapping; process launch identity is not verified.
    public var bundleID: String?
    public var tileWindowID: Int
    public var spaceUUID: String
    public var fromSpaceUUID: String?
    public var tileRect: Frame?
    public var preferredSize: Frame?

    public init(
        rawDisplayIdentifier: String,
        displayID: String?,
        pid: Int32,
        bundleID: String?,
        tileWindowID: Int,
        spaceUUID: String,
        fromSpaceUUID: String? = nil,
        tileRect: Frame? = nil,
        preferredSize: Frame? = nil
    ) {
        self.rawDisplayIdentifier = rawDisplayIdentifier
        self.displayID = displayID
        self.pid = pid
        self.bundleID = bundleID
        self.tileWindowID = tileWindowID
        self.spaceUUID = spaceUUID
        self.fromSpaceUUID = fromSpaceUUID
        self.tileRect = tileRect
        self.preferredSize = preferredSize
    }
}

/// No result from this parser proves freshness, complete coverage or live window identity.
public enum PassiveSpaceParseResult: Equatable, Sendable {
    case unsupportedSchema
    case unverifiedMetadata(tiles: [FullscreenSpaceTile], incompleteEntries: Int)
}

/// Parser of an explicitly supplied Spaces dictionary for read-only observation/research. Not used by Engine.
/// Produces metadata only: no WindowIdentity, placements, profile writes or restore confirmations.
/// Does not extract title fields (`TileSpaces.name`).
public enum PassiveSpaceInspector {
    /// Parses only a caller-supplied dictionary. No file reads or runtime capability are implied.
    /// Empty recognized metadata is distinct from unsupported input. Neither result is an inventory.
    public static func parseMetadata(
        from root: [String: Any],
        environment: Environment,
        bundleIDByPID: [Int32: String]
    ) -> PassiveSpaceParseResult {
        guard let config = root["SpacesDisplayConfiguration"] as? [String: Any],
              let mgmt = config["Management Data"] as? [String: Any],
              let monitors = mgmt["Monitors"] as? [[String: Any]] else {
            return .unsupportedSchema
        }

        var incompleteEntries = 0
        var tiles: [FullscreenSpaceTile] = []
        for monitor in monitors {
            guard let rawDisplayID = monitor["Display Identifier"] as? String, !rawDisplayID.isEmpty else {
                return .unsupportedSchema
            }
            // Stored monitor records can omit Spaces. Keep other records, but mark this
            // observation partial instead of inventing an empty monitor inventory.
            guard monitor["Spaces"] != nil else { incompleteEntries += 1; continue }
            guard let spaces = monitor["Spaces"] as? [[String: Any]] else { return .unsupportedSchema }
            for space in spaces {
                let spaceType = (space["type"] as? NSNumber)?.intValue ?? -1
                let spaceUUID = (space["uuid"] as? String) ?? ""
                let spacePID = (space["pid"] as? NSNumber)?.int32Value
                let spaceFSWid = (space["fs_wid"] as? NSNumber)?.intValue
                let tileManager = space["TileLayoutManager"] as? [String: Any]
                let layoutRect = parseFrame(tileManager?["Layout Rect"] as? [String: Any])
                let tileSpaces = (tileManager?["TileSpaces"] as? [[String: Any]]) ?? []

                guard spaceType == 4 || !tileSpaces.isEmpty else { continue }

                if tileSpaces.isEmpty {
                    guard let pid = spacePID, let wid = spaceFSWid else { incompleteEntries += 1; continue }
                    let resolvedDisplayID = resolveDisplayID(
                        rawIdentifier: rawDisplayID,
                        fallbackRect: layoutRect,
                        in: environment
                    )
                    tiles.append(FullscreenSpaceTile(
                        rawDisplayIdentifier: rawDisplayID,
                        displayID: resolvedDisplayID,
                        pid: pid,
                        bundleID: bundleIDByPID[pid],
                        tileWindowID: wid,
                        spaceUUID: spaceUUID,
                        fromSpaceUUID: nil,
                        tileRect: layoutRect,
                        preferredSize: nil
                    ))
                    continue
                }

                for tile in tileSpaces {
                    guard let pid = (tile["pid"] as? NSNumber)?.int32Value ?? spacePID,
                          let wid = (tile["TileWindowID"] as? NSNumber)?.intValue
                              ?? (tile["fs_wid"] as? NSNumber)?.intValue
                              ?? spaceFSWid else {
                        incompleteEntries += 1
                        continue
                    }
                    let tileRect = parseFrame(tile["TileRect"] as? [String: Any]) ?? layoutRect
                    let constraints = tile["SizeConstraints"] as? [String: Any]
                    let preferred = parseSize(constraints?["Preferred"] as? [String: Any])
                    let fromSpace = tile["fromSpace"] as? String
                    let resolvedDisplayID = resolveDisplayID(
                        rawIdentifier: rawDisplayID,
                        fallbackRect: tileRect,
                        in: environment
                    )
                    tiles.append(FullscreenSpaceTile(
                        rawDisplayIdentifier: rawDisplayID,
                        displayID: resolvedDisplayID,
                        pid: pid,
                        bundleID: bundleIDByPID[pid],
                        tileWindowID: wid,
                        spaceUUID: spaceUUID,
                        fromSpaceUUID: fromSpace,
                        tileRect: tileRect,
                        preferredSize: preferred
                    ))
                }
            }
        }
        return .unverifiedMetadata(tiles: tiles, incompleteEntries: incompleteEntries)
    }

    public static func resolveDisplayID(
        rawIdentifier: String,
        fallbackRect: Frame?,
        in environment: Environment
    ) -> String? {
        if environment.displays.contains(where: { $0.id == rawIdentifier }) {
            return rawIdentifier
        }
        if let fallbackRect, let byGeometry = environment.display(for: fallbackRect) {
            return byGeometry.id
        }
        if rawIdentifier == "Main" {
            if let originDisplay = environment.displays.first(where: {
                abs($0.frame.x) < 1 && abs($0.frame.y) < 1
            }) {
                return originDisplay.id
            }
            if let builtIn = environment.displays.first(where: \.builtIn) {
                return builtIn.id
            }
        }
        return nil
    }

    private static func parseFrame(_ dict: [String: Any]?) -> Frame? {
        guard let dict,
              let x = (dict["X"] as? NSNumber)?.doubleValue,
              let y = (dict["Y"] as? NSNumber)?.doubleValue,
              let w = (dict["Width"] as? NSNumber)?.doubleValue,
              let h = (dict["Height"] as? NSNumber)?.doubleValue else {
            return nil
        }
        let frame = Frame(x: x, y: y, width: w, height: h)
        return frame.isValid ? frame : nil
    }

    private static func parseSize(_ dict: [String: Any]?) -> Frame? {
        guard let dict,
              let w = (dict["Width"] as? NSNumber)?.doubleValue,
              let h = (dict["Height"] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else {
            return nil
        }
        return Frame(x: 0, y: 0, width: w, height: h)
    }
}
