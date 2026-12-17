import Foundation

/// Read-only description of one saved display setup, for presentation only.
/// Display names and counts: no window identities, frames, identifiers or titles.
public struct SavedSetupSummary: Equatable, Sendable {
    public var environmentKey: String
    public var displayLabels: [String]
    public var savedWindows: Int
    /// Newest change among the saved rows; nil for a setup without rows.
    public var lastChange: Date?

    public init(environmentKey: String, displayLabels: [String], savedWindows: Int, lastChange: Date? = nil) {
        self.environmentKey = environmentKey
        self.displayLabels = displayLabels
        self.savedWindows = savedWindows
        self.lastChange = lastChange
    }

    public var title: String { displayLabels.joined(separator: " + ") }

    /// The stored display name, or its size in points when the system gave no name.
    public static func label(for display: Display) -> String {
        let name = display.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return "\(Int(display.frame.width.rounded()))×\(Int(display.frame.height.rounded()))"
    }

    /// Deterministic order: fewer displays first, then by title. Within a setup the built-in
    /// display comes first, the others left to right. Order is presentation, not identity.
    public static func summaries(from database: ProfileDatabase) -> [SavedSetupSummary] {
        database.profiles.map { key, profile in
            let displays = profile.environment.displays.sorted {
                if $0.builtIn != $1.builtIn { return $0.builtIn }
                if $0.frame.x != $1.frame.x { return $0.frame.x < $1.frame.x }
                return $0.id < $1.id
            }
            return SavedSetupSummary(environmentKey: key, displayLabels: displays.map(label(for:)),
                                     savedWindows: profile.placements.count,
                                     lastChange: profile.placements.map(\.updatedAt).max())
        }.sorted {
            ($0.displayLabels.count, $0.title, $0.environmentKey) < ($1.displayLabels.count, $1.title, $1.environmentKey)
        }
    }
}
