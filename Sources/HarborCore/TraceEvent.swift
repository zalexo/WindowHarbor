import Foundation

/// Displays already known for one summary line, plus the session-local space counter.
/// `spaceId` in the formatted line is `unavailable` unless a Space read has data. With data it
/// lists the current Space of each display (`37D8832A:1,5B66E96E:3419`), cut to prefixes of ids
/// the system returned, and `spaceState` says how the read ended. Space ids are session counters:
/// they appear in trace lines only and are never written into the profile.
public struct TraceObservation: Equatable, Sendable {
    public var displayUUIDs: [String]
    public var placementDisplayIDs: [String]
    public var spaceEpoch: Int
    public var spaces: SpaceTraceSummary?

    public init(displayUUIDs: [String], placementDisplayIDs: [String] = [], spaceEpoch: Int,
                spaces: SpaceTraceSummary? = nil) {
        self.displayUUIDs = displayUUIDs
        self.placementDisplayIDs = placementDisplayIDs
        self.spaceEpoch = spaceEpoch
        self.spaces = spaces
    }

    public static let unavailableSpaceID = "unavailable"
}

/// Operational lines for local unified logging.
/// Public factories accept phases, counts, booleans, error codes, display UUIDs, and a session space epoch.
/// They do not accept titles, document URLs, frames or profile JSON. Space ids appear only as
/// numbers from a typed map, with UUID prefixes cleaned to hex digits.
public struct TraceEvent: Equatable, Sendable {
    public let category: String
    public let message: String

    init(category: String, message: String) {
        self.category = category
        self.message = message
    }

    public static func launch(trusted: Bool) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "start")
        fields.add("trusted", trusted)
        return fields.event("launch")
    }

    /// Launch state of the Space source. `missing` holds symbol names only.
    public static func spaceSource(state: SpaceSourceState, missing: [String] = []) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "spaceSource")
        fields.add("state", state.rawValue)
        let names = missing.map(sanitizeToken).filter { !$0.isEmpty }
        if state == .missingSymbols, !names.isEmpty { fields.add("missing", names.joined(separator: ",")) }
        return fields.event("launch")
    }

    /// Launch state of the direct window-number call. Fixed words only.
    public static func windowNumberSource(ready: Bool) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "windowNumber")
        fields.add("state", ready ? "ready" : "missingSymbol")
        return fields.event("launch")
    }

    /// Launch state of the discovery of windows on desktops never shown. Fixed words only.
    public static func hiddenDiscoverySource(ready: Bool) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "windowDiscovery")
        fields.add("state", ready ? "ready" : "missingSymbol")
        return fields.event("launch")
    }

    public static func accessibilityTrustStatus(trusted: Bool) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "accessibilityTrust")
        fields.add("trusted", trusted)
        return fields.event("launch")
    }

    /// App-side freeze. Engine epoch and gate generation are not available at this call.
    public static func freeze() -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "freeze")
        return fields.event("launch")
    }

    public static func samplingScheduled(generation: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "scheduled")
        fields.add("generation", generation)
        return fields.event("launch")
    }

    public static func samplingStable(generation: Int, displays: Int, usable: Bool,
                                      observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "settle")
        fields.add("generation", generation)
        fields.add("displays", displays)
        fields.add("usable", usable)
        fields.addObservation(observation)
        return fields.event("launch")
    }

    public static func samplingAbandoned(generation: Int, attempts: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "abandoned")
        fields.add("generation", generation)
        fields.add("attempts", attempts)
        return fields.event("launch")
    }

    public static func settleStart(epoch: Int, generation: Int, displays: Int, profileHit: Bool,
                                    paused: Bool, loadFailed: Bool, trusted: Bool,
                                    observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "start")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("displays", displays)
        fields.add("profileHit", profileHit)
        fields.add("paused", paused)
        fields.add("loadFailed", loadFailed)
        fields.add("trusted", trusted)
        fields.addObservation(observation)
        return fields.event("engine")
    }

    public static func settleResult(epoch: Int, generation: Int, displays: Int,
                                     outcome: TraceSettleOutcome, profileHit: Bool,
                                     observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "result")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("displays", displays)
        fields.add("outcome", outcome.rawValue)
        fields.add("profileHit", profileHit)
        fields.addObservation(observation)
        return fields.event("engine")
    }

    public static func loadFailed(errorCode: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "failed")
        fields.add("errorCode", errorCode)
        return fields.event("profile")
    }

    public static func loadSucceeded(profileCount: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "ok")
        fields.add("profiles", profileCount)
        return fields.event("profile")
    }

    public static func windowMatching(candidates: Int, lifetimeReferences: Int, rebound: Int,
                                      interchangeable: Int = 0, grouped: Int = 0,
                                      unresolved: Int, unresolvedWithoutReference: Int,
                                      unresolvedWithoutIdentifier: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "windowMatching")
        fields.add("candidates", candidates)
        fields.add("lifetimeReferences", lifetimeReferences)
        fields.add("rebound", rebound)
        // Counts only: rebound as members of an interchangeable group, and candidates that
        // currently belong to any same-frame group.
        fields.add("interchangeable", interchangeable)
        fields.add("grouped", grouped)
        fields.add("unresolved", unresolved)
        fields.add("unresolvedWithoutReference", unresolvedWithoutReference)
        fields.add("unresolvedWithoutIdentifier", unresolvedWithoutIdentifier)
        return fields.event("engine")
    }

    /// Counts only. Removed rows named windows of an ended process launch or rows nothing can match.
    public static func placementsPruned(removed: Int, remaining: Int, epoch: Int, generation: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "placementsPruned")
        fields.add("removed", removed)
        fields.add("remaining", remaining)
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        return fields.event("engine")
    }

    public static func capture(outcome: TraceCaptureOutcome, reason: TraceCaptureReason? = nil,
                                manual: Bool, epoch: Int, generation: Int, displays: Int, updates: Int,
                                quarantined: Int, profileHit: Bool, errorCode: Int? = nil,
                                observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("outcome", outcome.rawValue)
        if let reason { fields.add("reason", reason.rawValue) }
        fields.add("manual", manual)
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("displays", displays)
        fields.add("updates", updates)
        fields.add("quarantined", quarantined)
        fields.add("profileHit", profileHit)
        if let errorCode { fields.add("errorCode", errorCode) }
        fields.addObservation(observation)
        return fields.event("engine")
    }

    public static func restoreAttempted(epoch: Int, generation: Int, placements: Int, profileHit: Bool,
                                         quarantined: Int? = nil, observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "attempted")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("placements", placements)
        fields.add("profileHit", profileHit)
        if let quarantined { fields.add("quarantined", quarantined) }
        fields.addObservation(observation)
        return fields.event("engine")
    }

    public static func restoreSkipped(epoch: Int, generation: Int, reason: TraceRestoreReason,
                                       profileHit: Bool? = nil, quarantined: Int? = nil,
                                       observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "skipped")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("reason", reason.rawValue)
        if let profileHit { fields.add("profileHit", profileHit) }
        if let quarantined { fields.add("quarantined", quarantined) }
        fields.addObservation(observation)
        return fields.event("engine")
    }

    public static func restoreResult(epoch: Int, generation: Int, attempted: Int, applied: Int,
                                      skipped: Int, quarantined: Int, pending: Int? = nil,
                                      verified: Int? = nil, failed: Int? = nil,
                                      deferred: Int? = nil,
                                      observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "result")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("attempted", attempted)
        fields.add("applied", applied)
        fields.add("skipped", skipped)
        fields.add("quarantined", quarantined)
        if let pending { fields.add("pending", pending) }
        if let verified { fields.add("verified", verified) }
        if let failed { fields.add("failed", failed) }
        if let deferred, deferred > 0 { fields.add("deferred", deferred) }
        fields.addObservation(observation)
        return fields.event("engine")
    }

    /// A window left alone because its desktop is not shown and belongs to another display than
    /// the one saved for it. It stays pending. Display ids only; no title.
    public static func restoreDeferred(bundleID: String, sessionID: UUID, savedDisplayID: String,
                                       spaceDisplayID: String, epoch: Int, generation: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "deferred")
        fields.add("bundleID", sanitizeToken(bundleID))
        fields.add("session", shortSession(sessionID))
        fields.add("savedDisplay", SpaceMap.prefix(savedDisplayID))
        fields.add("spaceDisplay", SpaceMap.prefix(spaceDisplayID))
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        return fields.event("engine")
    }

    /// One window named by a restore rule: `keptAfterLateMatch` for a saved entry bound to its
    /// window too late to restore, `releasedAfterUserChange` for a failed window the user changed
    /// afterwards, `failedGeometry` for a window whose frame could not be set and
    /// `driftedAfterRestore` for one found elsewhere by the delayed check. No frame or title.
    public static func windowKept(phase: String, bundleID: String, sessionID: UUID,
                                  epoch: Int, generation: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", sanitizeToken(phase))
        fields.add("bundleID", sanitizeToken(bundleID))
        fields.add("session", shortSession(sessionID))
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        return fields.event("engine")
    }

    /// An application's only window was replaced by a new one: its saved rows now name the
    /// new window. `rows` counts them across all display setups. No frame or title.
    public static func windowReplaced(bundleID: String, oldSessionID: UUID, newSessionID: UUID,
                                      rows: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "windowReplaced")
        fields.add("bundleID", sanitizeToken(bundleID))
        fields.add("from", shortSession(oldSessionID))
        fields.add("to", shortSession(newSessionID))
        fields.add("rows", rows)
        return fields.event("engine")
    }

    /// Restore This Setup Now: `requested` when the command reaches the Engine, `refused` with the
    /// reason when it cannot run. A run that starts writes the usual restore lines.
    public static func manualRestore(outcome: String, reason: String? = nil) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "manualRestore")
        fields.add("outcome", sanitizeToken(outcome))
        if let reason { fields.add("reason", sanitizeToken(reason)) }
        return fields.event("engine")
    }

    /// The Mac restarted since the stored desktops were read. Counts only.
    public static func spaceEvidenceHistory(storedUUIDs: Int, stillPresent: Int) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "bootChanged")
        fields.add("storedUUIDs", storedUUIDs)
        fields.add("stillPresent", stillPresent)
        return fields.event("space")
    }

    public static func restoreVerified(epoch: Int, generation: Int, checked: Int,
                                        drifted: Int, quarantined: Int,
                                        observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "verified")
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        fields.add("checked", checked)
        fields.add("drifted", drifted)
        fields.add("quarantined", quarantined)
        fields.addObservation(observation)
        return fields.event("engine")
    }

    /// One display summary. Non-UUID ids are dropped so a title cannot ride along in this field.
    public static func displaySnapshot(count: Int, usable: Bool, ids: [String]) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "snapshot")
        fields.add("count", count)
        fields.add("usable", usable)
        fields.add("ids", publicDisplayIDs(ids))
        return fields.event("displays")
    }

    public static func accessibilityScan(apps: Int, windows: Int, attributeErrors: Int, errorCode: Int?,
                                          observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "scan")
        fields.add("apps", apps)
        fields.add("windows", windows)
        fields.add("attributeErrors", attributeErrors)
        if let errorCode { fields.add("errorCode", errorCode) }
        fields.addObservation(observation)
        return fields.event("accessibility")
    }

    /// One line for an active-space notification. `activeSpaceDidChangeNotification` has no Space id.
    /// `scanningWindows` is set only when an accessibility scan is already in progress.
    public static func activeSpaceChanged(displays: Int, scanningWindows: Int?,
                                          observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "changed")
        fields.add("displays", displays)
        if let scanningWindows { fields.add("windows", scanningWindows) }
        fields.addObservation(observation)
        return fields.event("space")
    }

    /// One line per Space read that included windows. Counts and a duration only.
    public static func spaceRead(_ counts: SpaceScanCounts, observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "read")
        fields.add("state", counts.state.rawValue)
        fields.add("linked", counts.linked)
        fields.add("unlinked", counts.unlinked)
        fields.add("mismatched", counts.mismatched)
        fields.add("shown", counts.shown)
        fields.add("hidden", counts.hidden)
        fields.add("unknown", counts.unknown)
        fields.add("unregisteredHidden", counts.unregisteredHidden)
        // Only when discovery gave windows, so that the line stays as it was with the feature off.
        if counts.discovered > 0 { fields.add("discovered", counts.discovered) }
        fields.add("spaceReadMs", counts.readMs)
        fields.addObservation(observation)
        return fields.event("space")
    }

    /// One line per scan that searched: counts and a duration. `pids` is the processes searched in this slice,
    /// `wanted` every number wanted in any process, `unfinished` the processes that still have ids left to try.
    /// No window, title or element is named.
    public static func hiddenDiscovery(_ summary: HiddenDiscoverySummary, observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "discover")
        fields.add("pids", summary.processes)
        fields.add("wanted", summary.wanted)
        fields.add("found", summary.found)
        fields.add("scannedIDs", summary.scannedIDs)
        fields.add("ms", summary.milliseconds)
        fields.add("budgetHit", summary.budgetHit)
        fields.add("unfinished", summary.unfinished)
        fields.addObservation(observation)
        return fields.event("space")
    }

    /// A read that returned only the display map (at settle), or whose window calls all failed.
    public static func spaceMapRead(readMs: Int, observation: TraceObservation) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "mapRead")
        fields.add("spaceReadMs", readMs)
        fields.addObservation(observation)
        return fields.event("space")
    }

    /// One display whose line in the map changed since the last read.
    public static func spaceMap(_ display: DisplaySpaces, in map: SpaceMap) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "map")
        fields.addRaw(map.summaryLine(of: display))
        return fields.event("space")
    }

    /// A Space that now belongs to another display. `steady` is true when the displays stayed as
    /// they were between the two reads, so the move was not made by a display change.
    public static func spaceMoved(_ entry: SpaceEntry, from: String?, to: String?, steady: Bool? = nil) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", "spaceMoved")
        fields.add("space", SpaceMap.token(entry))
        fields.add("fromDisplay", from == nil ? "main" : SpaceMap.prefix(from))
        fields.add("toDisplay", to == nil ? "main" : SpaceMap.prefix(to))
        if let steady { fields.add("steady", steady) }
        return fields.event("space")
    }

    public static func windowTransition(_ transition: WindowSpaceTransition) -> TraceEvent {
        var fields = Fields()
        switch transition {
        case let .appeared(bundleID, sessionID, displayID, isFullscreen, spaceEpoch):
            fields.add("transition", "appeared")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("display", sanitizeToken(displayID))
            fields.add("fullscreen", isFullscreen)
            fields.add("spaceEpoch", spaceEpoch)
        case let .enteredFullscreen(bundleID, sessionID, fromDisplayID, toDisplayID, spaceEpoch):
            fields.add("transition", "enteredFullscreen")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            if let fromDisplayID, !fromDisplayID.isEmpty {
                fields.add("fromDisplay", sanitizeToken(fromDisplayID))
            }
            fields.add("toDisplay", sanitizeToken(toDisplayID))
            fields.add("fullscreen", true)
            fields.add("spaceEpoch", spaceEpoch)
        case let .exitedFullscreen(bundleID, sessionID, fromDisplayID, toDisplayID, spaceEpoch):
            fields.add("transition", "exitedFullscreen")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            if let fromDisplayID, !fromDisplayID.isEmpty {
                fields.add("fromDisplay", sanitizeToken(fromDisplayID))
            }
            fields.add("toDisplay", sanitizeToken(toDisplayID))
            fields.add("fullscreen", false)
            fields.add("spaceEpoch", spaceEpoch)
        case let .movedDisplay(bundleID, sessionID, fromDisplayID, toDisplayID, isFullscreen, spaceEpoch):
            fields.add("transition", "movedDisplay")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("fromDisplay", sanitizeToken(fromDisplayID))
            fields.add("toDisplay", sanitizeToken(toDisplayID))
            fields.add("fullscreen", isFullscreen)
            fields.add("spaceEpoch", spaceEpoch)
        case let .leftActiveSpace(bundleID, sessionID, lastDisplayID, wasFullscreen, spaceEpoch):
            fields.add("transition", "leftActiveSpace")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("display", sanitizeToken(lastDisplayID))
            fields.add("fullscreen", wasFullscreen)
            fields.add("spaceEpoch", spaceEpoch)
        case let .returnedToActiveSpace(bundleID, sessionID, displayID, isFullscreen, spaceEpoch):
            fields.add("transition", "returnedToActiveSpace")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("display", sanitizeToken(displayID))
            fields.add("fullscreen", isFullscreen)
            fields.add("spaceEpoch", spaceEpoch)
        case let .movedSpace(bundleID, sessionID, fromSpace, toSpace, spaceShown, spaceEpoch):
            fields.add("transition", "movedSpace")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("fromSpace", sanitizeToken(fromSpace))
            fields.add("toSpace", sanitizeToken(toSpace))
            fields.add("spaceShown", spaceShown)
            fields.add("spaceEpoch", spaceEpoch)
        case let .closed(bundleID, sessionID, lastDisplayID, spaceEpoch):
            fields.add("transition", "closed")
            fields.add("bundleID", sanitizeToken(bundleID))
            fields.add("session", shortSession(sessionID))
            fields.add("display", sanitizeToken(lastDisplayID))
            fields.add("spaceEpoch", spaceEpoch)
        }
        return fields.event("window")
    }

    public static func fullscreenRelocation(
        phase: String,
        bundleID: String,
        sessionID: UUID,
        fromDisplayID: String? = nil,
        toDisplayID: String,
        epoch: Int,
        generation: Int
    ) -> TraceEvent {
        var fields = Fields()
        fields.add("phase", sanitizeToken(phase))
        fields.add("bundleID", sanitizeToken(bundleID))
        fields.add("session", shortSession(sessionID))
        if let fromDisplayID, !fromDisplayID.isEmpty {
            fields.add("fromDisplay", sanitizeToken(fromDisplayID))
        }
        fields.add("toDisplay", sanitizeToken(toDisplayID))
        fields.add("epoch", epoch)
        fields.add("generation", generation)
        return fields.event("window")
    }

    static func shortSession(_ sessionID: UUID) -> String {
        String(sessionID.uuidString.prefix(8))
    }

    private static func sanitizeToken(_ raw: String) -> String {
        String(raw.filter { !$0.isWhitespace && $0 != "{" && $0 != "}" })
    }

    /// CGDirectDisplay UUID strings are 36 hex-and-hyphen characters. Repeated ids collapse to one.
    static func publicDisplayIDs(_ ids: [String]) -> String {
        var unique: Set<String> = []
        for id in ids where id.count == 36 && id.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            unique.insert(id)
        }
        return unique.sorted().joined(separator: ",")
    }

    private struct Fields {
        private var parts: [String] = []

        mutating func add(_ name: String, _ value: String) { parts.append("\(name)=\(value)") }
        mutating func add(_ name: String, _ value: Int) { parts.append("\(name)=\(value)") }
        mutating func add(_ name: String, _ value: Bool) { parts.append("\(name)=\(value ? "true" : "false")") }
        /// For text built inside HarborCore from typed values only.
        mutating func addRaw(_ text: String) { parts.append(text) }

        mutating func addObservation(_ observation: TraceObservation) {
            add("displayUUIDs", TraceEvent.publicDisplayIDs(observation.displayUUIDs))
            let stored = TraceEvent.publicDisplayIDs(observation.placementDisplayIDs)
            if !stored.isEmpty { add("placementDisplayIDs", stored) }
            if let spaces = observation.spaces {
                add("spaceId", spaces.currentSpaces)
                add("spaceState", spaces.state.rawValue)
            } else {
                add("spaceId", TraceObservation.unavailableSpaceID)
            }
            add("spaceEpoch", observation.spaceEpoch)
        }

        func event(_ category: String) -> TraceEvent {
            TraceEvent(category: category, message: parts.joined(separator: " "))
        }
    }
}

public enum TraceSettleOutcome: String, Equatable, Sendable {
    case restored
    case learningNew
    case skippedSameKey
    case skippedUnusable
    case skippedStaleEpoch
    case skippedPaused
    case skippedLoadFailed
    case skippedUntrusted
}

public enum TraceCaptureOutcome: String, Equatable, Sendable {
    case queued
    case skipped
    case saved
    case unchanged
    case saveFailed
}

public enum TraceCaptureReason: String, Equatable, Sendable {
    case staleConfirmation
    case loadFailed
    case paused
    case untrusted
    case staleEpoch
    case gateClosed
    case noEnvironment
    case unusable
    case unchanged
    case saveFailed
}

public enum TraceRestoreReason: String, Equatable, Sendable {
    case loadFailed
    case untrusted
    case noProfile
    case staleEpoch
    /// This environment key was already restored, and it has not changed since.
    case sameKey
}
