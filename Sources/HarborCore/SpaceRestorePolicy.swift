import Foundation

/// What one stable Space read says about one window, reduced to what the restore rule needs.
/// Absent (`nil` in the observation) when no source, an unstable or partial read, or no reading:
/// the window then takes exactly the path it took before Spaces were read.
public struct SpaceRestoreFacts: Equatable, Sendable {
    /// True only when the bracketing maps were equal and every call of the read was answered.
    public var stable: Bool
    public var mode: SpaceMap.Mode
    public var visibility: SpaceVisibility
    /// Kind of the one Space the window is on; nil when it is on several or none is known.
    public var kind: SpaceKind?
    /// Display that owns that Space; nil for the shared "Main" entry or when unknown.
    public var displayID: String?

    public init(stable: Bool, mode: SpaceMap.Mode, visibility: SpaceVisibility,
                kind: SpaceKind?, displayID: String?) {
        self.stable = stable
        self.mode = mode
        self.visibility = visibility
        self.kind = kind
        self.displayID = displayID
    }
}

/// The one restore rule that uses Spaces. Pure.
///
/// A windowed window on a desktop that is not shown is left alone while that desktop belongs to
/// a display other than the one saved for the window. Writing a frame on another display would
/// make macOS take the window out of its hidden desktop and put it on the desktop that display
/// shows. Every other case, including every missing or doubtful reading, is restored as before.
public enum SpaceRestorePolicy {
    /// `true` means "restore as today"; `false` means "wait for the desktop to be shown".
    /// Used by the restore loop and by the pending-window test in `capture`: they must agree,
    /// or capture would start a restore that only defers, again and again.
    public static func mayRestoreNow(facts: SpaceRestoreFacts?, axFullScreen: Bool?,
                                     savedDisplayID: String) -> Bool {
        guard let facts, facts.stable, facts.mode == .perDisplay,
              facts.visibility == .hidden, facts.kind == .desktop,
              let owner = facts.displayID, !owner.isEmpty,
              axFullScreen == false else { return true }
        return owner.caseInsensitiveCompare(savedDisplayID) == .orderedSame
    }
}

public enum SpaceRestoreText {
    /// "2 windows wait for their desktops"; nil when nothing waits.
    public static func waitingLine(deferred: Int) -> String? {
        guard deferred > 0 else { return nil }
        return deferred == 1 ? "1 window waits for its desktop" : "\(deferred) windows wait for their desktops"
    }
}
