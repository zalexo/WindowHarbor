import Foundation

/// Reaching windows on desktops never shown since launch.
/// Everything here is pure. The system calls sit behind closures in the app target.

/// Time and range limits of the search. The budgets are per scan, not per search: a search is cut into
/// slices, one slice in each ordinary scan, and each process resumes where its last slice stopped.
/// Chosen on 16 November 2026 after the in-app run, which cost about 0.2 ms per element id (400 ms
/// for 2000 ids in one scan) against 14 to 37 microseconds in the standalone probe.
public struct HiddenDiscoveryLimits: Equatable, Sendable {
    /// Highest element id tried per process, exclusive. Resuming makes a larger range cheap: it costs
    /// more scans, not a longer stop in any one of them.
    public var maxElementID: UInt64
    /// Budget of one process in one scan. Half of the scan budget, so two processes share a scan.
    public var perProcessNanoseconds: UInt64
    /// Budget of all processes in one scan.
    public var totalNanoseconds: UInt64

    public init(maxElementID: UInt64 = 4000, perProcessNanoseconds: UInt64 = 60_000_000,
                totalNanoseconds: UInt64 = 120_000_000) {
        self.maxElementID = maxElementID
        self.perProcessNanoseconds = perProcessNanoseconds
        self.totalNanoseconds = totalNanoseconds
    }

    public static let standard = HiddenDiscoveryLimits()
}

/// One process launch: a pid alone is reused by the system, so the launch date is part of the key.
public struct ProcessLaunchKey: Hashable, Sendable {
    public var processID: Int32
    public var launchDate: Date?

    public init(processID: Int32, launchDate: Date?) {
        self.processID = processID
        self.launchDate = launchDate
    }
}

/// What one search of one process found.
public struct HiddenSearchResult<Element> {
    /// Windows whose number was wanted, with the element that answered for them.
    public var found: [(number: UInt32, element: Element)]
    /// Element ids tried.
    public var scanned: Int
    /// True when time ended the search before every wanted number was found and before the last id.
    public var budgetHit: Bool
    /// The next element id to try; where a later slice resumes.
    public var nextID: UInt64 = 0

    public init(found: [(number: UInt32, element: Element)], scanned: Int, budgetHit: Bool, nextID: UInt64 = 0) {
        self.found = found
        self.scanned = scanned
        self.budgetHit = budgetHit
        self.nextID = nextID
    }
}

public enum HiddenWindowSearch {
    public static let windowRole = "AXWindow"
    public static let standardSubrole = "AXStandardWindow"

    /// Tries element ids from `startID` upward. An element counts only when its role is a window, its window
    /// number is one of the wanted numbers and its subrole is the standard window. Reads nothing else, and
    /// reads in that order, so the subrole is read only for a window somebody asked for.
    /// Stops at the first of: every wanted number found, the last id, `deadline` (an absolute clock
    /// value in nanoseconds), or the per-process budget.
    public static func run<Element>(
        wanted: Set<UInt32>,
        startID: UInt64 = 0,
        limits: HiddenDiscoveryLimits,
        deadline: UInt64,
        clock: () -> UInt64,
        element: (UInt64) -> Element?,
        role: (Element) -> String?,
        subrole: (Element) -> String?,
        number: (Element) -> UInt32?
    ) -> HiddenSearchResult<Element> {
        let started = clock()
        let ownEnd = started &+ limits.perProcessNanoseconds
        let end = min(ownEnd, deadline)
        var remaining = wanted
        var found: [(number: UInt32, element: Element)] = []
        var scanned = 0
        var budgetHit = false
        var id = startID
        while id < limits.maxElementID, !remaining.isEmpty {
            if clock() >= end { budgetHit = true; break }
            scanned += 1
            defer { id += 1 }
            guard let candidate = element(id), role(candidate) == windowRole,
                  let windowNumber = number(candidate), remaining.contains(windowNumber),
                  subrole(candidate) == standardSubrole else { continue }
            remaining.remove(windowNumber)
            found.append((windowNumber, candidate))
        }
        return HiddenSearchResult(found: found, scanned: scanned, budgetHit: budgetHit, nextID: id)
    }
}

/// One slice of work: a process, the numbers wanted in it and the element id to start from.
public struct HiddenSearchTarget: Equatable, Sendable {
    public var key: ProcessLaunchKey
    public var numbers: Set<UInt32>
    public var startID: UInt64
}

/// Where the search of one process launch stopped, and which wanted numbers it was started for.
public struct HiddenSearchCursor: Equatable, Sendable {
    public var nextID: UInt64
    public var known: Set<UInt32>
}

/// Which processes deserve a slice of search now, and where each one resumes. A process has one cursor
/// per launch. A search starts at id 0 when the process has a wanted number its cursor does not know,
/// and otherwise continues from the cursor until the id limit; at the limit it rests until the caller
/// forces a new round (once after each settle). Memory only; a cursor ends with the process launch.
public struct HiddenWindowTargeting: Equatable, Sendable {
    private var cursors: [ProcessLaunchKey: HiddenSearchCursor] = [:]

    public init() {}

    /// Slices to run, least progress first so that no process waits behind a long one.
    public func targets(wanted: [ProcessLaunchKey: Set<UInt32>], force: Bool,
                        maxElementID: UInt64) -> [HiddenSearchTarget] {
        var result: [HiddenSearchTarget] = []
        for (key, numbers) in wanted where !numbers.isEmpty {
            guard let cursor = cursors[key], numbers.isSubset(of: cursor.known) else {
                result.append(HiddenSearchTarget(key: key, numbers: numbers, startID: 0))
                continue
            }
            if cursor.nextID < maxElementID {
                result.append(HiddenSearchTarget(key: key, numbers: numbers, startID: cursor.nextID))
            } else if force {
                result.append(HiddenSearchTarget(key: key, numbers: numbers, startID: 0))
            }
        }
        return result.sorted { ($0.startID, $0.key.processID) < ($1.startID, $1.key.processID) }
    }

    /// Call after a slice really ran; skipped processes keep their cursor.
    public mutating func record(_ key: ProcessLaunchKey, numbers: Set<UInt32>, nextID: UInt64) {
        cursors[key] = HiddenSearchCursor(nextID: nextID, known: numbers)
    }

    /// Forgets processes that are gone or relaunched, and numbers that are no longer wanted. A number that
    /// comes back later is new, and starts the search again from id 0.
    public mutating func prune(running: Set<ProcessLaunchKey>, wanted: [ProcessLaunchKey: Set<UInt32>]) {
        for key in Array(cursors.keys) {
            guard running.contains(key), var cursor = cursors[key] else { cursors.removeValue(forKey: key); continue }
            cursor.known.formIntersection(wanted[key] ?? [])
            if cursor.known.isEmpty { cursors.removeValue(forKey: key) } else { cursors[key] = cursor }
        }
    }

    /// Processes that still have a wanted number and have not tried every id for it.
    public func unfinishedCount(wanted: [ProcessLaunchKey: Set<UInt32>], maxElementID: UInt64) -> Int {
        wanted.filter { key, numbers in
            guard !numbers.isEmpty else { return false }
            guard let cursor = cursors[key], numbers.isSubset(of: cursor.known) else { return true }
            return cursor.nextID < maxElementID
        }.count
    }

    public var cursorCount: Int { cursors.count }
    public func cursor(for key: ProcessLaunchKey) -> HiddenSearchCursor? { cursors[key] }
}

/// What one discovery run did, for the trace. Counts and a duration only; no window is named.
public struct HiddenDiscoverySummary: Equatable, Sendable {
    public var processes = 0
    public var wanted = 0
    public var found = 0
    public var scannedIDs = 0
    public var milliseconds = 0
    public var budgetHit = false
    /// Processes that still have a wanted window and ids left to try.
    public var unfinished = 0

    public init(processes: Int = 0, wanted: Int = 0, found: Int = 0, scannedIDs: Int = 0,
                milliseconds: Int = 0, budgetHit: Bool = false, unfinished: Int = 0) {
        self.processes = processes
        self.wanted = wanted
        self.found = found
        self.scannedIDs = scannedIDs
        self.milliseconds = milliseconds
        self.budgetHit = budgetHit
        self.unfinished = unfinished
    }
}
