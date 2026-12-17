import Foundation
import HarborCore
import Testing

/// Pure: the restore gate and the fullscreen toggle rule with hand-made values.
struct LateMatchRuleTests {
    private let key = "setup"
    private let start = Date(timeIntervalSince1970: 5_000)

    private func gate(saved: UUID) -> OncePerKeyRestore {
        var gate = OncePerKeyRestore()
        gate.noteTopologyBreak()
        gate.beginSettle(for: key, savedSessionIDs: [saved], at: start)
        return gate
    }

    @Test func anEntryBoundSoonAfterTheSettleStaysPending() {
        let old = UUID(), live = UUID()
        var gate = gate(saved: old)
        let late = gate.rebindSessionIDs([old: live], validSavedSessionIDs: [live], for: key,
                                         at: start.addingTimeInterval(OncePerKeyRestore.lateBindLimit))
        #expect(late.isEmpty)
        #expect(gate.isPending(live, for: key))
    }

    @Test func anEntryBoundLateIsHandledAndReported() {
        let old = UUID(), live = UUID()
        var gate = gate(saved: old)
        let late = gate.rebindSessionIDs([old: live], validSavedSessionIDs: [live], for: key,
                                         at: start.addingTimeInterval(OncePerKeyRestore.lateBindLimit + 1))
        #expect(late == [live])
        #expect(!gate.isPending(live, for: key))
        #expect(gate.restoredSessionIDs.contains(live))
    }

    @Test func withoutATimeTheOldRuleHolds() {
        let old = UUID(), live = UUID()
        var gate = gate(saved: old)
        #expect(gate.rebindSessionIDs([old: live], for: key).isEmpty)
        #expect(gate.isPending(live, for: key))
    }

    @Test func aNewSettleOfTheSameSetupStartsTheClockAgain() {
        let old = UUID(), live = UUID()
        var gate = gate(saved: old)
        let later = start.addingTimeInterval(3_600)
        gate.beginSettle(for: key, savedSessionIDs: [old], at: later)
        #expect(gate.rebindSessionIDs([old: live], for: key, at: later.addingTimeInterval(5)).isEmpty)
        #expect(gate.isPending(live, for: key))
    }

    @Test func anEntryNoLongerPendingIsNotReported() {
        let old = UUID(), live = UUID()
        var gate = gate(saved: old)
        gate.markHandled(old, for: key)
        #expect(gate.rebindSessionIDs([old: live], for: key, at: start.addingTimeInterval(600)).isEmpty)
    }

    private func reading(_ id: UUID, fullscreen: Bool?, display: String = "external") -> PlacementReading {
        let frame = Frame(x: 0, y: 0, width: 100, height: 100)
        return PlacementReading(window: WindowIdentity(sessionID: id, bundleID: "example.app"), axFullScreen: fullscreen,
                                displayID: display, frame: frame, visibleFrame: frame)
    }

    private let scope = FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 1, generation: 1)

    @Test func turningFullscreenOffOrOnInsideAScopeIsAChange() {
        let id = UUID()
        var evidence = FullscreenToggleEvidence()
        #expect(evidence.observe([reading(id, fullscreen: true)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: true)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: false)], scope: scope) == [id])
        #expect(evidence.observe([reading(id, fullscreen: true)], scope: scope) == [id])
    }

    @Test func aNewScopeAMissingWindowOrAnUnknownStateStartsFromABaseline() {
        let id = UUID()
        var evidence = FullscreenToggleEvidence()
        _ = evidence.observe([reading(id, fullscreen: true)], scope: scope)
        let next = FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 1, generation: 2)
        #expect(evidence.observe([reading(id, fullscreen: false)], scope: next).isEmpty)
        #expect(evidence.observe([], scope: next).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: true)], scope: next).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: nil)], scope: next).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: false)], scope: next).isEmpty)
        #expect(evidence.observe([reading(id, fullscreen: true, display: "")], scope: next).isEmpty)
    }
}
