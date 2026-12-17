import Foundation

/// A single window of an application replaced by a new single window, as an update or a restart
/// of the application does.
///
/// Seen on 9 December 2026: Orca updated itself while only the laptop display was connected. Its
/// one window closed and ten seconds later a new one opened, fullscreen on the laptop. The saved
/// rows of the old window in other display setups named an external display, but nothing tied them
/// to the new window, so when the displays came back it stayed on the laptop.
///
/// The rule uses the application's bundle identifier only, never a title: an application whose only
/// window closed, and which within `limit` shows exactly one new window, is taken to have replaced
/// it. Two windows closing, a second window appearing, or the old window coming back cancel it.
/// A window that already existed when the old one closed is not new, even when this is its first
/// readable scan: it was minimized, or stood on a desktop that was not shown.
/// Pure: the Engine feeds it the transitions of each scan and the windows it still tracks.
public struct WindowSuccession: Sendable {
    public static let defaultLimit: TimeInterval = 60

    public let limit: TimeInterval
    private struct Closure {
        var sessionID: UUID
        var at: Date
        /// System window number of the closed window, when it was known.
        var number: UInt32?
        /// Every system window number listed while the closed window was still there.
        var listedBefore: Set<UInt32>
    }
    /// Per application: its last only window.
    private var closed: [String: Closure] = [:]
    /// What the scan before this one knew.
    private var previousWindows: [String: Set<UUID>] = [:]
    private var previousNumbers: [UUID: UInt32] = [:]
    private var lastListed: Set<UInt32> = []

    public init(limit: TimeInterval = WindowSuccession.defaultLimit) {
        self.limit = limit
    }

    /// Returns old → new session IDs for the windows replaced in this scan.
    /// `windowsByBundle` holds every window known after the scan: tracked ones, appeared ones
    /// included, and minimized ones. `numbers` are the system window numbers known for them, and
    /// `listed` every number in the system listing of this scan, nil when it was unavailable.
    public mutating func observe(_ transitions: [WindowSpaceTransition],
                                 windowsByBundle: [String: Set<UUID>],
                                 numbers: [UUID: UInt32] = [:],
                                 listed: Set<UInt32>? = nil,
                                 at now: Date) -> [UUID: UUID] {
        defer {
            previousWindows = windowsByBundle
            previousNumbers = numbers
            if let listed { lastListed = listed }
        }
        closed = closed.filter { entry in
            let age = now.timeIntervalSince(entry.value.at)
            return age >= 0 && age <= limit
        }
        var closedNow: [String: [UUID]] = [:]
        var appearedNow: [String: [UUID]] = [:]
        for transition in transitions {
            switch transition {
            case let .closed(bundleID, sessionID, _, _):
                closedNow[bundleID, default: []].append(sessionID)
            case let .appeared(bundleID, sessionID, _, _, _):
                appearedNow[bundleID, default: []].append(sessionID)
            default:
                continue
            }
        }
        for (bundleID, ids) in closedNow {
            let new = Set(appearedNow[bundleID] ?? []).subtracting(previousWindows[bundleID] ?? [])
            let others = windowsByBundle[bundleID, default: []].subtracting(new)
            if ids.count == 1, others.isEmpty {
                closed[bundleID] = Closure(sessionID: ids[0], at: now, number: previousNumbers[ids[0]],
                                           listedBefore: lastListed)
            } else {
                closed[bundleID] = nil
            }
        }
        var replaced: [UUID: UUID] = [:]
        for (bundleID, ids) in appearedNow {
            guard let old = closed.removeValue(forKey: bundleID) else { continue }
            guard ids.count == 1, windowsByBundle[bundleID] == [ids[0]], ids[0] != old.sessionID else { continue }
            // The same number is the same window under a new ID; that is not a window of its own.
            if let number = numbers[ids[0]], number != old.number, old.listedBefore.contains(number) { continue }
            replaced[old.sessionID] = ids[0]
        }
        // An application with a pending closure that shows any window again, appeared or not,
        // no longer has a single new window to give the old place to.
        for bundleID in closed.keys where closedNow[bundleID] == nil
            && !windowsByBundle[bundleID, default: []].isEmpty {
            closed[bundleID] = nil
        }
        return replaced
    }
}
