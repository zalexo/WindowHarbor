import Foundation
import Testing
@testable import HarborCore

/// The search for windows on desktops never shown, the pure parts. Fake elements and a fake clock; no system call.
private struct FakeElement: Equatable {
    var id: UInt64
    var role: String? = "AXWindow"
    var subrole: String? = "AXStandardWindow"
    var number: UInt32?
}

/// A clock that moves by a fixed step every time it is read.
private final class StepClock {
    var now: UInt64 = 1_000
    let step: UInt64
    var reads = 0
    init(step: UInt64) { self.step = step }
    func read() -> UInt64 { reads += 1; defer { now += step }; return now }
}

private func search(wanted: Set<UInt32>, elements: [UInt64: FakeElement], startID: UInt64 = 0,
                    limits: HiddenDiscoveryLimits = .standard,
                    clock: StepClock = StepClock(step: 1), deadline: UInt64 = .max,
                    made: ((UInt64) -> Void)? = nil,
                    subroleRead: (() -> Void)? = nil) -> HiddenSearchResult<FakeElement> {
    HiddenWindowSearch.run(wanted: wanted, startID: startID, limits: limits, deadline: deadline, clock: clock.read,
                           element: { id in made?(id); return elements[id] },
                           role: { $0.role }, subrole: { subroleRead?(); return $0.subrole }, number: { $0.number })
}

struct HiddenWindowDiscoveryTests {
    private let key = ProcessLaunchKey(processID: 501, launchDate: Date(timeIntervalSince1970: 100))
    private let other = ProcessLaunchKey(processID: 502, launchDate: Date(timeIntervalSince1970: 200))

    // MARK: search

    @Test func findsOnlyStandardWindowsWithAWantedNumber() {
        let elements: [UInt64: FakeElement] = [
            3: FakeElement(id: 3, number: 700),                          // wanted
            4: FakeElement(id: 4, role: "AXButton", number: 701),        // not a window
            5: FakeElement(id: 5, subrole: "AXDialog", number: 702),     // not a standard window
            6: FakeElement(id: 6, number: 999),                          // a window, but nobody asked
            9: FakeElement(id: 9, number: nil)]                          // number unreadable
        let result = search(wanted: [700, 701, 702], elements: elements)
        #expect(result.found.map(\.number) == [700])
        #expect(!result.budgetHit)
        #expect(result.scanned == 4000)
        #expect(result.nextID == 4000)
    }

    @Test func theSubroleIsReadOnlyForAWindowWhoseNumberWasAskedFor() {
        var subroleReads = 0
        let elements: [UInt64: FakeElement] = [
            1: FakeElement(id: 1, number: 999), 2: FakeElement(id: 2, number: 998),
            3: FakeElement(id: 3, number: 700), 4: FakeElement(id: 4, role: "AXButton", number: 700)]
        _ = search(wanted: [700], elements: elements, subroleRead: { subroleReads += 1 })
        #expect(subroleReads == 1)
    }

    @Test func aSearchResumesWhereTheLastSliceStopped() {
        var tried: [UInt64] = []
        let elements: [UInt64: FakeElement] = [3: FakeElement(id: 3, number: 700), 30: FakeElement(id: 30, number: 701)]
        // Each id costs one clock read of 10 ns; a slice of 100 ns reaches about 10 ids.
        let limits = HiddenDiscoveryLimits(maxElementID: 100, perProcessNanoseconds: 100, totalNanoseconds: 10_000)
        let clock = StepClock(step: 10)
        var next: UInt64 = 0
        var numbers: [UInt32] = []
        var slices = 0
        while next < 100, numbers.count < 2, slices < 100 {
            let result = search(wanted: Set<UInt32>([700, 701]).subtracting(numbers), elements: elements, startID: next, limits: limits, clock: clock,
                                made: { tried.append($0) })
            next = result.nextID
            numbers += result.found.map(\.number)
            slices += 1
        }
        #expect(numbers == [700, 701])
        #expect(slices > 3)
        // No id was tried twice, and none was skipped.
        #expect(tried == Array(0...30))
    }

    @Test func stopsAsSoonAsEveryWantedNumberIsFound() {
        var tried: [UInt64] = []
        let elements: [UInt64: FakeElement] = [2: FakeElement(id: 2, number: 10), 7: FakeElement(id: 7, number: 11)]
        let result = search(wanted: [10, 11], elements: elements, made: { tried.append($0) })
        #expect(result.found.map(\.number) == [10, 11])
        #expect(result.scanned == 8)
        #expect(tried == Array(0..<8))
    }

    @Test func neverGoesPastTheLastElementId() {
        var highest: UInt64 = 0
        let limits = HiddenDiscoveryLimits(maxElementID: 50)
        let result = search(wanted: [1], elements: [:], limits: limits, made: { highest = max(highest, $0) })
        #expect(highest == 49)
        #expect(result.scanned == 50)
        #expect(!result.budgetHit)
    }

    @Test func theBudgetOfOneProcessEndsItsSearch() {
        // Each clock read costs 10 ns, the budget is 100 ns: far fewer than 2000 ids are tried.
        let limits = HiddenDiscoveryLimits(maxElementID: 2000, perProcessNanoseconds: 100, totalNanoseconds: 10_000)
        let result = search(wanted: [1], elements: [:], limits: limits, clock: StepClock(step: 10))
        #expect(result.budgetHit)
        #expect(result.scanned < 20 && result.scanned > 0)
    }

    @Test func theDeadlineOfTheWholeScanEndsASearchBeforeItsOwnBudget() {
        let clock = StepClock(step: 10)
        let limits = HiddenDiscoveryLimits(maxElementID: 2000, perProcessNanoseconds: 1_000_000, totalNanoseconds: 1_000_000)
        let result = search(wanted: [1], elements: [:], limits: limits, clock: clock, deadline: clock.now + 50)
        #expect(result.budgetHit)
        #expect(result.scanned <= 5)
    }

    @Test func standardLimitsAreTheChosenOnes() {
        let limits = HiddenDiscoveryLimits.standard
        #expect(limits.maxElementID == 4000)
        #expect(limits.perProcessNanoseconds == 60_000_000)
        #expect(limits.totalNanoseconds == 120_000_000)
    }

    // MARK: targeting

    private let top: UInt64 = 4000

    @Test func aNewProcessStartsAtZeroAndResumesFromItsCursor() {
        var targeting = HiddenWindowTargeting()
        let wanted = [key: Set<UInt32>([700, 701])]
        #expect(targeting.targets(wanted: wanted, force: false, maxElementID: top)
            == [HiddenSearchTarget(key: key, numbers: [700, 701], startID: 0)])
        targeting.record(key, numbers: [700, 701], nextID: 350)
        // One window was found: a smaller set is not a change, the search goes on from 350.
        #expect(targeting.targets(wanted: [key: [701]], force: false, maxElementID: top)
            == [HiddenSearchTarget(key: key, numbers: [701], startID: 350)])
    }

    @Test func aFinishedProcessRestsUntilForcedOrUntilANewNumberAppears() {
        var targeting = HiddenWindowTargeting()
        targeting.record(key, numbers: [700], nextID: top)
        #expect(targeting.targets(wanted: [key: [700]], force: false, maxElementID: top).isEmpty)
        // A new number restarts from zero: it may sit below the cursor.
        #expect(targeting.targets(wanted: [key: [700, 702]], force: false, maxElementID: top).first?.startID == 0)
        // After settle the numbers tried before are tried again from zero.
        #expect(targeting.targets(wanted: [key: [700]], force: true, maxElementID: top).first?.startID == 0)
    }

    @Test func forceDoesNotRestartASearchThatIsStillOnItsWay() {
        var targeting = HiddenWindowTargeting()
        targeting.record(key, numbers: [700], nextID: 900)
        #expect(targeting.targets(wanted: [key: [700]], force: true, maxElementID: top).first?.startID == 900)
    }

    @Test func aProcessWithNothingWantedIsNeverTargeted() {
        let targeting = HiddenWindowTargeting()
        #expect(targeting.targets(wanted: [key: []], force: true, maxElementID: top).isEmpty)
    }

    @Test func processesWithTheLeastProgressGoFirst() {
        var targeting = HiddenWindowTargeting()
        targeting.record(key, numbers: [700], nextID: 1200)
        let order = targeting.targets(wanted: [key: [700], other: [800]], force: false, maxElementID: top).map(\.key)
        #expect(order == [other, key])
    }

    @Test func aCursorEndsWithTheProcessLaunchAndWithTheWantedNumber() {
        var targeting = HiddenWindowTargeting()
        targeting.record(key, numbers: [700, 701], nextID: 500)
        targeting.record(other, numbers: [800], nextID: 500)
        // `other` exited; 701 is no longer wanted (found, or its desktop was shown).
        targeting.prune(running: [key], wanted: [key: [700]])
        #expect(targeting.cursor(for: key)?.known == [700])
        #expect(targeting.cursor(for: key)?.nextID == 500)
        #expect(targeting.cursor(for: other) == nil)
        // The number comes back: it is new, and the search starts from zero.
        #expect(targeting.targets(wanted: [key: [700, 701]], force: false, maxElementID: top).first?.startID == 0)
        // The same pid with another launch date is a new process.
        let relaunched = ProcessLaunchKey(processID: 501, launchDate: Date(timeIntervalSince1970: 300))
        targeting.prune(running: [relaunched], wanted: [relaunched: [700]])
        #expect(targeting.cursorCount == 0)
        #expect(targeting.targets(wanted: [relaunched: [700]], force: false, maxElementID: top).first?.startID == 0)
    }

    @Test func unfinishedProcessesAreThoseWithWantedNumbersAndIdsLeft() {
        var targeting = HiddenWindowTargeting()
        targeting.record(key, numbers: [700], nextID: 900)
        targeting.record(other, numbers: [800], nextID: top)
        let third = ProcessLaunchKey(processID: 503, launchDate: nil)
        let wanted: [ProcessLaunchKey: Set<UInt32>] = [key: [700], other: [800], third: [900]]
        // `key` is on its way, `other` is done, `third` was never started.
        #expect(targeting.unfinishedCount(wanted: wanted, maxElementID: top) == 2)
        #expect(targeting.unfinishedCount(wanted: [key: []], maxElementID: top) == 0)
    }

    // MARK: trace

    @Test func theDiscoveryLineHasCountsAndNoNames() {
        let summary = HiddenDiscoverySummary(processes: 2, wanted: 3, found: 2, scannedIDs: 3999, milliseconds: 61, budgetHit: false, unfinished: 1)
        let event = TraceEvent.hiddenDiscovery(summary, observation: TraceObservation(displayUUIDs: [], spaceEpoch: 4))
        #expect(event.category == "space")
        #expect(event.message == "phase=discover pids=2 wanted=3 found=2 scannedIDs=3999 ms=61 budgetHit=false unfinished=1 displayUUIDs= spaceId=unavailable spaceEpoch=4")
        #expect(TraceEvent.hiddenDiscoverySource(ready: true).message == "phase=windowDiscovery state=ready")
        #expect(TraceEvent.hiddenDiscoverySource(ready: false).message == "phase=windowDiscovery state=missingSymbol")
    }

    @Test func theReadLineCountsDiscoveredWindowsOnlyWhenThereAreSome() {
        var counts = SpaceScanCounts()
        counts.hidden = 2
        let plain = TraceEvent.spaceRead(counts, observation: TraceObservation(displayUUIDs: [], spaceEpoch: 1))
        #expect(!plain.message.contains("discovered"))
        counts.discovered = 2
        let withCount = TraceEvent.spaceRead(counts, observation: TraceObservation(displayUUIDs: [], spaceEpoch: 1))
        #expect(withCount.message.contains("unregisteredHidden=0 discovered=2 spaceReadMs="))
    }
}
