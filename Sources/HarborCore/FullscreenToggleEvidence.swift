import Foundation

/// Windows whose fullscreen state changed between two readings of one stable scope.
///
/// macOS does not turn a window fullscreen or back by itself while the displays stay put; the user
/// does. The Engine reads only windows whose restore failed through this rule: a failed
/// window is not learned, because macOS may have left it anywhere, until the user changes it.
/// The scope is the same as for `FullscreenMoveEvidence`, so a display change, a restore pass or a
/// relocation by WindowHarbor itself starts again from a baseline and never counts as a change.
public struct FullscreenToggleEvidence: Sendable {
    private var scope: FullscreenMoveEvidence.Scope?
    private var states: [UUID: Bool] = [:]

    public init() {}

    /// Records this pass and returns the windows read fullscreen in one pass and not in the
    /// other. A window missing from `readings`, or read without a display or a fullscreen state,
    /// loses its baseline.
    public mutating func observe(_ readings: [PlacementReading], scope: FullscreenMoveEvidence.Scope) -> Set<UUID> {
        if self.scope != scope { self.scope = scope; states = [:] }
        var next: [UUID: Bool] = [:]
        var toggled: Set<UUID> = []
        for reading in readings where !reading.displayID.isEmpty {
            guard let fullscreen = reading.axFullScreen else { continue }
            let id = reading.window.sessionID
            if let before = states[id], before != fullscreen { toggled.insert(id) }
            next[id] = fullscreen
        }
        states = next
        return toggled
    }
}
