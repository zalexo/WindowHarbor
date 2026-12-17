import Foundation
import HarborCore
import Testing

/// Pure: transitions and window sets built by hand.
struct WindowSuccessionTests {
    private let app = "example.app"
    private let start = Date(timeIntervalSince1970: 7_000)

    private func closed(_ id: UUID, _ bundleID: String = "example.app") -> WindowSpaceTransition {
        .closed(bundleID: bundleID, sessionID: id, lastDisplayID: "laptop", spaceEpoch: 1)
    }

    private func appeared(_ id: UUID, _ bundleID: String = "example.app") -> WindowSpaceTransition {
        .appeared(bundleID: bundleID, sessionID: id, displayID: "laptop", isFullscreen: true, spaceEpoch: 1)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func anOnlyWindowReplacedWithinTheLimitIsReported() {
        let old = UUID(), new = UUID()
        var succession = WindowSuccession()
        #expect(succession.observe([closed(old)], windowsByBundle: [:], at: at(0)).isEmpty)
        #expect(succession.observe([appeared(new)], windowsByBundle: [app: [new]], at: at(10)) == [old: new])
        // Reported once.
        #expect(succession.observe([], windowsByBundle: [app: [new]], at: at(11)).isEmpty)
    }

    @Test func aReplacementInsideOneScanIsReported() {
        let old = UUID(), new = UUID()
        var succession = WindowSuccession()
        #expect(succession.observe([closed(old), appeared(new)], windowsByBundle: [app: [new]], at: at(0)) == [old: new])
    }

    @Test func aWindowAppearingAfterTheLimitIsNew() {
        let old = UUID(), new = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([closed(old)], windowsByBundle: [:], at: at(0))
        #expect(succession.observe([appeared(new)], windowsByBundle: [app: [new]],
                                   at: at(WindowSuccession.defaultLimit + 1)).isEmpty)
    }

    @Test func anApplicationWithAnotherWindowReplacesNothing() {
        let old = UUID(), new = UUID(), other = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([closed(old)], windowsByBundle: [app: [other]], at: at(0))
        #expect(succession.observe([appeared(new)], windowsByBundle: [app: [other, new]], at: at(5)).isEmpty)
    }

    @Test func twoClosedWindowsOrTwoNewOnesReplaceNothing() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        var both = WindowSuccession()
        _ = both.observe([closed(a), closed(b)], windowsByBundle: [:], at: at(0))
        #expect(both.observe([appeared(c)], windowsByBundle: [app: [c]], at: at(5)).isEmpty)

        var twoNew = WindowSuccession()
        _ = twoNew.observe([closed(a)], windowsByBundle: [:], at: at(0))
        #expect(twoNew.observe([appeared(c), appeared(d)], windowsByBundle: [app: [c, d]], at: at(5)).isEmpty)
    }

    @Test func aWindowSeenAgainCancelsThePendingClosure() {
        let old = UUID(), late = UUID(), new = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([closed(old)], windowsByBundle: [:], at: at(0))
        // A window of the application turns up without an appeared transition (already tracked).
        _ = succession.observe([], windowsByBundle: [app: [late]], at: at(3))
        #expect(succession.observe([appeared(new)], windowsByBundle: [app: [new]], at: at(6)).isEmpty)
    }

    @Test func anotherApplicationsWindowDoesNotTakeThePlace() {
        let old = UUID(), new = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([closed(old)], windowsByBundle: [:], at: at(0))
        #expect(succession.observe([appeared(new, "other.app")], windowsByBundle: ["other.app": [new]],
                                   at: at(5)).isEmpty)
    }

    @Test func aWindowMinimizedWhileTheOldOneClosedIsNotItsReplacement() {
        let old = UUID(), minimized = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([appeared(old)], windowsByBundle: [app: [old, minimized]], at: at(0))
        _ = succession.observe([closed(old)], windowsByBundle: [app: [minimized]], at: at(5))
        #expect(succession.observe([appeared(minimized)], windowsByBundle: [app: [minimized]], at: at(10)).isEmpty)
    }

    @Test func aWindowUnminimizedInTheScanThatSeesTheClosureIsNotAReplacement() {
        let old = UUID(), minimized = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([appeared(old)], windowsByBundle: [app: [old, minimized]], at: at(0))
        #expect(succession.observe([closed(old), appeared(minimized)], windowsByBundle: [app: [minimized]],
                                   at: at(5)).isEmpty)
    }

    @Test func aWindowTheSystemListedBeforeTheClosureIsNotAReplacement() {
        // It stood on a desktop that was not shown, so no scan could read it until now.
        let old = UUID(), hidden = UUID(), new = UUID()
        for (window, number, replaced) in [(hidden, UInt32(20), false), (new, UInt32(30), true)] {
            var succession = WindowSuccession()
            _ = succession.observe([appeared(old)], windowsByBundle: [app: [old]], numbers: [old: 10],
                                   listed: [10, 20], at: at(0))
            _ = succession.observe([closed(old)], windowsByBundle: [:], listed: [20], at: at(5))
            let result = succession.observe([appeared(window)], windowsByBundle: [app: [window]],
                                            numbers: [window: number], listed: [20, number], at: at(10))
            #expect(result == (replaced ? [old: window] : [:]))
        }
    }

    @Test func theSameSystemWindowUnderANewIdentityIsStillHandedOver() {
        let old = UUID(), recreated = UUID()
        var succession = WindowSuccession()
        _ = succession.observe([appeared(old)], windowsByBundle: [app: [old]], numbers: [old: 10], listed: [10], at: at(0))
        #expect(succession.observe([closed(old), appeared(recreated)], windowsByBundle: [app: [recreated]],
                                   numbers: [recreated: 10], listed: [10], at: at(5)) == [old: recreated])
    }

    @Test func traceLinesNameOnlyShortSessionsAndCounts() {
        let old = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000000")!
        let new = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000000")!
        #expect(TraceEvent.windowReplaced(bundleID: "example.app", oldSessionID: old, newSessionID: new, rows: 2).message
                == "phase=windowReplaced bundleID=example.app from=AAAAAAAA to=BBBBBBBB rows=2")
        #expect(TraceEvent.manualRestore(outcome: "refused", reason: "otherDisplays").message
                == "phase=manualRestore outcome=refused reason=otherDisplays")
        #expect(TraceEvent.manualRestore(outcome: "requested").message == "phase=manualRestore outcome=requested")
    }
}
