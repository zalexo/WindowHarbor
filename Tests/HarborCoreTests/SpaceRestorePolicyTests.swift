import Foundation
import Testing
@testable import HarborCore

/// The truth table of the restore rule. Every row that is not the one "wait" case
/// must answer "restore as today".
struct SpaceRestorePolicyTests {
    private let left = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let right = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    private func facts(stable: Bool = true, mode: SpaceMap.Mode = .perDisplay,
                       visibility: SpaceVisibility = .hidden, kind: SpaceKind? = .desktop,
                       displayID: String? = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB") -> SpaceRestoreFacts {
        SpaceRestoreFacts(stable: stable, mode: mode, visibility: visibility, kind: kind, displayID: displayID)
    }

    @Test func aHiddenDesktopOfAnotherDisplayWaits() {
        #expect(!SpaceRestorePolicy.mayRestoreNow(facts: facts(), axFullScreen: false, savedDisplayID: left))
    }

    @Test func aHiddenDesktopOfTheSavedDisplayIsRestoredAtOnce() {
        #expect(SpaceRestorePolicy.mayRestoreNow(facts: facts(), axFullScreen: false, savedDisplayID: right))
        // Display ids are compared without regard to case.
        #expect(SpaceRestorePolicy.mayRestoreNow(facts: facts(), axFullScreen: false,
                                                 savedDisplayID: right.lowercased()))
    }

    @Test func everyDoubtfulOrOutsideCaseTakesTodaysPath() {
        let cases: [(String, SpaceRestoreFacts?, Bool?)] = [
            ("no reading", nil, false),
            ("unstable", facts(stable: false), false),
            ("shared mode", facts(mode: .shared), false),
            ("shown", facts(visibility: .shown), false),
            ("unknown visibility", facts(visibility: .unknown), false),
            ("fullscreen Space", facts(kind: .fullscreen), false),
            ("other kind", facts(kind: .other(7)), false),
            ("no kind", facts(kind: nil), false),
            ("owner unknown", facts(displayID: nil), false),
            ("owner empty", facts(displayID: ""), false),
            ("window is fullscreen", facts(), true),
            ("fullscreen unreadable", facts(), nil),
        ]
        for (name, input, fullscreen) in cases {
            #expect(SpaceRestorePolicy.mayRestoreNow(facts: input, axFullScreen: fullscreen, savedDisplayID: left),
                    "\(name)")
        }
    }

    @Test func waitingLineIsPlainEnglish() {
        #expect(SpaceRestoreText.waitingLine(deferred: 0) == nil)
        #expect(SpaceRestoreText.waitingLine(deferred: 1) == "1 window waits for its desktop")
        #expect(SpaceRestoreText.waitingLine(deferred: 2) == "2 windows wait for their desktops")
    }

    @Test func traceLinesCarryCountsAndIdPrefixesOnly() {
        let observation = TraceObservation(displayUUIDs: [left], spaceEpoch: 3)
        let result = TraceEvent.restoreResult(epoch: 1, generation: 2, attempted: 1, applied: 1, skipped: 0,
                                               quarantined: 0, deferred: 2, observation: observation)
        #expect(result.message.contains(" deferred=2 "))
        let none = TraceEvent.restoreResult(epoch: 1, generation: 2, attempted: 1, applied: 1, skipped: 0,
                                             quarantined: 0, deferred: 0, observation: observation)
        let absent = TraceEvent.restoreResult(epoch: 1, generation: 2, attempted: 1, applied: 1, skipped: 0,
                                               quarantined: 0, observation: observation)
        #expect(none == absent)
        let deferred = TraceEvent.restoreDeferred(bundleID: "example.fixture", sessionID: UUID(),
                                                  savedDisplayID: left, spaceDisplayID: right, epoch: 1, generation: 2)
        #expect(deferred.message.contains("savedDisplay=AAAAAAAA spaceDisplay=BBBBBBBB"))
        #expect(!deferred.message.lowercased().contains("title"))
        #expect(TraceEvent.spaceEvidenceHistory(storedUUIDs: 4, stillPresent: 3).message
                == "phase=bootChanged storedUUIDs=4 stillPresent=3")
    }
}
