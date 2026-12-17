import Foundation
import Testing
@testable import HarborCore

/// Same-frame windows of one process: known as a group, never one by one.
struct InterchangeableWindowTests {
    private let boot = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let shared = Frame(x: 0, y: 80, width: 1512, height: 902)
    private let unit = Frame(x: 0, y: 0, width: 1, height: 1)
    private let launchDate = Date(timeIntervalSince1970: 500)
    private var launch: ProcessLaunch { ProcessLaunch(processID: 42, launchDate: launchDate) }

    private func sample(pid: Int32 = 42, frame: Frame? = nil, launched: Bool = true) -> WindowElementSample {
        WindowElementSample(sessionID: UUID(), processID: pid,
                            processLaunchDate: launched ? launchDate : nil, frame: frame ?? shared)
    }

    private func record(_ id: UInt32, pid: Int32 = 42, frame: Frame? = nil) -> SystemWindowRecord {
        SystemWindowRecord(processID: pid, windowID: id, frame: frame ?? shared)
    }

    private func row(_ windowID: UInt32, display: String = "laptop", mode: WindowMode = .nativeFullScreen,
                     frame: Frame? = nil, pid: Int32 = 42, bundle: String = "example.browser") -> Placement {
        Placement(window: WindowIdentity(
            sessionID: UUID(), bundleID: bundle,
            lifetime: WindowLifetimeReference(bootSessionID: boot, processID: pid,
                                              processLaunchDate: launchDate, windowID: windowID)),
            displayID: display, normalizedFrame: frame ?? unit, mode: mode)
    }

    private func twin(_ cohort: Set<UInt32>?, launch: ProcessLaunch? = nil, bundle: String = "example.browser")
        -> WindowRebindCandidate {
        WindowRebindCandidate(window: WindowIdentity(sessionID: UUID(), bundleID: bundle),
                              axFullScreen: true, normalizedFrame: unit,
                              processLaunch: launch ?? self.launch, systemWindowCohort: cohort)
    }

    // MARK: Groups

    @Test func sameFrameWindowsOfOneProcessFormAGroupOfExactlyTheirSystemWindows() {
        let a = sample(), b = sample(), alone = sample(frame: Frame(x: 2000, y: 0, width: 800, height: 600))
        let records = [record(7), record(9), record(11, frame: alone.frame)]
        let groups = WindowLifetimeCorrelation.cohorts(samples: [a, alone, b], before: records, after: records)
        #expect(groups == [a.sessionID: [7, 9], b.sessionID: [7, 9]])
        // No member gets a reference of its own.
        let references = WindowLifetimeCorrelation.references(samples: [a, alone, b], before: records,
                                                              after: records, bootSessionID: boot)
        #expect(Set(references.keys) == [alone.sessionID])
    }

    @Test func aGroupNeedsAsManyElementsAsSystemWindowsAndNoMotion() {
        let a = sample(), b = sample()
        let two = [record(7), record(9)]
        // A third system window with the same frame that no element stands for.
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, b], before: two + [record(13)],
                                                  after: two + [record(13)]).isEmpty)
        // A third element with the same frame and only two system windows.
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, b, sample()], before: two, after: two).isEmpty)
        // One of the windows moved between the two listings.
        let moved = [record(7), record(9, frame: Frame(x: 5, y: 80, width: 1512, height: 902))]
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, b], before: moved, after: two).isEmpty)
        // A window listed only after the scan.
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, b], before: [record(7)], after: two).isEmpty)
        // Same frame in another process is another application's window.
        let foreign = [record(7), record(9, pid: 77)]
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, b], before: foreign, after: foreign).isEmpty)
        // Unknown process launch.
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, sample(launched: false)], before: two,
                                                  after: two).isEmpty)
        // The same registry identity listed twice.
        #expect(WindowLifetimeCorrelation.cohorts(samples: [a, a], before: two, after: two).isEmpty)
        // A chain of frames 1 pt apart is not one frame: the ends do not match each other.
        func shiftedBy(_ points: Double) -> Frame { Frame(x: points, y: 80, width: 1512, height: 902) }
        let chain = [record(7, frame: shiftedBy(0)), record(9, frame: shiftedBy(1)), record(11, frame: shiftedBy(2))]
        let chained = [sample(frame: shiftedBy(0)), sample(frame: shiftedBy(1)), sample(frame: shiftedBy(2))]
        #expect(WindowLifetimeCorrelation.cohorts(samples: chained, before: chain, after: chain).isEmpty)
    }

    // MARK: Binding

    @Test func entriesThatRestoreIdenticallyAreBoundToTheGroupInAFixedOrder() {
        let rows = [row(9), row(7)]
        let first = twin([7, 9]), second = twin([7, 9])
        let result = WindowMatcher.rebindPlacements(rows, to: [first, second], aliveSessionIDs: [],
                                                    systemWindowIDs: [7, 9])
        #expect(result.unresolvedCandidateIDs.isEmpty)
        #expect(result.interchangeableCount == 2)
        // Lower window number first; the pairing itself carries no meaning.
        #expect(result.reboundSessionIDs == [rows[1].window.sessionID: first.window.sessionID,
                                             rows[0].window.sessionID: second.window.sessionID])
        #expect(Set(result.placements.map(\.window.sessionID)) == [first.window.sessionID, second.window.sessionID])
        #expect(result.placements.allSatisfy { $0.displayID == "laptop" && $0.mode == .nativeFullScreen })
    }

    @Test func windowedEntriesNeedTheSameFrameAndFullscreenEntriesIgnoreIt() {
        let frame = Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        let same = [row(7, mode: .floating, frame: frame), row(9, mode: .floating, frame: frame)]
        #expect(WindowMatcher.rebindPlacements(same, to: [twin([7, 9]), twin([7, 9])],
                                               aliveSessionIDs: []).interchangeableCount == 2)
        // No tolerance: a frame that differs at all makes the pairing meaningful.
        let shifted = [row(7, mode: .floating, frame: frame),
                       row(9, mode: .floating, frame: Frame(x: 0.1005, y: 0.1, width: 0.5, height: 0.5))]
        let refused = WindowMatcher.rebindPlacements(shifted, to: [twin([7, 9]), twin([7, 9])], aliveSessionIDs: [])
        #expect(refused.interchangeableCount == 0)
        #expect(refused.unresolvedCandidateIDs.count == 2)
        let fullscreen = [row(7, frame: frame), row(9)]
        #expect(WindowMatcher.rebindPlacements(fullscreen, to: [twin([7, 9]), twin([7, 9])],
                                               aliveSessionIDs: []).interchangeableCount == 2)
    }

    @Test func anyDifferenceOrGapKeepsTheGroupWithheldAndTheEntriesIntact() {
        let twins = [twin([7, 9]), twin([7, 9])]
        func refused(_ rows: [Placement], _ candidates: [WindowRebindCandidate]) -> Bool {
            let result = WindowMatcher.rebindPlacements(rows, to: candidates, aliveSessionIDs: [],
                                                        systemWindowIDs: [7, 9])
            return result.interchangeableCount == 0 && result.reboundSessionIDs.isEmpty
                && result.placements == rows
        }
        // Different displays: the pairing would matter.
        #expect(refused([row(7), row(9, display: "external")], twins))
        // Different modes.
        #expect(refused([row(7), row(9, mode: .maximized)], twins))
        // Only one of the two windows has a saved entry.
        #expect(refused([row(7)], twins))
        // A saved entry names a window outside the group.
        #expect(refused([row(7), row(8)], twins))
        // Only one member of the group is among the candidates.
        #expect(refused([row(7), row(9)], [twins[0]]))
        // Entries of an earlier launch of the application.
        #expect(refused([row(7, pid: 41), row(9, pid: 41)], twins))
        // Entries of another application.
        #expect(refused([row(7, bundle: "example.other"), row(9, bundle: "example.other")], twins))
        // Unknown process launch of a member.
        let unknown = WindowRebindCandidate(window: WindowIdentity(sessionID: UUID(), bundleID: "example.browser"),
                                            axFullScreen: true, normalizedFrame: unit,
                                            processLaunch: nil, systemWindowCohort: [7, 9])
        #expect(refused([row(7), row(9)], [twins[0], unknown]))
        // No group at all: the earlier behaviour.
        #expect(refused([row(7), row(9)], [twin(nil), twin(nil)]))
        // A third saved entry also names one of the group's windows.
        #expect(refused([row(7), row(9), row(9)], twins))
        // The same group reported for windows of two applications.
        #expect(refused([row(7), row(9)], [twins[0], twin([7, 9], bundle: "example.other")]))
    }

    @Test func anEntryThatIsStillAliveKeepsItsWindowAndTheGroupIsNotBound() {
        let rows = [row(7), row(9)]
        let twins = [twin([7, 9]), twin([7, 9])]
        // The first entry's own registry identity is still observed elsewhere.
        let result = WindowMatcher.rebindPlacements(rows, to: twins, aliveSessionIDs: [rows[0].window.sessionID])
        #expect(result.interchangeableCount == 0)
        #expect(result.reboundSessionIDs.isEmpty)
        #expect(result.placements == rows)
    }

    @Test func aGroupWhoseEntriesDifferStaysWithheldFromLearning() {
        let rows = [row(7), row(9, display: "external")]
        let twins = [twin([7, 9]), twin([7, 9])]
        let result = WindowMatcher.rebindPlacements(rows, to: twins, aliveSessionIDs: [], systemWindowIDs: [7, 9])
        #expect(result.unresolvedCandidateIDs == Set(twins.map(\.window.sessionID)))
    }

    @Test func aMemberAlreadyKnownOrAlreadySavedIsNotPartOfAnInterchangeableGroup() {
        let rows = [row(7), row(9)]
        var known = twin([7, 9])
        known.window.lifetime = rows[0].window.lifetime
        let other = twin([7, 9])
        let result = WindowMatcher.rebindPlacements(rows, to: [known, other], aliveSessionIDs: [])
        #expect(result.interchangeableCount == 0)
        // The uniquely referenced window is still bound by its own reference.
        #expect(result.reboundSessionIDs == [rows[0].window.sessionID: known.window.sessionID])
    }
}
