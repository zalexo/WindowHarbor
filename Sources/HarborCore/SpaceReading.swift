import Foundation

/// Whether a window's desktop is on screen right now. `unknown` means "no data": the caller
/// then behaves exactly as it did before Spaces were read.
public enum SpaceVisibility: Equatable, Sendable {
    case shown, hidden, unknown
}

/// One Space as a trace line names it: the session id (for comparing) and the cleaned token.
/// The id is a counter of this login session; it is compared, never stored.
public struct WindowSpacePlace: Equatable, Sendable {
    public var id: UInt64
    /// `3417/desktop/AF32EA31`: id, kind, first eight characters of the UUID. Nothing else.
    public var token: String

    public init(id: UInt64, token: String) {
        self.id = id
        self.token = token
    }
}

/// What one read says about one window.
public struct WindowSpaceReading: Equatable, Sendable {
    public var visibility: SpaceVisibility
    /// Set only when the window is on exactly one Space known to the map.
    public var place: WindowSpacePlace?
    /// Display that owns that Space; nil for the shared "Main" entry or when unknown.
    public var displayID: String?
    /// Kind of that one Space.
    public var kind: SpaceKind?
    /// What may be stored in a profile for this window; nil when unknown or on several Spaces.
    public var evidence: SpaceEvidence?

    public init(visibility: SpaceVisibility, place: WindowSpacePlace? = nil, displayID: String? = nil,
                kind: SpaceKind? = nil, evidence: SpaceEvidence? = nil) {
        self.visibility = visibility
        self.place = place
        self.displayID = displayID
        self.kind = kind
        self.evidence = evidence
    }

    public static let unknown = WindowSpaceReading(visibility: .unknown)
}

/// Joins the Space ids of a window with the map. Pure.
public enum WindowSpaceResolution {
    public static func reading(spaceIDs: [UInt64], in map: SpaceMap) -> WindowSpaceReading {
        guard !spaceIDs.isEmpty else { return .unknown }
        var located: [(display: DisplaySpaces, entry: SpaceEntry)] = []
        for id in spaceIDs {
            guard let found = map.locate(spaceID: id) else { return .unknown }
            located.append(found)
        }
        // A display without a current Space cannot say whether its Spaces are shown.
        guard located.allSatisfy({ $0.display.currentSpaceID != nil }) else { return .unknown }
        let shown = located.contains { $0.display.currentSpaceID == $0.entry.id }
        let visibility: SpaceVisibility = shown ? .shown : .hidden
        // A window on several Spaces (shown on all desktops) has no single Space to name.
        guard located.count == 1, let only = located.first else { return WindowSpaceReading(visibility: visibility) }
        return WindowSpaceReading(visibility: visibility, place: map.place(for: only.entry),
                                  displayID: only.display.displayID, kind: only.entry.kind,
                                  evidence: map.evidence(for: only.entry, on: only.display))
    }

    /// A group of windows that share a frame: which member is which stays unknown, so the group
    /// has a reading only when every member is on the same single Space.
    public static func groupReading(_ lists: [[UInt64]], in map: SpaceMap) -> WindowSpaceReading {
        guard let first = lists.first, first.count == 1, lists.allSatisfy({ $0 == first }) else { return .unknown }
        return reading(spaceIDs: first, in: map)
    }
}

/// How the registry's window number for one window was found.
public enum WindowNumberLink: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case direct, correlated }
    case linked(UInt32, Source)
    /// The direct and the correlated number both exist and differ. Nothing is guessed.
    case mismatch
    case none

    /// `direct` is accepted only when this scan's listing holds that number for the same process.
    /// `owners` is the listing as number -> owner process; nil when no listing was available.
    public static func resolve(direct: UInt32?, correlated: UInt32?, processID: Int32,
                               owners: [UInt32: Int32]?) -> WindowNumberLink {
        let accepted = direct.flatMap { number in
            number > 0 && owners?[number] == processID ? number : nil
        }
        switch (accepted, correlated) {
        case let (direct?, correlated?):
            return direct == correlated ? .linked(direct, .direct) : .mismatch
        case let (direct?, nil): return .linked(direct, .direct)
        case let (nil, correlated?): return .linked(correlated, .correlated)
        case (nil, nil): return .none
        }
    }

    /// A cached number stays only while this scan's listing still has it with the same owner.
    public static func stillValid(_ number: UInt32, processID: Int32, owners: [UInt32: Int32]?) -> Bool {
        owners?[number] == processID
    }
}

/// How a read ended. `mapOnly` is the single read at settle, with no window calls.
public enum SpaceReadState: String, Equatable, Sendable {
    case stable, unstable, partial, mapOnly
}

/// What the summary lines say about the Spaces: the current Space of each display. No titles.
public struct SpaceTraceSummary: Equatable, Sendable {
    /// `37D8832A:1,5B66E96E:3419`, or `main:5` for the shared entry.
    public var currentSpaces: String
    public var state: SpaceReadState

    public init(map: SpaceMap, state: SpaceReadState) {
        let parts = map.displays.map { display -> String in
            let name = display.displayID == nil ? "main" : SpaceMap.prefix(display.displayID)
            return "\(name):\(display.currentSpaceID.map(String.init) ?? "-")"
        }
        currentSpaces = parts.isEmpty ? "-" : parts.joined(separator: ",")
        self.state = state
    }
}

/// Counts of one read, for the trace and the menu. No window is named.
public struct SpaceScanCounts: Equatable, Sendable {
    public var linked = 0
    public var unlinked = 0
    public var mismatched = 0
    public var shown = 0
    public var hidden = 0
    public var unknown = 0
    /// Windows of regular applications that the system lists on a hidden Space and
    /// Accessibility has never returned.
    public var unregisteredHidden = 0
    /// Windows of this read that the registry holds through discovery, not through public Accessibility.
    public var discovered = 0
    public var readMs = 0
    public var state: SpaceReadState = .stable

    public init() {}

    /// Windows the user would call "on other desktops".
    public var onOtherDesktops: Int { hidden + unregisteredHidden }
}

public enum SpaceMenuText {
    /// "2 windows on other desktops"; nil when there is nothing to say.
    public static func otherDesktopsLine(count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 window on another desktop" : "\(count) windows on other desktops"
    }
}

extension SpaceMap {
    func locate(spaceID: UInt64) -> (display: DisplaySpaces, entry: SpaceEntry)? {
        for display in displays {
            if let entry = display.spaces.first(where: { $0.id == spaceID }) { return (display, entry) }
        }
        return nil
    }

    /// What a profile may keep of one Space: its UUID, kind, display and, for a desktop, its
    /// 1-based position among the desktops of that display. Never the session id.
    func evidence(for entry: SpaceEntry, on display: DisplaySpaces) -> SpaceEvidence {
        var ordinal: Int?
        if entry.kind == .desktop {
            let desktops = display.spaces.filter { $0.kind == .desktop }
            ordinal = desktops.firstIndex(where: { $0.id == entry.id }).map { $0 + 1 }
        }
        return SpaceEvidence(uuid: entry.uuid, kind: entry.kind, displayID: display.displayID, ordinal: ordinal)
    }

    func place(for entry: SpaceEntry) -> WindowSpacePlace {
        WindowSpacePlace(id: entry.id, token: Self.token(entry))
    }

    static func token(_ entry: SpaceEntry) -> String {
        "\(entry.id)/\(entry.kind.token)/\(prefix(entry.uuid))"
    }

    /// The line of one display, as `summaryLines` prints it.
    public func summaryLine(of display: DisplaySpaces) -> String {
        let spaces = display.spaces.map(Self.token)
        let current = display.currentSpaceID.map(String.init) ?? "-"
        let name = display.displayID == nil ? "main" : Self.prefix(display.displayID)
        return "display=\(name) current=\(current) spaces=\(spaces.joined(separator: ","))"
    }
}
