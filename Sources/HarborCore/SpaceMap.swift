import Foundation

/// What a Space is. Only ordinary desktops and fullscreen Spaces are known by name.
public enum SpaceKind: Equatable, Sendable, Codable {
    case desktop          // "type" 0
    case fullscreen       // "type" 4
    case other(Int)       // anything else; never treated as a desktop

    init(systemType: Int) {
        switch systemType {
        case 0: self = .desktop
        case 4: self = .fullscreen
        default: self = .other(systemType)
        }
    }

    /// Fixed words and numbers only, safe for a trace line.
    public var token: String {
        switch self {
        case .desktop: return "desktop"
        case .fullscreen: return "fullscreen"
        case .other(let value): return "other\(value)"
        }
    }
}

public struct SpaceEntry: Equatable, Sendable {
    /// "ManagedSpaceID". A counter of this login session; never stored, never an identity.
    public var id: UInt64
    /// Space UUID; nil when the system gave an empty string. Two nil values are not the same Space.
    public var uuid: String?
    public var kind: SpaceKind

    public init(id: UInt64, uuid: String?, kind: SpaceKind) {
        self.id = id
        self.uuid = uuid
        self.kind = kind
    }
}

public struct DisplaySpaces: Equatable, Sendable {
    /// Display UUID; nil for the entry the system names "Main" (it is not resolved by guessing).
    public var displayID: String?
    public var currentSpaceID: UInt64?
    /// In the system's order.
    public var spaces: [SpaceEntry]

    public init(displayID: String?, currentSpaceID: UInt64?, spaces: [SpaceEntry]) {
        self.displayID = displayID
        self.currentSpaceID = currentSpaceID
        self.spaces = spaces
    }
}

/// Spaces of every display as one read returned them. Contains no window titles.
public struct SpaceMap: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Each display owns its Spaces.
        case perDisplay
        /// "Displays have separate Spaces" is off: one entry named "Main" holds every Space.
        case shared
    }

    public var mode: Mode
    public var displays: [DisplaySpaces]

    public init(mode: Mode, displays: [DisplaySpaces]) {
        self.mode = mode
        self.displays = displays
    }

    /// One line per display for `--diagnose` and later traces:
    /// `display=9CC95E80 current=3417 spaces=3219/fullscreen/1B83B4C9,3417/desktop/AF32EA31`.
    /// Display ids and UUIDs are cut to eight characters. Nothing else is printed.
    public var summaryLines: [String] { displays.map(summaryLine(of:)) }

    static func prefix(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "-" }
        let cleaned = raw.filter { $0.isHexDigit || $0 == "-" }.prefix(8)
        return cleaned.isEmpty ? "-" : String(cleaned)
    }
}

public enum SpaceMapParseResult: Equatable, Sendable {
    /// `skippedEntries` counts Space entries that were dropped for a bad shape.
    case map(SpaceMap, skippedEntries: Int)
    /// The outer shape is wrong. The caller reports this to the user.
    case unexpectedShape
}

/// Parser of the untyped array that `SLSCopyManagedDisplaySpaces` returns. Pure.
/// Reads only `Display Identifier`, `Current Space` -> `ManagedSpaceID`, and for each Space
/// `ManagedSpaceID`, `uuid`, `type`. Every other key is ignored and never copied.
public enum SpaceMapParser {
    public static func parse(_ raw: [Any]) -> SpaceMapParseResult {
        guard !raw.isEmpty else { return .unexpectedShape }
        var displays: [DisplaySpaces] = []
        var skipped = 0
        var sawMain = false
        for element in raw {
            guard let entry = element as? [String: Any],
                  let identifier = entry["Display Identifier"] as? String, !identifier.isEmpty,
                  let rawSpaces = entry["Spaces"] as? [Any] else { return .unexpectedShape }
            var current: UInt64?
            if let rawCurrent = entry["Current Space"] {
                guard let dictionary = rawCurrent as? [String: Any] else { return .unexpectedShape }
                current = spaceID(dictionary["ManagedSpaceID"])
            }
            var spaces: [SpaceEntry] = []
            for rawSpace in rawSpaces {
                if let space = parseSpace(rawSpace) { spaces.append(space) } else { skipped += 1 }
            }
            let isMain = identifier == "Main"
            if isMain { sawMain = true }
            displays.append(DisplaySpaces(displayID: isMain ? nil : identifier,
                                          currentSpaceID: current, spaces: spaces))
        }
        let shared = sawMain && displays.count == 1
        return .map(SpaceMap(mode: shared ? .shared : .perDisplay, displays: displays), skippedEntries: skipped)
    }

    private static func parseSpace(_ raw: Any) -> SpaceEntry? {
        guard let dictionary = raw as? [String: Any],
              let id = spaceID(dictionary["ManagedSpaceID"]),
              let type = dictionary["type"] as? Int else { return nil }
        let uuid: String?
        switch dictionary["uuid"] {
        case nil: uuid = nil
        case let text as String: uuid = text.isEmpty ? nil : text
        default: return nil
        }
        return SpaceEntry(id: id, uuid: uuid, kind: SpaceKind(systemType: type))
    }

    private static func spaceID(_ raw: Any?) -> UInt64? {
        guard let number = raw as? Int, number >= 0 else { return nil }
        return UInt64(number)
    }
}

/// What changed between two maps. Spaces are compared by their session id.
public struct SpaceMapDiff: Equatable, Sendable {
    public struct Placed: Equatable, Sendable {
        public var spaceID: UInt64
        public var displayID: String?
    }
    public struct Moved: Equatable, Sendable {
        public var spaceID: UInt64
        public var fromDisplayID: String?
        public var toDisplayID: String?
    }
    public struct CurrentChange: Equatable, Sendable {
        public var displayID: String?
        public var from: UInt64?
        public var to: UInt64?
    }

    public var added: [Placed]
    public var removed: [Placed]
    public var moved: [Moved]
    public var currentChanged: [CurrentChange]

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && moved.isEmpty && currentChanged.isEmpty }

    public init(from old: SpaceMap, to new: SpaceMap) {
        func owners(_ map: SpaceMap) -> [UInt64: String?] {
            var result: [UInt64: String?] = [:]
            for display in map.displays { for space in display.spaces { result[space.id] = .some(display.displayID) } }
            return result
        }
        let before = owners(old), after = owners(new)
        added = after.filter { before[$0.key] == nil }
            .map { Placed(spaceID: $0.key, displayID: $0.value) }.sorted { $0.spaceID < $1.spaceID }
        removed = before.filter { after[$0.key] == nil }
            .map { Placed(spaceID: $0.key, displayID: $0.value) }.sorted { $0.spaceID < $1.spaceID }
        moved = after.compactMap { id, owner in
            guard let previous = before[id], previous != owner else { return nil }
            return Moved(spaceID: id, fromDisplayID: previous, toDisplayID: owner)
        }.sorted { $0.spaceID < $1.spaceID }
        var changes: [CurrentChange] = []
        for display in new.displays {
            guard let old = old.displays.first(where: { $0.displayID == display.displayID }),
                  old.currentSpaceID != display.currentSpaceID else { continue }
            changes.append(CurrentChange(displayID: display.displayID, from: old.currentSpaceID, to: display.currentSpaceID))
        }
        currentChanged = changes
    }
}

/// How the Space source stands after the launch check.
public enum SpaceSourceState: String, Equatable, Sendable {
    case ready
    case disabled
    case guardTripped
    case missingSymbols
    case unexpectedShape
}
