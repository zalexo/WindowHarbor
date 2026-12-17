import Foundation
import Testing
@testable import HarborCore

struct FullscreenMoveEvidenceTests {
    private let visible = Frame(x: 0, y: 0, width: 1000, height: 800)
    private let scope = FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 7, generation: 3)

    private func reading(_ window: WindowIdentity, on display: String, fullscreen: Bool? = true) -> PlacementReading {
        PlacementReading(window: window, axFullScreen: fullscreen, displayID: display, frame: visible, visibleFrame: visible)
    }

    @Test func firstReadingIsNeverAMoveAndADisplayChangeIsOneOnceTwoReadingsAgree() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope) == [window.sessionID])
        // The mark stays, so a save that failed once is not the only chance to learn the move.
        #expect(evidence.observe([reading(window, on: "external")], scope: scope) == [window.sessionID])
    }

    @Test func oneDeviatingReadingIsOnlyACandidateAndChangesNothing() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        // A reading taken mid-animation, then back where it was.
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        // Two different deviations in a row do not confirm either.
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "third")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)

        // A confirmed move keeps its mark only while the window is read on that display.
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope) == [window.sessionID])
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope) == [window.sessionID])
    }

    @Test(arguments: [
        FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 8, generation: 3),
        FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 7, generation: 4),
        FullscreenMoveEvidence.Scope(environmentKey: "other", epoch: 7, generation: 3)
    ])
    func displayTransitionRestoreOrOtherSetupStartsWithoutBaselines(next: FullscreenMoveEvidence.Scope) {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        // Found on the laptop after the transition: a collapse, not a choice.
        #expect(evidence.observe([reading(window, on: "laptop")], scope: next).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: next).isEmpty)
    }

    @Test func aPassWithoutTheWindowDropsItsBaselineAndAnOrdinaryReadingClearsItsMark() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let other = WindowIdentity(sessionID: UUID(), bundleID: "terminal")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        // Quarantined, held or unreadable windows are simply absent from the admitted readings.
        #expect(evidence.observe([reading(other, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)

        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope) == [window.sessionID])
        // Left fullscreen on the same display, then entered it there again: nothing moved.
        #expect(evidence.observe([reading(window, on: "external", fullscreen: false)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        // A reading without a display or a fullscreen state is no baseline.
        #expect(evidence.observe([reading(window, on: "", fullscreen: true)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external", fullscreen: nil)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
    }

    @Test func manualBaselineClearsACandidateAndAMoveMark() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        evidence.rebase([reading(window, on: "laptop")], scope: scope)
        // Same display as the manual baseline: nothing moved.
        #expect(evidence.observe([reading(window, on: "laptop")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope) == [window.sessionID])
        evidence.rebase([reading(window, on: "external")], scope: scope)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
    }

    @Test func learningAcceptsAnotherFullscreenDisplayOnlyForWindowsMovedWhileStable() {
        let moved = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let collapsed = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        let unit = Frame(x: 0, y: 0, width: 1, height: 1)
        let saved = [
            Placement(window: moved, displayID: "laptop", normalizedFrame: unit, mode: .nativeFullScreen),
            Placement(window: collapsed, displayID: "external", normalizedFrame: unit, mode: .nativeFullScreen)
        ]
        let updates = PlacementLearning.updates(
            from: [reading(moved, on: "external"), reading(collapsed, on: "laptop")],
            saved: saved, movedWhileStable: [moved.sessionID])
        #expect(updates.map(\.window.sessionID) == [moved.sessionID])
        #expect(updates.first?.displayID == "external")
        #expect(updates.first?.mode == .nativeFullScreen)
    }

    @Test func anOrdinaryWindowThatWentFullscreenOnAnotherDisplayMoved() {
        // Seen on the Mac on 18 November 2026: Firefox opened on the laptop and was made
        // fullscreen on an external display.
        let window = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "laptop", fullscreen: false)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: scope) == [window.sessionID])
    }

    @Test func anOrdinaryWindowFoundFullscreenAfterADisplayChangeDidNotMove() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        let next = FullscreenMoveEvidence.Scope(environmentKey: "setup", epoch: 7, generation: 4)
        var evidence = FullscreenMoveEvidence()
        #expect(evidence.observe([reading(window, on: "laptop", fullscreen: false)], scope: scope).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: next).isEmpty)
        #expect(evidence.observe([reading(window, on: "external")], scope: next).isEmpty)
    }

    @Test func learningTurnsASavedOrdinaryWindowFullscreenElsewhereOnlyWhenItMovedWhileStable() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        let saved = [Placement(window: window, displayID: "laptop",
                               normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5), mode: .floating)]
        let refused = PlacementLearning.updates(from: [reading(window, on: "external")], saved: saved)
        #expect(refused.isEmpty)
        let learned = PlacementLearning.updates(from: [reading(window, on: "external")], saved: saved,
                                                movedWhileStable: [window.sessionID])
        #expect(learned.first?.displayID == "external")
        #expect(learned.first?.mode == .nativeFullScreen)
    }
}
