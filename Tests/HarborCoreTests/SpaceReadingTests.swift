import Foundation
import Testing
@testable import HarborCore

/// Hand-written maps with repeated-digit UUIDs and invented numbers.
struct SpaceReadingTests {
    private let left = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let right = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    private func map(rightCurrent: UInt64? = 20) -> SpaceMap {
        SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: left, currentSpaceID: 1, spaces: [
                SpaceEntry(id: 1, uuid: nil, kind: .desktop),
                SpaceEntry(id: 2, uuid: "11111111-1111-1111-1111-111111111111", kind: .desktop),
                SpaceEntry(id: 3, uuid: "33333333-3333-3333-3333-333333333333", kind: .fullscreen)]),
            DisplaySpaces(displayID: right, currentSpaceID: rightCurrent, spaces: [
                SpaceEntry(id: 20, uuid: "22222222-2222-2222-2222-222222222222", kind: .desktop),
                SpaceEntry(id: 21, uuid: "44444444-4444-4444-4444-444444444444", kind: .desktop)]),
        ])
    }

    @Test func currentSpaceIsShownAndOtherIsHidden() {
        let shown = WindowSpaceResolution.reading(spaceIDs: [1], in: map())
        #expect(shown.visibility == .shown)
        #expect(shown.displayID == left)
        #expect(shown.place == WindowSpacePlace(id: 1, token: "1/desktop/-"))
        let hidden = WindowSpaceResolution.reading(spaceIDs: [21], in: map())
        #expect(hidden.visibility == .hidden)
        #expect(hidden.displayID == right)
        #expect(hidden.place?.token == "21/desktop/44444444")
    }

    @Test func fullscreenSpaceKeepsItsKindInTheToken() {
        let reading = WindowSpaceResolution.reading(spaceIDs: [3], in: map())
        #expect(reading.visibility == .hidden)
        #expect(reading.place?.token == "3/fullscreen/33333333")
    }

    @Test func noDataIsUnknown() {
        #expect(WindowSpaceResolution.reading(spaceIDs: [], in: map()) == .unknown)
        #expect(WindowSpaceResolution.reading(spaceIDs: [99], in: map()) == .unknown)
        #expect(WindowSpaceResolution.reading(spaceIDs: [1, 99], in: map()) == .unknown)
        // A display without a current Space cannot say whether its Spaces are shown.
        #expect(WindowSpaceResolution.reading(spaceIDs: [21], in: map(rightCurrent: nil)) == .unknown)
        #expect(WindowSpaceResolution.reading(spaceIDs: [1], in: map(rightCurrent: nil)).visibility == .shown)
    }

    @Test func aWindowOnSeveralSpacesIsShownIfAnyIsCurrentAndNamesNoSpace() {
        let reading = WindowSpaceResolution.reading(spaceIDs: [2, 1], in: map())
        #expect(reading == WindowSpaceReading(visibility: .shown))
        #expect(WindowSpaceResolution.reading(spaceIDs: [2, 21], in: map()) == WindowSpaceReading(visibility: .hidden))
    }

    @Test func sharedMapReadsFromTheOneCurrentSpace() {
        let shared = SpaceMap(mode: .shared, displays: [
            DisplaySpaces(displayID: nil, currentSpaceID: 5, spaces: [
                SpaceEntry(id: 5, uuid: nil, kind: .desktop), SpaceEntry(id: 6, uuid: nil, kind: .desktop)])])
        #expect(WindowSpaceResolution.reading(spaceIDs: [5], in: shared).visibility == .shown)
        let hidden = WindowSpaceResolution.reading(spaceIDs: [6], in: shared)
        #expect(hidden.visibility == .hidden)
        #expect(hidden.displayID == nil)
    }

    @Test func aGroupHasAReadingOnlyWhenEveryMemberIsOnTheSameSingleSpace() {
        #expect(WindowSpaceResolution.groupReading([[21], [21]], in: map()).visibility == .hidden)
        #expect(WindowSpaceResolution.groupReading([[21], [20]], in: map()) == .unknown)
        #expect(WindowSpaceResolution.groupReading([[21, 20], [21, 20]], in: map()) == .unknown)
        #expect(WindowSpaceResolution.groupReading([], in: map()) == .unknown)
    }

    // MARK: window number link

    @Test func directNumberCountsOnlyWhenTheListingHasItForTheSameProcess() {
        let owners: [UInt32: Int32] = [40: 7, 41: 8]
        #expect(WindowNumberLink.resolve(direct: 40, correlated: nil, processID: 7, owners: owners) == .linked(40, .direct))
        #expect(WindowNumberLink.resolve(direct: 41, correlated: nil, processID: 7, owners: owners) == .none)
        #expect(WindowNumberLink.resolve(direct: 99, correlated: nil, processID: 7, owners: owners) == .none)
        #expect(WindowNumberLink.resolve(direct: 40, correlated: nil, processID: 7, owners: nil) == .none)
        #expect(WindowNumberLink.resolve(direct: 0, correlated: nil, processID: 7, owners: owners) == .none)
    }

    @Test func correlatedNumberIsTheFallbackAndAgreementIsFine() {
        let owners: [UInt32: Int32] = [40: 7]
        #expect(WindowNumberLink.resolve(direct: nil, correlated: 40, processID: 7, owners: owners) == .linked(40, .correlated))
        #expect(WindowNumberLink.resolve(direct: 41, correlated: 40, processID: 7, owners: owners) == .linked(40, .correlated))
        #expect(WindowNumberLink.resolve(direct: 40, correlated: 40, processID: 7, owners: owners) == .linked(40, .direct))
    }

    @Test func disagreementGivesNoLink() {
        let owners: [UInt32: Int32] = [40: 7, 41: 7]
        #expect(WindowNumberLink.resolve(direct: 40, correlated: 41, processID: 7, owners: owners) == .mismatch)
    }

    @Test func aCachedNumberIsClearedWhenAbsentOrOwnedByAnotherProcess() {
        #expect(WindowNumberLink.stillValid(40, processID: 7, owners: [40: 7]))
        #expect(!WindowNumberLink.stillValid(40, processID: 7, owners: [40: 8]))
        #expect(!WindowNumberLink.stillValid(40, processID: 7, owners: [:]))
        #expect(!WindowNumberLink.stillValid(40, processID: 7, owners: nil))
    }

    // MARK: summaries

    @Test func traceSummaryListsTheCurrentSpaceOfEachDisplay() {
        let summary = SpaceTraceSummary(map: map(), state: .stable)
        #expect(summary.currentSpaces == "AAAAAAAA:1,BBBBBBBB:20")
        let shared = SpaceMap(mode: .shared, displays: [DisplaySpaces(displayID: nil, currentSpaceID: 5, spaces: [])])
        #expect(SpaceTraceSummary(map: shared, state: .mapOnly).currentSpaces == "main:5")
    }

    @Test func menuLineSaysPluralAndSingularAndHidesZero() {
        #expect(SpaceMenuText.otherDesktopsLine(count: 0) == nil)
        #expect(SpaceMenuText.otherDesktopsLine(count: 1) == "1 window on another desktop")
        #expect(SpaceMenuText.otherDesktopsLine(count: 2) == "2 windows on other desktops")
        var counts = SpaceScanCounts()
        counts.hidden = 2; counts.unregisteredHidden = 3
        #expect(counts.onOtherDesktops == 5)
    }
}
