import Foundation
import Testing
@testable import HarborCore

struct WindowLifetimeTests {
    private let boot = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let frame = Frame(x: 10, y: 20, width: 500, height: 400)
    private func reference(_ id: UInt32 = 10, pid: Int32 = 123, launch: Double = 100) -> WindowLifetimeReference {
        WindowLifetimeReference(bootSessionID: boot, processID: pid,
                                processLaunchDate: Date(timeIntervalSince1970: launch), windowID: id)
    }
    private func placement(_ ref: WindowLifetimeReference?) -> Placement {
        Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture", accessibilityID: "NSWindow", lifetime: ref),
                  displayID: "desired", normalizedFrame: frame, mode: .nativeFullScreen)
    }
    private func candidate(_ ref: WindowLifetimeReference?) -> WindowRebindCandidate {
        WindowRebindCandidate(window: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture", accessibilityID: "NSWindow", lifetime: ref),
                              axFullScreen: false, normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1))
    }
    @Test func observerRestartRebindsGenericIdentifiersDespiteMovedGeometryAndMode() {
        let old = placement(reference()), live = candidate(reference())
        let result = WindowMatcher.rebindPlacements([old], to: [live], aliveSessionIDs: [])
        #expect(result.reboundSessionIDs == [old.window.sessionID: live.window.sessionID])
        #expect(result.unresolvedCandidateIDs.isEmpty)
        #expect(result.placements[0].displayID == old.displayID)
        #expect(result.placements[0].normalizedFrame == old.normalizedFrame)
        #expect(result.placements[0].mode == old.mode)
    }
    @Test func twoSameAppWindowsKeepDistinctSavedTargetsWithReversedCandidates() {
        let rows = [placement(reference(10)), placement(reference(11))]
        let live = [candidate(reference(11)), candidate(reference(10))]
        let result = WindowMatcher.rebindPlacements(rows, to: live, aliveSessionIDs: [])
        #expect(result.reboundSessionIDs == [rows[0].window.sessionID: live[1].window.sessionID,
                                            rows[1].window.sessionID: live[0].window.sessionID])
        #expect(result.placements.count == 2)
    }
    @Test func bootLaunchPIDWindowAndBundleMismatchesNeverRebind() {
        let old = placement(reference())
        var reboot = reference(); reboot.bootSessionID = UUID()
        var invalid = reference(); invalid.windowID = 0
        var foreign = candidate(reference()); foreign.window.bundleID = "example.other"
        for live in [candidate(reboot), candidate(reference(pid: 124)), candidate(reference(launch: 101)),
                     candidate(reference(11)), candidate(invalid), candidate(nil), foreign] {
            let result = WindowMatcher.rebindPlacements([old], to: [live], aliveSessionIDs: [])
            #expect(result.reboundSessionIDs.isEmpty)
            #expect(result.placements == [old])
        }
    }
    @Test func duplicateReferencesAndClaimedLiveRowsAreNeverGuessed() {
        let old = placement(reference()), second = placement(reference()), live = candidate(reference())
        #expect(WindowMatcher.rebindPlacements([old, second], to: [live], aliveSessionIDs: []).reboundSessionIDs.isEmpty)
        #expect(WindowMatcher.rebindPlacements([old], to: [live, candidate(reference())], aliveSessionIDs: []).reboundSessionIDs.isEmpty)
        #expect(WindowMatcher.rebindPlacements([old], to: [live], aliveSessionIDs: [old.window.sessionID]).reboundSessionIDs.isEmpty)
    }
    @Test func stableUniqueSystemWindowCanBeCorrelatedButBothDirectionsMustBeUnique() {
        let a = WindowElementSample(sessionID: UUID(), processID: 123, processLaunchDate: Date(timeIntervalSince1970: 100), frame: frame)
        let b = WindowElementSample(sessionID: UUID(), processID: 123, processLaunchDate: a.processLaunchDate, frame: frame)
        let record = SystemWindowRecord(processID: 123, windowID: 10, frame: frame)
        func correlate(_ samples: [WindowElementSample], _ before: [SystemWindowRecord], _ after: [SystemWindowRecord]) -> [UUID: WindowLifetimeReference] {
            WindowLifetimeCorrelation.references(samples: samples, before: before, after: after, bootSessionID: boot)
        }
        #expect(correlate([a], [record], [record]) == [a.sessionID: reference()])
        #expect(correlate([a, b], [record], [record]).isEmpty)
        var other = record; other.windowID = 11
        #expect(correlate([a], [record, other], [record, other]).isEmpty)
        #expect(correlate([a], [], [record]).isEmpty)
        #expect(correlate([a], [record], []).isEmpty)
        var moved = record; moved.frame.x += 10
        #expect(correlate([a], [moved], [record]).isEmpty)
        #expect(correlate([a], [record, moved], [record]).isEmpty)
        var movingOther = record; movingOther.windowID = 11
        var movedOther = movingOther; movedOther.frame.x += 20
        #expect(correlate([a], [record, movingOther], [record, movedOther]).isEmpty)
        #expect(WindowLifetimeCorrelation.references(samples: [a], before: [record], after: [record], bootSessionID: nil).isEmpty)
        let unknown = WindowElementSample(sessionID: UUID(), processID: 123, processLaunchDate: nil, frame: frame)
        #expect(correlate([unknown], [record], [record]).isEmpty)
    }
    @Test func registryUUIDSurvivesDestroyedAndReplacedAXElementWithoutProfileGuessing() {
        let old = placement(reference()).window, replacement = candidate(reference()).window
        let recovered = WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [replacement])
        #expect(recovered == [replacement.sessionID: old.sessionID])
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: []).isEmpty)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [old]).isEmpty)
    }
    @Test func registryContinuityRejectsAmbiguityMissingEvidenceAndUUIDStillInUse() {
        let old = placement(reference()).window, replacement = candidate(reference()).window
        let duplicate = placement(reference()).window
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old, duplicate], observed: [replacement]).isEmpty)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [replacement, candidate(reference()).window]).isEmpty)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [old, replacement]).isEmpty)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [candidate(nil).window]).isEmpty)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old], observed: [candidate(reference(launch: 101)).window]).isEmpty)
        var conflicting = old; conflicting.lifetime = reference(11)
        #expect(WindowLifetimeCorrelation.recoveredSessionIDs(previous: [old, conflicting],
                    observed: [replacement, candidate(reference(11)).window]).isEmpty)
    }
    @Test func legacyIdentityDecodesWithoutLifetimeAndNewEvidenceRoundTrips() throws {
        let old = placement(nil).window
        let encoded = try JSONEncoder().encode(old)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("lifetime"))
        #expect(try JSONDecoder().decode(WindowIdentity.self, from: encoded) == old)
        let identity = placement(reference()).window
        #expect(try JSONDecoder().decode(WindowIdentity.self, from: JSONEncoder().encode(identity)) == identity)
    }
}
