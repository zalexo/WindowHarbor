import Foundation

/// One restored window's geometry before `restore` moved or resized it.
public struct PreRestoreWindowFrame: Equatable, Sendable {
    public var window: WindowIdentity
    public var frame: Frame

    public init(window: WindowIdentity, frame: Frame) {
        self.window = window
        self.frame = frame
    }
}

/// Single-step windowed geometry snapshot for one environment key.
public struct RestoreUndoSnapshot: Equatable, Sendable {
    public var environmentKey: String
    public var epoch: Int
    public var windows: [PreRestoreWindowFrame]

    public init(environmentKey: String, epoch: Int,
                windows: [PreRestoreWindowFrame]) {
        self.environmentKey = environmentKey
        self.epoch = epoch
        self.windows = windows
    }
}

/// Single-step in-memory undo buffer for the most recent geometry restore.
/// Does not read or write `profiles.json` or `profiles.json.backup`.
public struct RestoreUndoBuffer: Equatable, Sendable {
    public private(set) var latest: RestoreUndoSnapshot?

    public init() {}

    public var canUndo: Bool { latest != nil }

    /// Records a pre-restore snapshot if the restore finished in the same epoch and changed at least one window.
    /// If the epoch advanced during restore, the partial or superseded restore cannot overwrite undo state
    /// and any older undo entry is invalidated.
    @discardableResult
    public mutating func record(environmentKey: String, expectedEpoch: Int, currentEpoch: Int,
                                windows: [PreRestoreWindowFrame]) -> Bool {
        guard currentEpoch == expectedEpoch else {
            latest = nil
            return false
        }
        guard !windows.isEmpty else { return false }
        latest = RestoreUndoSnapshot(
            environmentKey: environmentKey,
            epoch: expectedEpoch,
            windows: windows
        )
        return true
    }

    /// Consumes and returns the single stored snapshot if it matches the active environment key and epoch.
    /// A second call without a new restore returns `nil`.
    public mutating func consume(forEnvironmentKey environmentKey: String? = nil,
                                 currentEpoch: Int? = nil) -> RestoreUndoSnapshot? {
        guard let snapshot = latest else { return nil }
        if let currentEpoch, snapshot.epoch != currentEpoch {
            latest = nil
            return nil
        }
        if let environmentKey, snapshot.environmentKey != environmentKey {
            return nil
        }
        latest = nil
        return snapshot
    }

    /// Clears any stored snapshot (for example when a new topology transition begins).
    public mutating func clear() {
        latest = nil
    }
}
