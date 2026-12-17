import Foundation
import Testing
@testable import HarborCore

/// Pure: events from the real factories, dates built by hand. No file is written.
struct TraceRepeatFilterTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let observation = TraceObservation(displayUUIDs: ["AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"], spaceEpoch: 4)

    private func scan(windows: Int = 3) -> TraceEvent {
        TraceEvent.accessibilityScan(apps: 2, windows: windows, attributeErrors: 0, errorCode: nil,
                                     observation: observation)
    }

    private func spaceRead(readMs: Int) -> TraceEvent {
        var counts = SpaceScanCounts()
        counts.shown = 3
        counts.readMs = readMs
        return TraceEvent.spaceRead(counts, observation: observation)
    }

    private func capture(_ outcome: TraceCaptureOutcome, updates: Int = 0) -> TraceEvent {
        TraceEvent.capture(outcome: outcome, manual: false, epoch: 1, generation: 1, displays: 1,
                           updates: updates, quarantined: 0, profileHit: true, observation: observation)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func everyScanLineKindIsRecognizedFromTheRealFactories() {
        let matching = TraceEvent.windowMatching(candidates: 1, lifetimeReferences: 1, rebound: 0,
                                                 unresolved: 0, unresolvedWithoutReference: 0,
                                                 unresolvedWithoutIdentifier: 0)
        for event in [scan(), spaceRead(readMs: 3), matching, capture(.unchanged), capture(.skipped)] {
            #expect(TraceRepeatFilter.kind(of: event) != nil, "\(event.message)")
        }
        for event in [capture(.saved), capture(.queued), capture(.saveFailed), TraceEvent.freeze(),
                      TraceEvent.launch(trusted: true)] {
            #expect(TraceRepeatFilter.kind(of: event) == nil, "\(event.message)")
        }
    }

    @Test func anUnchangedScanLineIsWrittenOnceAndTheNextChangeCountsTheLeftOutLines() {
        var filter = TraceRepeatFilter()
        #expect(filter.admit(scan(), at: at(0)) == scan())
        #expect(filter.admit(scan(), at: at(20)) == nil)
        #expect(filter.admit(scan(), at: at(40)) == nil)
        let changed = filter.admit(scan(windows: 4), at: at(60))
        #expect(changed?.message == scan(windows: 4).message + " repeated=2")
        #expect(changed?.category == "accessibility")
        // Nothing was left out since the changed line, so the return to three windows has no count.
        #expect(filter.admit(scan(), at: at(80)) == scan())
    }

    @Test func onlyTheMeasuredDurationMayDiffer() {
        var filter = TraceRepeatFilter()
        #expect(filter.admit(spaceRead(readMs: 3), at: at(0)) != nil)
        #expect(filter.admit(spaceRead(readMs: 9), at: at(20)) == nil)
    }

    @Test func anUnchangedLineIsWrittenAgainAfterAnHour() {
        var filter = TraceRepeatFilter()
        #expect(filter.admit(scan(), at: at(0)) != nil)
        #expect(filter.admit(scan(), at: at(3599)) == nil)
        #expect(filter.admit(scan(), at: at(3600))?.message == scan().message + " repeated=1")
        #expect(filter.admit(scan(), at: at(3620)) == nil)
    }

    @Test func aClockThatWentBackWritesTheLine() {
        var filter = TraceRepeatFilter()
        #expect(filter.admit(scan(), at: at(100)) != nil)
        #expect(filter.admit(scan(), at: at(50)) != nil)
    }

    @Test func kindsAreKeptApartAndOtherLinesAlwaysPass() {
        var filter = TraceRepeatFilter()
        #expect(filter.admit(capture(.unchanged), at: at(0)) != nil)
        #expect(filter.admit(capture(.skipped), at: at(1)) != nil)
        #expect(filter.admit(scan(), at: at(2)) != nil)
        #expect(filter.admit(capture(.unchanged), at: at(20)) == nil)
        #expect(filter.admit(capture(.skipped), at: at(21)) == nil)
        // A saved capture or a freeze repeats on purpose: each one is an event.
        #expect(filter.admit(capture(.saved, updates: 1), at: at(30)) == capture(.saved, updates: 1))
        #expect(filter.admit(capture(.saved, updates: 1), at: at(31)) == capture(.saved, updates: 1))
        #expect(filter.admit(TraceEvent.freeze(), at: at(32)) == TraceEvent.freeze())
        #expect(filter.admit(TraceEvent.freeze(), at: at(33)) == TraceEvent.freeze())
    }
}
