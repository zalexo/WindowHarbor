import Foundation

/// Corroborating identity for an existing system window across AX replacement/observer restarts.
/// Never reuse across boot/process launches, or infer a document/window from PID or geometry alone.
public struct WindowLifetimeReference: Codable, Equatable, Hashable, Sendable {
    public var bootSessionID: UUID
    public var processID: Int32
    public var processLaunchDate: Date
    public var windowID: UInt32

    public init(bootSessionID: UUID, processID: Int32, processLaunchDate: Date, windowID: UInt32) {
        self.bootSessionID = bootSessionID
        self.processID = processID
        self.processLaunchDate = processLaunchDate
        self.windowID = windowID
    }
    public var isValid: Bool {
        processID > 0 && windowID > 0 && processLaunchDate.timeIntervalSince1970.isFinite &&
            processLaunchDate.timeIntervalSince1970 > 0
    }

    /// A reference from a window number read directly from the element (`_AXUIElementGetWindow`
    /// or the number a discovered element was found for), when frame correlation gave none.
    /// Nil without a boot session or a launch date, or when the result is not valid.
    public static func direct(bootSessionID: UUID?, processID: Int32, processLaunchDate: Date?,
                              windowID: UInt32) -> WindowLifetimeReference? {
        guard let bootSessionID, let processLaunchDate else { return nil }
        let reference = WindowLifetimeReference(bootSessionID: bootSessionID, processID: processID,
                                                processLaunchDate: processLaunchDate, windowID: windowID)
        return reference.isValid ? reference : nil
    }
}

/// One launch of an application process. A PID alone is reused; the launch date scopes it.
public struct ProcessLaunch: Equatable, Hashable, Sendable {
    public var processID: Int32
    public var launchDate: Date

    public init(processID: Int32, launchDate: Date) {
        self.processID = processID; self.launchDate = launchDate
    }

    /// The date is compared within one second: a saved reference went through JSON, and a
    /// false "ended" would be worse than a false "still running" for a decision to remove a row.
    public func matches(_ reference: WindowLifetimeReference) -> Bool {
        processID == reference.processID &&
            abs(launchDate.timeIntervalSince(reference.processLaunchDate)) <= 1
    }
}

/// Numeric public CoreGraphics metadata only; no titles, owners' names or contents.
public struct SystemWindowRecord: Equatable, Sendable {
    public var processID: Int32
    public var windowID: UInt32
    public var frame: Frame
    public init(processID: Int32, windowID: UInt32, frame: Frame) {
        self.processID = processID; self.windowID = windowID; self.frame = frame
    }

    /// True when `windowID` is listed alone: no other window of the same process has the same
    /// frame. Twins (an application may keep two system windows at one fullscreen frame) can
    /// show either number to Accessibility from one launch to the next, so a number of a twin
    /// is no lifetime reference. False when the number is not listed at all.
    public static func isSingle(_ windowID: UInt32, in records: [SystemWindowRecord]) -> Bool {
        guard let record = records.first(where: { $0.windowID == windowID }) else { return false }
        return !records.contains {
            $0.windowID != windowID && $0.processID == record.processID && $0.frame == record.frame
        }
    }
}

public struct WindowElementSample: Sendable {
    public var sessionID: UUID
    public var processID: Int32
    public var processLaunchDate: Date?
    public var frame: Frame?
    public init(sessionID: UUID, processID: Int32, processLaunchDate: Date?, frame: Frame?) {
        self.sessionID = sessionID; self.processID = processID
        self.processLaunchDate = processLaunchDate; self.frame = frame
    }
}

public enum WindowLifetimeCorrelation {
    /// Recover a registry UUID after an AX element is replaced, using numeric evidence
    /// freshly correlated for the replacement. Never steal a UUID still being observed.
    public static func recoveredSessionIDs(previous: [WindowIdentity], observed: [WindowIdentity]) -> [UUID: UUID] {
        let alive = Set(observed.map(\.sessionID))
        var result: [UUID: UUID] = [:]
        for window in observed {
            guard let reference = window.lifetime, reference.isValid,
                  observed.filter({ $0.bundleID == window.bundleID && $0.lifetime == reference }).count == 1 else { continue }
            let matches = previous.filter { $0.bundleID == window.bundleID && $0.lifetime == reference }
            guard matches.count == 1, let old = matches.first, !alive.contains(old.sessionID),
                  previous.filter({ $0.sessionID == old.sessionID }).count == 1 else { continue }
            result[window.sessionID] = old.sessionID
        }
        return result
    }

    private static func stableRecords(before: [SystemWindowRecord],
                                      after: [SystemWindowRecord]) -> [SystemWindowRecord] {
        after.filter { record in
            record.processID > 0 && record.windowID > 0 && record.frame.isValid &&
                after.filter { $0.windowID == record.windowID }.count == 1 &&
                before.filter { $0.windowID == record.windowID }.count == 1 &&
                before.contains(record)
        }
    }

    private static func matches(_ sample: WindowElementSample, _ record: SystemWindowRecord) -> Bool {
        sample.processID == record.processID && sample.frame?.isValid == true &&
            sample.frame?.approximatelyEquals(record.frame, tolerance: 1) == true
    }

    /// Windows of one process that share a frame cannot be told apart one by one, but as a
    /// group they can still be exactly a known set of system windows: N live elements whose
    /// frame matches the same N stable records in both snapshots, and no other element or
    /// record matches any of them. Returns that set of window numbers for every member.
    /// It says which windows the group is, never which member is which. Anything looser
    /// (a count mismatch, motion between the snapshots, an unknown process launch, a
    /// duplicated element) yields no group.
    public static func cohorts(samples: [WindowElementSample], before: [SystemWindowRecord],
                               after: [SystemWindowRecord]) -> [UUID: Set<UInt32>] {
        let stable = stableRecords(before: before, after: after)
        var result: [UUID: Set<UInt32>] = [:]
        for sample in samples where result[sample.sessionID] == nil {
            let records = after.filter { matches(sample, $0) }
            let windowIDs = Set(records.map(\.windowID))
            guard records.count >= 2, windowIDs.count == records.count,
                  records.allSatisfy(stable.contains),
                  before.filter({ matches(sample, $0) }).count == records.count else { continue }
            let members = samples.filter { member in records.contains { matches(member, $0) } }
            guard members.count == records.count,
                  Set(members.map(\.sessionID)).count == members.count,
                  members.allSatisfy({ member in
                      member.processLaunchDate != nil &&
                          samples.filter { $0.sessionID == member.sessionID }.count == 1 &&
                          Set(after.filter { matches(member, $0) }.map(\.windowID)) == windowIDs &&
                          before.filter { matches(member, $0) }.count == records.count
                  }) else { continue }
            for member in members { result[member.sessionID] = windowIDs }
        }
        return result
    }

    /// Requires two stable system snapshots bracketing AX reads, and a one-to-one match
    /// in BOTH directions. Equal/overlapping alternatives, missing data and motion fail closed.
    public static func references(samples: [WindowElementSample], before: [SystemWindowRecord],
                                  after: [SystemWindowRecord], bootSessionID: UUID?) -> [UUID: WindowLifetimeReference] {
        guard let bootSessionID else { return [:] }
        let stable = stableRecords(before: before, after: after)
        var result: [UUID: WindowLifetimeReference] = [:]
        for sample in samples {
            guard let launch = sample.processLaunchDate,
                  samples.filter({ $0.sessionID == sample.sessionID }).count == 1 else { continue }
            // Include unstable records when rejecting ambiguity; never choose the stable
            // one merely because another matching window moved during this scan.
            let allMatches = after.filter { matches(sample, $0) }
            guard allMatches.count == 1, let record = allMatches.first, stable.contains(record),
                  before.filter({ matches(sample, $0) }).count == 1,
                  samples.filter({ matches($0, record) }).count == 1 else { continue }
            let reference = WindowLifetimeReference(bootSessionID: bootSessionID, processID: sample.processID,
                                                   processLaunchDate: launch, windowID: record.windowID)
            if reference.isValid { result[sample.sessionID] = reference }
        }
        return result
    }
}
