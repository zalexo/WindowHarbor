import Foundation

public struct Frame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }

    public func intersectionArea(with other: Frame) -> Double {
        max(0, min(x + width, other.x + other.width) - max(x, other.x)) *
        max(0, min(y + height, other.y + other.height) - max(y, other.y))
    }

    public func normalized(in area: Frame) -> Frame {
        Frame(x: (x - area.x) / area.width, y: (y - area.y) / area.height,
              width: width / area.width, height: height / area.height)
    }

    public func restored(in area: Frame) -> Frame {
        let w = min(max(width * area.width, 1), area.width)
        let h = min(max(height * area.height, 1), area.height)
        return Frame(x: min(max(area.x + x * area.width, area.x), area.x + area.width - w),
                     y: min(max(area.y + y * area.height, area.y), area.y + area.height - h),
                     width: w, height: h)
    }

    public func approximatelyEquals(_ other: Frame, tolerance: Double = 4) -> Bool {
        abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance &&
        abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

public struct Display: Codable, Equatable, Sendable {
    /// UUID is preferred; hardware identity is retained for future user-confirmed aliases.
    public var id: String
    public var name: String
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32
    public var builtIn: Bool
    public var frame: Frame
    public var visibleFrame: Frame

    public init(id: String, name: String, vendor: UInt32 = 0, model: UInt32 = 0,
                serial: UInt32 = 0, builtIn: Bool = false, frame: Frame, visibleFrame: Frame) {
        self.id = id; self.name = name; self.vendor = vendor; self.model = model
        self.serial = serial; self.builtIn = builtIn; self.frame = frame; self.visibleFrame = visibleFrame
    }
}

public struct Environment: Codable, Equatable, Sendable {
    public var displays: [Display]
    public init(displays: [Display]) { self.displays = displays }
    /// Order-independent, includes the active set and relative arrangement in points.
    /// Geometry changes form separate profiles; no independent rotation/scale key yet.
    public var key: String {
        displays.sorted { $0.id < $1.id }.map {
            let f = $0.frame
            return "\($0.id):" + [f.x, f.y, f.width, f.height].map(Self.points).joined(separator: ",")
        }.joined(separator: "|")
    }
    /// Whole points. A damaged profile file can hold a number no `Int` can: converting it directly
    /// would end the app while loading, before recovery from the backup could be offered.
    private static func points(_ value: Double) -> String {
        Int(exactly: value.rounded()).map(String.init) ?? "invalid"
    }
    public var isUsable: Bool {
        !displays.isEmpty && Set(displays.map(\.id)).count == displays.count &&
        displays.allSatisfy { display in
            display.frame.isValid && display.visibleFrame.isValid
                && [display.frame, display.visibleFrame].allSatisfy { f in
                    [f.x, f.y, f.width, f.height].allSatisfy { Int(exactly: $0.rounded()) != nil }
                }
        }
    }
    public func display(for frame: Frame) -> Display? {
        displays.filter { $0.frame.intersectionArea(with: frame) > 0 }
            .max { $0.frame.intersectionArea(with: frame) < $1.frame.intersectionArea(with: frame) }
    }
}

public struct WindowIdentity: Codable, Equatable, Sendable {
    /// Generated for a live AX element. Never reuses a PID or CGWindowID as a durable ID.
    public var sessionID: UUID
    public var bundleID: String
    public var accessibilityID: String?
    /// Optional evidence scoped to this boot and this owning process launch, not document identity.
    public var lifetime: WindowLifetimeReference?
    public init(sessionID: UUID, bundleID: String, accessibilityID: String? = nil,
                lifetime: WindowLifetimeReference? = nil) {
        self.sessionID = sessionID; self.bundleID = bundleID; self.accessibilityID = accessibilityID
        self.lifetime = lifetime
    }
}

public enum WindowMode: String, Codable, Sendable {
    case floating, maximized, nativeFullScreen, unknown
}

/// What a profile keeps of one desktop. Never the session id (`ManagedSpaceID`), a window
/// number or a title. A fullscreen Space gets a new UUID at every entry, so it is never an identity.
public struct SpaceEvidence: Codable, Equatable, Sendable {
    /// Space UUID; nil when the system gave none (the first desktop of the main display).
    public var uuid: String?
    public var kind: SpaceKind
    /// Display the Space belonged to, when known.
    public var displayID: String?
    /// 1-based position among the desktops of that display; nil for other kinds.
    public var ordinal: Int?

    public init(uuid: String?, kind: SpaceKind, displayID: String?, ordinal: Int?) {
        self.uuid = uuid; self.kind = kind; self.displayID = displayID; self.ordinal = ordinal
    }
}

/// The desktops of each display as last seen in an admitted save for one display setup, with the
/// boot time of the Mac at that moment. Space UUIDs are trusted only while the boot time matches:
/// whether they survive a restart of the Mac is not measured yet.
public struct SpaceLayout: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public var displayID: String
        public var spaces: [SpaceEvidence]
        public init(displayID: String, spaces: [SpaceEvidence]) {
            self.displayID = displayID; self.spaces = spaces
        }
    }

    public var rows: [Row]
    /// `kern.boottime` when read; a different value means the Mac restarted.
    public var bootTime: Date

    public init(rows: [Row], bootTime: Date) { self.rows = rows; self.bootTime = bootTime }

    /// Desktops only: fullscreen Spaces come and go and would rewrite the file at every entry.
    /// A display the system did not name by UUID (the shared "Main" entry) has no row.
    public init(map: SpaceMap, bootTime: Date) {
        rows = map.displays.compactMap { display in
            guard let id = display.displayID else { return nil }
            let desktops = display.spaces.filter { $0.kind == .desktop }
            guard !desktops.isEmpty else { return nil }
            return Row(displayID: id, spaces: desktops.map { map.evidence(for: $0, on: display) })
        }
        self.bootTime = bootTime
    }

    /// A clock step moves `kern.boottime` by seconds; a restart of the Mac moves it by minutes.
    public static let bootTimeTolerance: TimeInterval = 60

    public func isTrusted(bootTime current: Date?) -> Bool {
        guard let current else { return false }
        return abs(current.timeIntervalSince(bootTime)) <= Self.bootTimeTolerance
    }

    /// The layout to store after a read: the fresh rows, and the stored boot time while it still
    /// matches, so that a clock step does not rewrite the file.
    public func updated(with fresh: SpaceLayout) -> SpaceLayout {
        isTrusted(bootTime: fresh.bootTime) ? SpaceLayout(rows: fresh.rows, bootTime: bootTime) : fresh
    }

    /// For the trace after a restart: how many stored desktop UUIDs the new layout still has.
    public func uuidOverlap(with other: SpaceLayout) -> (stored: Int, stillPresent: Int) {
        let mine = rows.flatMap(\.spaces).compactMap(\.uuid)
        let theirs = Set(other.rows.flatMap(\.spaces).compactMap(\.uuid))
        return (mine.count, mine.filter { theirs.contains($0) }.count)
    }
}

public struct Placement: Codable, Equatable, Sendable {
    public var window: WindowIdentity
    /// Display UUID already known for this window. A missing Space id does not clear it,
    /// and no fabricated Apple Space id is stored beside it.
    public var displayID: String
    public var normalizedFrame: Frame
    public var mode: WindowMode
    public var updatedAt: Date
    /// The desktop the window was on when the frame was learned. Optional and absent from the
    /// file when unknown. Trusted only while `Profile.spaces` carries the current boot time.
    public var space: SpaceEvidence?
    public init(window: WindowIdentity, displayID: String, normalizedFrame: Frame,
                mode: WindowMode, updatedAt: Date = Date(), space: SpaceEvidence? = nil) {
        self.window = window; self.displayID = displayID; self.normalizedFrame = normalizedFrame
        self.mode = mode; self.updatedAt = updatedAt; self.space = space
    }
    public func targetFrame(on display: Display) -> Frame {
        mode == .maximized ? display.visibleFrame : normalizedFrame.restored(in: display.visibleFrame)
    }
}

public struct Profile: Codable, Sendable {
    public var environment: Environment
    public var placements: [Placement]
    /// Desktops of each display as last seen in an admitted save. Optional and absent from the
    /// file unless Spaces were read. Not part of `Environment.key`: a new desktop is not a new profile.
    public var spaces: SpaceLayout?
    public init(environment: Environment, placements: [Placement] = [], spaces: SpaceLayout? = nil) {
        self.environment = environment; self.placements = placements; self.spaces = spaces
    }
    /// Preserve rows that this update does not mention. Minimized, unreadable,
    /// and fullscreen windows stay saved when learning omits them.
    public mutating func merge(_ updates: [Placement]) {
        for update in updates {
            if let index = placements.firstIndex(where: { $0.window.sessionID == update.window.sessionID }) {
                let old = placements[index]
                if old.window != update.window || old.displayID != update.displayID ||
                    old.normalizedFrame != update.normalizedFrame || old.mode != update.mode ||
                    old.space != update.space {
                    placements[index] = update
                }
            } else { placements.append(update) }
        }
    }
}

/// One live geometry reading. `axFullScreen` nil means the attribute was missing, not false.
public struct PlacementReading: Equatable, Sendable {
    public var window: WindowIdentity
    public var axFullScreen: Bool?
    public var displayID: String
    public var frame: Frame
    public var visibleFrame: Frame
    /// The desktop read in the same scan; nil when unknown, which keeps what is stored.
    public var space: SpaceEvidence?

    public init(window: WindowIdentity, axFullScreen: Bool?, displayID: String, frame: Frame,
                visibleFrame: Frame, space: SpaceEvidence? = nil) {
        self.window = window; self.axFullScreen = axFullScreen; self.displayID = displayID
        self.frame = frame; self.visibleFrame = visibleFrame; self.space = space
    }
}

/// Tells a fullscreen window moved while the displays were stable from one that a display
/// transition left somewhere else. A window counts as moved when, after an admitted reading
/// on one display, two consecutive admitted readings of the same scope show it fullscreen on
/// another display: one deviating reading is only a candidate and is dropped if the next one
/// disagrees. The mark stays while the window remains on that display. A scope is one
/// environment, one transition epoch and one gate generation, so a display change, restore
/// pass or relocation starts again without baselines: the first reading after any of them
/// is never a move. Memory only; nothing is persisted.
///
/// An ordinary (not fullscreen) reading is a baseline too. macOS never turns a window
/// fullscreen by itself, so a window seen ordinary on one display and then fullscreen on
/// another inside one scope was made fullscreen there by the user. Seen on the Mac on
/// 18 November 2026: Firefox and Zoom opened on the laptop went fullscreen on an external
/// display, the move was refused, and a later restore sent Firefox back to the laptop.
public struct FullscreenMoveEvidence: Sendable {
    public struct Scope: Equatable, Sendable {
        public var environmentKey: String
        public var epoch: Int
        public var generation: Int
        public init(environmentKey: String, epoch: Int, generation: Int) {
            self.environmentKey = environmentKey; self.epoch = epoch; self.generation = generation
        }
    }

    private struct Entry: Sendable {
        /// Display confirmed by the first reading of the scope or by two agreeing readings.
        var displayID: String
        /// A different display seen in the latest reading only.
        var candidate: String?
        /// `displayID` was reached by a confirmed move inside the scope.
        var moved: Bool
    }

    private var scope: Scope?
    private var entries: [UUID: Entry] = [:]

    public init() {}

    /// Records this pass and returns the windows that are on a fullscreen display reached by
    /// a confirmed move inside `scope`. An ordinary reading becomes the window's baseline. A
    /// window missing from `readings`, or read without a display or a fullscreen state,
    /// loses its baseline.
    public mutating func observe(_ readings: [PlacementReading], scope: Scope) -> Set<UUID> {
        if self.scope != scope { self.scope = scope; entries = [:] }
        var next: [UUID: Entry] = [:]
        var moved: Set<UUID> = []
        for reading in readings where reading.axFullScreen != nil && !reading.displayID.isEmpty {
            let id = reading.window.sessionID
            guard reading.axFullScreen == true else {
                next[id] = Entry(displayID: reading.displayID, candidate: nil, moved: false)
                continue
            }
            guard var entry = entries[id] else {
                next[id] = Entry(displayID: reading.displayID, candidate: nil, moved: false)
                continue
            }
            if reading.displayID == entry.displayID {
                entry.candidate = nil
            } else if reading.displayID == entry.candidate {
                entry = Entry(displayID: reading.displayID, candidate: nil, moved: true)
            } else {
                entry.candidate = reading.displayID
            }
            next[id] = entry
            if entry.moved && entry.candidate == nil { moved.insert(id) }
        }
        entries = next
        return moved
    }

    /// Manual Save accepted these positions: each reading with a known fullscreen state
    /// becomes the baseline of its window, without a candidate or a move mark. Other windows
    /// keep what they had.
    public mutating func rebase(_ readings: [PlacementReading], scope: Scope) {
        if self.scope != scope { self.scope = scope; entries = [:] }
        for reading in readings where reading.axFullScreen != nil && !reading.displayID.isEmpty {
            entries[reading.window.sessionID] = Entry(displayID: reading.displayID, candidate: nil, moved: false)
        }
    }
}

/// Which readings learning may merge. For `axFullScreen == true`, learning records `.nativeFullScreen`
/// on the observed display when the window is new to the profile, remains on the same display,
/// is confirmed manually (`manual == true`), or is listed in `movedWhileStable`
/// (see `FullscreenMoveEvidence`). Otherwise automatic capture refuses to overwrite an existing
/// placement's `displayID` with a different display (preventing cable-unplug fullscreen
/// collapse onto the laptop display from overwriting the saved external monitor).
/// Nil does not downgrade a saved mode; with nothing saved it is recorded as `.unknown`, not floating.
/// Callers merge the result — they must not replace the whole scan with it.
public enum PlacementLearning {
    public static func updates(
        from readings: [PlacementReading],
        saved: [Placement],
        pendingSessionIDs: Set<UUID> = [],
        manual: Bool = false,
        movedWhileStable: Set<UUID> = [],
        keepStoredSpace: Bool = true
    ) -> [Placement] {
        let existing = Dictionary(
            saved.map { ($0.window.sessionID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        return readings.compactMap { reading in
            guard !pendingSessionIDs.contains(reading.window.sessionID) else {
                return nil
            }
            // No display on this reading: do not replace a placement that already has one,
            // and do not insert a row with a blank id. Space id is not a substitute.
            guard !reading.displayID.isEmpty else { return nil }
            let old = existing[reading.window.sessionID]
            // An unknown desktop keeps what is stored; it never clears it. After a restart of the
            // Mac the caller turns `keepStoredSpace` off, so an old UUID is not carried as new.
            let space = reading.space ?? (keepStoredSpace ? old?.space : nil)
            switch reading.axFullScreen {
            case .some(true):
                guard let old else {
                    return Placement(
                        window: reading.window,
                        displayID: reading.displayID,
                        normalizedFrame: reading.visibleFrame.normalized(in: reading.visibleFrame),
                        mode: .nativeFullScreen,
                        space: space
                    )
                }
                guard manual || old.displayID == reading.displayID
                        || movedWhileStable.contains(reading.window.sessionID) else {
                    return nil
                }
                let preservedNormalizedFrame = (old.displayID == reading.displayID)
                    ? old.normalizedFrame
                    : reading.visibleFrame.normalized(in: reading.visibleFrame)
                return Placement(
                    window: reading.window,
                    displayID: reading.displayID,
                    normalizedFrame: preservedNormalizedFrame,
                    mode: .nativeFullScreen,
                    space: space
                )
            case .none where old != nil:
                return nil
            case .none:
                return Placement(
                    window: reading.window,
                    displayID: reading.displayID,
                    normalizedFrame: reading.frame.normalized(in: reading.visibleFrame),
                    mode: .unknown,
                    space: space
                )
            case .some(false):
                let mode: WindowMode = reading.frame.approximatelyEquals(reading.visibleFrame) ? .maximized : .floating
                return Placement(
                    window: reading.window,
                    displayID: reading.displayID,
                    normalizedFrame: reading.frame.normalized(in: reading.visibleFrame),
                    mode: mode,
                    space: space
                )
            }
        }
    }
}

public struct WindowRebindCandidate: Equatable, Sendable {
    public var window: WindowIdentity
    public var axFullScreen: Bool?
    public var normalizedFrame: Frame?
    /// Owning process launch of the live element. Nil means unknown, which keeps
    /// the candidate withheld wherever a saved lifetime reference could still be its own.
    public var processLaunch: ProcessLaunch?
    /// System window numbers of the group this element belongs to when it shares its frame
    /// with other windows of the same process (`WindowLifetimeCorrelation.cohorts`). The
    /// group is exactly these windows; which member is which is unknown. Nil otherwise.
    public var systemWindowCohort: Set<UInt32>?

    public init(window: WindowIdentity, axFullScreen: Bool? = nil, normalizedFrame: Frame? = nil,
                processLaunch: ProcessLaunch? = nil, systemWindowCohort: Set<UInt32>? = nil) {
        self.window = window
        self.axFullScreen = axFullScreen
        self.normalizedFrame = normalizedFrame
        self.processLaunch = processLaunch
        self.systemWindowCohort = systemWindowCohort
    }
}

public struct PlacementPruneResult: Equatable, Sendable {
    public var placements: [Placement]
    public var removedSessionIDs: Set<UUID>

    public init(placements: [Placement], removedSessionIDs: Set<UUID> = []) {
        self.placements = placements
        self.removedSessionIDs = removedSessionIDs
    }
}

public struct WindowRebindResult: Equatable, Sendable {
    public var placements: [Placement]
    /// Maps old (dead) `sessionID` -> new (live) `sessionID`.
    public var reboundSessionIDs: [UUID: UUID]
    /// Live candidates withheld from automatic learning while saved windows remain unresolved.
    public var unresolvedCandidateIDs: Set<UUID>
    /// How many of the rebound entries were bound as members of an interchangeable group.
    public var interchangeableCount: Int

    public init(placements: [Placement], reboundSessionIDs: [UUID: UUID] = [:],
                unresolvedCandidateIDs: Set<UUID> = [], interchangeableCount: Int = 0) {
        self.placements = placements
        self.reboundSessionIDs = reboundSessionIDs
        self.unresolvedCandidateIDs = unresolvedCandidateIDs
        self.interchangeableCount = interchangeableCount
    }
}

public enum WindowMatcher {
    private static let genericAccessibilityIDs: Set<String> = [
        "nswindow", "mainwindow", "main-window", "window",
        "finderwindow", "xcode.workspacewindow", "main"
    ]

    /// Exact in-session element identity match.
    public static func match(_ saved: WindowIdentity, among live: [WindowIdentity]) -> WindowIdentity? {
        let candidates = live.filter { $0.bundleID == saved.bundleID && $0.sessionID == saved.sessionID }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Only repeated records for the same live-registry identity are duplicates.
    /// Geometry, display, mode and AXIdentifier never prove that two windows are the same.
    public static func deduplicatePlacements(_ placements: [Placement]) -> [Placement] {
        var result: [Placement] = []
        for placement in placements {
            if let index = result.firstIndex(where: {
                $0.window.sessionID == placement.window.sessionID &&
                $0.window.bundleID == placement.window.bundleID
            }) {
                if placement.updatedAt > result[index].updatedAt { result[index] = placement }
            } else {
                result.append(placement)
            }
        }
        return result
    }

    /// First recover a unique scoped system-window lifetime; geometry/mode changes do not erase it.
    /// Otherwise use the conservative AXIdentifier + compatible mode + 2% geometry heuristic.
    /// No geometry-only fallback, pruning, or guesses among duplicate references/identifiers.
    /// Unresolved saved entries remain intact. A live candidate is withheld from learning only
    /// while one of these two paths could still bind an unresolved saved entry to it; a saved
    /// entry that can never become this candidate does not block it (see `couldStillRebind`).
    /// `systemWindowIDs` is every system window number seen by the same observation, or nil
    /// when unknown; it only proves that a referenced window no longer exists.
    public static func rebindPlacements(
        _ placements: [Placement],
        to candidates: [WindowRebindCandidate],
        aliveSessionIDs: Set<UUID>,
        systemWindowIDs: Set<UInt32>? = nil
    ) -> WindowRebindResult {
        var working = deduplicatePlacements(placements)
        let effectiveAlive = aliveSessionIDs.union(candidates.map(\.window.sessionID))
        var claimed = Set(working.map(\.window.sessionID)).intersection(effectiveAlive)
        var rebound: [UUID: UUID] = [:]
        let candidatesBySession = Dictionary(grouping: candidates, by: { $0.window.sessionID })

        // A fresh one-to-one AX/CG correlation can recover the SAME still-running
        // system window after WindowHarbor restarts. Geometry/mode may have changed
        // precisely because a display disappeared; they are not the saved target's identity.
        for index in working.indices where !effectiveAlive.contains(working[index].window.sessionID) {
            let saved = working[index]
            guard let reference = saved.window.lifetime, reference.isValid,
                  working.filter({ $0.window.bundleID == saved.window.bundleID &&
                      $0.window.lifetime == reference }).count == 1 else { continue }
            let matches = candidates.filter {
                $0.window.bundleID == saved.window.bundleID && $0.window.lifetime == reference
            }
            guard matches.count == 1, let candidate = matches.first,
                  candidatesBySession[candidate.window.sessionID]?.count == 1,
                  !claimed.contains(candidate.window.sessionID) else { continue }
            working[index].window = candidate.window
            rebound[saved.window.sessionID] = candidate.window.sessionID
            claimed.insert(candidate.window.sessionID)
        }

        for index in working.indices where !effectiveAlive.contains(working[index].window.sessionID) {
            let saved = working[index]
            guard let identifier = meaningfulIdentifier(saved.window.accessibilityID),
                  working.filter({
                      $0.window.bundleID == saved.window.bundleID &&
                      meaningfulIdentifier($0.window.accessibilityID) == identifier
                  }).count == 1 else { continue }
            let matches = candidates.filter {
                $0.window.bundleID == saved.window.bundleID &&
                meaningfulIdentifier($0.window.accessibilityID) == identifier
            }
            guard matches.count == 1, let candidate = matches.first,
                  candidatesBySession[candidate.window.sessionID]?.count == 1,
                  !claimed.contains(candidate.window.sessionID),
                  modesCompatible(saved: saved.mode, liveFullscreen: candidate.axFullScreen),
                  saved.normalizedFrame.isValid,
                  let frame = candidate.normalizedFrame, frame.isValid,
                  saved.normalizedFrame.approximatelyEquals(frame, tolerance: 0.02) else { continue }
            working[index].window = candidate.window
            rebound[saved.window.sessionID] = candidate.window.sessionID
            claimed.insert(candidate.window.sessionID)
        }

        // Windows of one process launch that share a frame get no reference of their own, but
        // together they are a known set of system windows. When the unresolved saved entries
        // are exactly that set and all ask for the same placement, every pairing restores the
        // same layout, so binding them in a fixed order decides nothing that could be wrong.
        // Entries that differ, a partial set, or any doubt about the group leave it withheld.
        var interchangeable = 0
        var handledCohorts: [Set<UInt32>] = []
        for candidate in candidates {
            guard let cohort = candidate.systemWindowCohort, cohort.count >= 2,
                  !handledCohorts.contains(cohort), let launch = candidate.processLaunch else { continue }
            handledCohorts.append(cohort)
            let members = candidates.filter {
                $0.window.bundleID == candidate.window.bundleID && $0.systemWindowCohort == cohort
            }
            guard members.count == cohort.count,
                  candidates.filter({ $0.systemWindowCohort == cohort }).count == members.count,
                  members.allSatisfy({ member in
                      member.processLaunch == launch && member.window.lifetime?.isValid != true &&
                          !claimed.contains(member.window.sessionID) &&
                          candidatesBySession[member.window.sessionID]?.count == 1
                  }) else { continue }
            let rows = working.indices.filter { index in
                let saved = working[index]
                guard !effectiveAlive.contains(saved.window.sessionID), !claimed.contains(saved.window.sessionID),
                      saved.window.bundleID == candidate.window.bundleID,
                      let reference = saved.window.lifetime, reference.isValid,
                      launch.matches(reference) else { return false }
                return cohort.contains(reference.windowID)
            }.sorted { (working[$0].window.lifetime?.windowID ?? 0) < (working[$1].window.lifetime?.windowID ?? 0) }
            guard rows.count == cohort.count,
                  Set(rows.compactMap { working[$0].window.lifetime?.windowID }) == cohort,
                  // No other saved entry of this application may claim one of these windows.
                  working.filter({ row in
                      row.window.bundleID == candidate.window.bundleID &&
                          row.window.lifetime.map { launch.matches($0) && cohort.contains($0.windowID) } == true
                  }).count == rows.count,
                  let first = rows.first.map({ working[$0] }),
                  rows.allSatisfy({ samePlacement(working[$0], first) }) else { continue }
            for (index, member) in zip(rows, members) {
                rebound[working[index].window.sessionID] = member.window.sessionID
                working[index].window = member.window
                claimed.insert(member.window.sessionID)
                interchangeable += 1
            }
        }

        let unresolved = working.filter {
            !effectiveAlive.contains($0.window.sessionID) && !claimed.contains($0.window.sessionID)
        }
        let withheld = Set(candidates.filter { candidate in
            !claimed.contains(candidate.window.sessionID) && unresolved.contains {
                couldStillRebind($0, to: candidate, among: working, systemWindowIDs: systemWindowIDs)
            }
        }.map { $0.window.sessionID })
        return WindowRebindResult(placements: working, reboundSessionIDs: rebound,
                                  unresolvedCandidateIDs: withheld, interchangeableCount: interchangeable)
    }

    /// Two saved entries that restore identically: same display and restorable mode, and for
    /// windowed modes exactly the same normalized frame (no tolerance, so the relation is
    /// transitive across a group). Restore ignores the stored frame of a native fullscreen
    /// entry, so it is not compared there.
    private static func samePlacement(_ a: Placement, _ b: Placement) -> Bool {
        guard a.displayID == b.displayID, !a.displayID.isEmpty, a.mode == b.mode else { return false }
        switch a.mode {
        case .nativeFullScreen:
            return true
        case .floating, .maximized:
            return a.normalizedFrame.isValid && a.normalizedFrame == b.normalizedFrame
        default:
            return false
        }
    }

    /// True only while an implemented path could later bind this unresolved saved entry to
    /// this live candidate. Mirrors the two rebinding paths above and guesses nothing:
    /// - lifetime: equal references that were ambiguous now; or a candidate that has no
    ///   reference yet, belongs to the same process launch (or an unknown one), and whose
    ///   saved window number is not known to be gone from the system;
    /// - identifier: the same meaningful AXIdentifier, unique among this bundle's saved rows,
    ///   while the candidate's mode and frame do not already disagree with the saved entry.
    ///   That path binds only a compatible mode and a frame within 2%, so a candidate read
    ///   elsewhere cannot be bound now. Holding it left the window without a row, never
    ///   learned and never restored, for the thirty days the entry is kept. An unread
    ///   mode or frame may still agree, so only a known disagreement releases the candidate.
    /// Anything else (a closed window, an earlier launch of the application, a legacy row
    /// without reference or identifier) can never be this candidate and must not block it.
    private static func couldStillRebind(_ saved: Placement, to candidate: WindowRebindCandidate,
                                         among placements: [Placement],
                                         systemWindowIDs: Set<UInt32>?) -> Bool {
        guard saved.window.bundleID == candidate.window.bundleID else { return false }
        if let reference = saved.window.lifetime, reference.isValid {
            if let observed = candidate.window.lifetime, observed.isValid {
                if observed == reference { return true }
            } else {
                let sameLaunch = candidate.processLaunch.map { $0.matches(reference) } ?? true
                let known = systemWindowIDs.map { $0.contains(reference.windowID) } ?? true
                if sameLaunch && known { return true }
            }
        }
        if let identifier = meaningfulIdentifier(saved.window.accessibilityID),
           meaningfulIdentifier(candidate.window.accessibilityID) == identifier,
           placements.filter({
               $0.window.bundleID == saved.window.bundleID &&
               meaningfulIdentifier($0.window.accessibilityID) == identifier
           }).count == 1,
           identifierPathStillOpen(saved, candidate) {
            return true
        }
        return false
    }

    /// False once a reading shows that the identifier path cannot bind this candidate.
    private static func identifierPathStillOpen(_ saved: Placement, _ candidate: WindowRebindCandidate) -> Bool {
        guard saved.normalizedFrame.isValid else { return false }
        if let fullscreen = candidate.axFullScreen,
           !modesCompatible(saved: saved.mode, liveFullscreen: fullscreen) {
            return false
        }
        guard let frame = candidate.normalizedFrame, frame.isValid else { return true }
        return saved.normalizedFrame.approximatelyEquals(frame, tolerance: 0.02)
    }

    /// Thirty days for rows that only the AXIdentifier path could still recognise.
    public static let identifierRetention: TimeInterval = 30 * 24 * 60 * 60

    /// Removes saved rows that no implemented path can bind to a window again.
    /// A row is kept while its registry identity is alive, while the process launch named by
    /// its lifetime reference is still running (the window may be on an unvisited Space or
    /// behind a hung application), or, with a meaningful AXIdentifier, for `identifierRetention`
    /// after its last change. Everything else names a window of an ended launch, an earlier
    /// boot, or a legacy row that nothing can match. A row kept only for its AXIdentifier is
    /// also removed once a live window of the same application has a row with that identifier:
    /// the identifier path needs the identifier to be unique among saved rows, so the old row
    /// can no longer be bound. This never inspects geometry and never
    /// decides that two windows are the same; callers apply it only to an admitted save.
    public static func pruneUnrecoverablePlacements(
        _ placements: [Placement],
        aliveSessionIDs: Set<UUID>,
        runningLaunches: [ProcessLaunch],
        now: Date,
        identifierRetention: TimeInterval = WindowMatcher.identifierRetention
    ) -> PlacementPruneResult {
        var kept: [Placement] = []
        var removed: Set<UUID> = []
        // Identifiers that a live window's own row already carries, per application.
        var liveIdentifiers: Set<String> = []
        for placement in placements where aliveSessionIDs.contains(placement.window.sessionID) {
            if let identifier = meaningfulIdentifier(placement.window.accessibilityID) {
                liveIdentifiers.insert(placement.window.bundleID + "\u{0}" + identifier)
            }
        }
        for placement in placements {
            let window = placement.window
            let launchStillRuns = window.lifetime.map { reference in
                reference.isValid && runningLaunches.contains { $0.matches(reference) }
            } ?? false
            let supersededByLiveRow = meaningfulIdentifier(window.accessibilityID).map {
                liveIdentifiers.contains(window.bundleID + "\u{0}" + $0)
            } ?? false
            let identifierStillUseful = hasMeaningfulIdentifier(window) && !supersededByLiveRow &&
                now.timeIntervalSince(placement.updatedAt) <= identifierRetention
            if aliveSessionIDs.contains(window.sessionID) || launchStillRuns || identifierStillUseful {
                kept.append(placement)
            } else {
                removed.insert(window.sessionID)
            }
        }
        // The same identity can appear once more as a kept row only through a malformed file.
        removed.subtract(kept.map(\.window.sessionID))
        return PlacementPruneResult(placements: kept, removedSessionIDs: removed)
    }

    private static func meaningfulIdentifier(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !genericAccessibilityIDs.contains(value.lowercased()) else { return nil }
        return value
    }

    public static func hasMeaningfulIdentifier(_ identity: WindowIdentity) -> Bool {
        meaningfulIdentifier(identity.accessibilityID) != nil
    }

    private static func modesCompatible(saved: WindowMode, liveFullscreen: Bool?) -> Bool {
        switch (saved, liveFullscreen) {
        case (.nativeFullScreen, .some(true)), (.floating, .some(false)), (.maximized, .some(false)):
            return true
        default:
            return false
        }
    }
}

public enum CapturePermission: Equatable, Sendable {
    case blocked, restorePending, learn
}

/// Deterministic transition gate. All dates are supplied by the caller for testability.
public struct LearningGate: Sendable {
    public private(set) var generation = 0
    public private(set) var isTransitioning = false
    public private(set) var learnAfter = Date.distantPast
    public init() {}
    @discardableResult public mutating func begin() -> Int {
        generation += 1; isTransitioning = true; return generation
    }
    @discardableResult public mutating func finish(generation expected: Int, now: Date,
                                                  cooldown: TimeInterval = 5) -> Bool {
        guard expected == generation else { return false }
        isTransitioning = false; learnAfter = now.addingTimeInterval(cooldown); return true
    }
    public func canLearn(at now: Date) -> Bool { !isTransitioning && now >= learnAfter }

    /// Manual confirmation never bypasses a transition, cooldown or an active self-generated move.
    /// Automatic pending restore may observe in cooldown, without admitting a profile write.
    public func capturePermission(at now: Date, manual: Bool, hasPendingRestore: Bool,
                                  isRelocating: Bool) -> CapturePermission {
        guard !isRelocating, !isTransitioning else { return .blocked }
        if canLearn(at: now) { return .learn }
        return !manual && hasPendingRestore ? .restorePending : .blocked
    }

}

/// Tracks per-window automatic restore progress for the currently active environment key.
/// Windows that are not yet visible in the live AX scan on the first settle (for example on other Spaces
/// or still surfacing after cable replug) stay in `pendingSessionIDs` so follow-up settles on the same
/// key can restore them without re-restoring windows already in `restoredSessionIDs`.
public struct OncePerKeyRestore: Sendable {
    public private(set) var activeKey: String?
    public private(set) var restoredSessionIDs: Set<UUID> = []
    public private(set) var pendingSessionIDs: Set<UUID> = []
    /// When the current settle pass began, if the caller gave a time. See `rebindSessionIDs`.
    public private(set) var settledAt: Date?
    private var settledCurrentKey = false

    /// A saved entry bound to its live window later than this after the settle began is no
    /// longer restored: the window has stood where it is while the user worked.
    public static let lateBindLimit: TimeInterval = 30

    public var key: String? { activeKey }

    public init() {}

    /// Clears the active environment key and per-window tracking when display topology changes.
    public mutating func noteTopologyBreak() {
        activeKey = nil
        restoredSessionIDs.removeAll()
        pendingSessionIDs.removeAll()
        settledAt = nil
        settledCurrentKey = false
    }

    /// Begins or continues a settle pass for `key` with the profile's saved window session IDs.
    /// Returns the subset of saved session IDs that still need restoration in this active key session.
    @discardableResult
    public mutating func beginSettle(for key: String, savedSessionIDs: Set<UUID>, at now: Date? = nil) -> Set<UUID> {
        if activeKey != key {
            activeKey = key
            restoredSessionIDs.removeAll()
            pendingSessionIDs = savedSessionIDs
            settledAt = now
            settledCurrentKey = true
        } else {
            pendingSessionIDs.formIntersection(savedSessionIDs)
            pendingSessionIDs.subtract(restoredSessionIDs)
            if let now { settledAt = now }
            settledCurrentKey = true
        }
        return pendingSessionIDs
    }

    /// Marks one window session ID as handled (restored, already at target, or quarantined) for `key`.
    public mutating func markHandled(_ sessionID: UUID, for key: String) {
        guard activeKey == key else { return }
        pendingSessionIDs.remove(sessionID)
        restoredSessionIDs.insert(sessionID)
    }

    /// Updates pending and restored tracking when saved placements from a previous session are rebound
    /// to live window session IDs or duplicate dead placements are pruned.
    ///
    /// With `now`, a pending entry bound more than `lateBindLimit` after the settle began is not
    /// kept pending: it is marked handled and its new live ID is returned, so that the caller
    /// learns where the window stands instead of moving it there from the saved entry.
    @discardableResult
    public mutating func rebindSessionIDs(
        _ mapping: [UUID: UUID],
        validSavedSessionIDs: Set<UUID>? = nil,
        for key: String,
        at now: Date? = nil
    ) -> Set<UUID> {
        guard activeKey == key else { return [] }
        var late: Set<UUID> = []
        let isLate = now.flatMap { now in settledAt.map { now.timeIntervalSince($0) > Self.lateBindLimit } } ?? false
        for (oldID, newID) in mapping {
            if pendingSessionIDs.remove(oldID) != nil {
                if isLate {
                    restoredSessionIDs.insert(newID)
                    late.insert(newID)
                } else if !restoredSessionIDs.contains(newID) {
                    pendingSessionIDs.insert(newID)
                }
            }
            if restoredSessionIDs.remove(oldID) != nil {
                restoredSessionIDs.insert(newID)
            }
        }
        if let validSavedSessionIDs {
            pendingSessionIDs.formIntersection(validSavedSessionIDs)
            late.formIntersection(validSavedSessionIDs)
        }
        return late
    }

    /// Marks all saved session IDs as restored for `key` and clears any pending session IDs.
    public mutating func markAllRestored(for key: String, savedSessionIDs: Set<UUID> = []) {
        if activeKey != key {
            activeKey = key
            restoredSessionIDs = savedSessionIDs
        } else {
            restoredSessionIDs.formUnion(savedSessionIDs)
        }
        pendingSessionIDs.removeAll()
        settledCurrentKey = true
    }

    /// True if `sessionID` is still awaiting automatic restoration in the active environment `key`.
    public func isPending(_ sessionID: UUID, for key: String) -> Bool {
        activeKey == key && pendingSessionIDs.contains(sessionID)
    }

    /// Returns the pending session IDs when `key` is the active environment key, or empty otherwise.
    public func pending(for key: String) -> Set<UUID> {
        activeKey == key ? pendingSessionIDs : []
    }

    /// True the first time `key` is accepted, or while pending windows remain for `key`.
    @discardableResult
    public mutating func shouldRestore(_ key: String) -> Bool {
        if activeKey != key {
            activeKey = key
            restoredSessionIDs.removeAll()
            pendingSessionIDs.removeAll()
            settledCurrentKey = true
            return true
        }
        guard !settledCurrentKey || !pendingSessionIDs.isEmpty else { return false }
        settledCurrentKey = true
        return true
    }

    /// Records that `key` was restored, including a manual restore.
    public mutating func markRestored(_ key: String) {
        markAllRestored(for: key)
    }
}
