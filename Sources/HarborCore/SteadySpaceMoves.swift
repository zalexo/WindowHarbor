import Foundation

/// Fullscreen Spaces that moved to another display while the displays stayed as they were.
///
/// macOS moves fullscreen Spaces by itself when a display leaves or returns. Such a move is not
/// the user's choice and must never be learned. A move in the Space map counts here only when
/// two map reads in a row saw the same displays and no display event happened between them or
/// during either read. The map is read without Accessibility, so a move made before
/// WindowHarbor could read windows (for example while it waited for the permission) is still
/// seen, while `FullscreenMoveEvidence` starts from the first window reading and would miss it.
///
/// Keyed by Space UUID. A fullscreen Space gets a new UUID each time a window enters
/// fullscreen, so a record never outlives its Space; records of Spaces no longer in the map
/// are dropped. Memory only; nothing is persisted.
public struct SteadySpaceMoves: Sendable {
    private struct Read: Sendable {
        var map: SpaceMap
        var eventsBefore: UInt64
        var eventsAfter: UInt64
        var isQuiet: Bool { eventsBefore == eventsAfter }
    }

    private var previous: Read?
    /// Space UUID to the display it was last moved to while the displays stayed put.
    public private(set) var destinations: [String: String] = [:]

    public init() {}

    /// Records one map read. `eventsBefore` and `eventsAfter` are the display event counter just
    /// before and just after the read. Answers the moves this read recorded.
    @discardableResult
    public mutating func observe(_ map: SpaceMap, eventsBefore: UInt64, eventsAfter: UInt64) -> [SpaceMapDiff.Moved] {
        let current = Read(map: map, eventsBefore: eventsBefore, eventsAfter: eventsAfter)
        defer { previous = current }
        let present = Set(map.displays.flatMap(\.spaces).compactMap(\.uuid))
        destinations = destinations.filter { present.contains($0.key) }
        guard let previous, Self.isSteady(from: previous, to: current) else { return [] }
        var recorded: [SpaceMapDiff.Moved] = []
        for moved in SpaceMapDiff(from: previous.map, to: map).moved {
            guard let to = moved.toDisplayID,
                  let entry = Self.entry(moved.spaceID, in: map), entry.kind == .fullscreen,
                  let uuid = entry.uuid,
                  Self.entry(moved.spaceID, in: previous.map)?.uuid == uuid else { continue }
            destinations[uuid] = to
            recorded.append(moved)
        }
        return recorded
    }

    /// True when `reading` shows a fullscreen window on the display its Space was moved to while
    /// the displays stayed put. The window's frame and its Space must agree on that display.
    public func confirms(_ reading: PlacementReading) -> Bool {
        guard reading.axFullScreen == true, !reading.displayID.isEmpty,
              let space = reading.space, space.kind == .fullscreen,
              let uuid = space.uuid, space.displayID == reading.displayID else { return false }
        return destinations[uuid] == reading.displayID
    }

    private static func isSteady(from old: Read, to new: Read) -> Bool {
        guard old.isQuiet, new.isQuiet, old.eventsAfter == new.eventsBefore,
              old.map.mode == .perDisplay, new.map.mode == .perDisplay else { return false }
        return displays(of: old.map) == displays(of: new.map)
    }

    private static func displays(of map: SpaceMap) -> Set<String> {
        Set(map.displays.compactMap(\.displayID))
    }

    private static func entry(_ id: UInt64, in map: SpaceMap) -> SpaceEntry? {
        map.displays.lazy.flatMap(\.spaces).first { $0.id == id }
    }
}

/// What stands on screen when WindowHarbor starts is the layout, whatever was saved before:
/// the displays may have changed while it was not running, and that new arrangement is the
/// one to keep. Until the first display event after the first trusted settle, the first
/// admitted reading of each fullscreen window is taken as it stands, display included. A
/// reading whose Space is known must agree with the window's frame on the display.
public enum LaunchLayout {
    public static func taken(_ readings: [PlacementReading], alreadyRead: Set<UUID>) -> Set<UUID> {
        Set(readings.filter { reading in
            guard reading.axFullScreen == true, !reading.displayID.isEmpty,
                  !alreadyRead.contains(reading.window.sessionID) else { return false }
            if let space = reading.space { return space.displayID == reading.displayID }
            return true
        }.map(\.window.sessionID))
    }
}
