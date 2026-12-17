import Foundation
import HarborCore
import Testing

/// Pure: maps and readings built by hand. No system call is made.
struct SteadySpaceMovesTests {
    private let laptop = "AAAAAAAA-0000-0000-0000-000000000000"
    private let external = "BBBBBBBB-0000-0000-0000-000000000000"
    private let fullscreenUUID = "F0F0F0F0-0000-0000-0000-000000000000"

    private func map(fullscreenOn owner: String, id: UInt64 = 30, uuid: String? = nil,
                     extra: String? = nil) -> SpaceMap {
        let fullscreen = SpaceEntry(id: id, uuid: uuid ?? fullscreenUUID, kind: .fullscreen)
        var displays = [
            DisplaySpaces(displayID: laptop, currentSpaceID: 1,
                          spaces: [SpaceEntry(id: 1, uuid: nil, kind: .desktop)] + (owner == laptop ? [fullscreen] : [])),
            DisplaySpaces(displayID: external, currentSpaceID: 20,
                          spaces: [SpaceEntry(id: 20, uuid: "D0D0D0D0-0000-0000-0000-000000000000", kind: .desktop)]
                              + (owner == external ? [fullscreen] : [])),
        ]
        if let extra { displays.append(DisplaySpaces(displayID: extra, currentSpaceID: 40, spaces: [SpaceEntry(id: 40, uuid: "E0E0E0E0-0000-0000-0000-000000000000", kind: .desktop)])) }
        return SpaceMap(mode: .perDisplay, displays: displays)
    }

    private func reading(on display: String, uuid: String? = nil, fullscreen: Bool? = true,
                         spaceDisplay: String? = nil, kind: SpaceKind = .fullscreen) -> PlacementReading {
        let frame = Frame(x: 0, y: 0, width: 100, height: 100)
        return PlacementReading(
            window: WindowIdentity(sessionID: UUID(), bundleID: "example.app"), axFullScreen: fullscreen,
            displayID: display, frame: frame, visibleFrame: frame,
            space: SpaceEvidence(uuid: uuid ?? fullscreenUUID, kind: kind, displayID: spaceDisplay ?? display, ordinal: nil))
    }

    @Test func aMoveBetweenQuietReadsWithTheSameDisplaysIsRecorded() {
        var moves = SteadySpaceMoves()
        #expect(moves.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0).isEmpty)
        let recorded = moves.observe(map(fullscreenOn: external), eventsBefore: 0, eventsAfter: 0)
        #expect(recorded.map(\.spaceID) == [30])
        #expect(moves.destinations == [fullscreenUUID: external])
        #expect(moves.confirms(reading(on: external)))
        #expect(!moves.confirms(reading(on: laptop, spaceDisplay: laptop)))
    }

    @Test func aDisplayEventBetweenOrDuringReadsRecordsNothing() {
        var between = SteadySpaceMoves()
        between.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        #expect(between.observe(map(fullscreenOn: external), eventsBefore: 1, eventsAfter: 1).isEmpty)
        #expect(!between.confirms(reading(on: external)))

        var during = SteadySpaceMoves()
        during.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        #expect(during.observe(map(fullscreenOn: external), eventsBefore: 0, eventsAfter: 1).isEmpty)

        var duringFirst = SteadySpaceMoves()
        duringFirst.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 1)
        #expect(duringFirst.observe(map(fullscreenOn: external), eventsBefore: 1, eventsAfter: 1).isEmpty)
        #expect(duringFirst.destinations.isEmpty)
    }

    @Test func aChangedSetOfDisplaysRecordsNothing() {
        var moves = SteadySpaceMoves()
        moves.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        let third = "CCCCCCCC-0000-0000-0000-000000000000"
        #expect(moves.observe(map(fullscreenOn: external, extra: third), eventsBefore: 0, eventsAfter: 0).isEmpty)
    }

    @Test func desktopsAndSpacesWithoutUUIDAreNotRecorded() {
        var moves = SteadySpaceMoves()
        let desktop = SpaceEntry(id: 5, uuid: "C1C1C1C1-0000-0000-0000-000000000000", kind: .desktop)
        let before = SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: laptop, currentSpaceID: 1, spaces: [SpaceEntry(id: 1, uuid: nil, kind: .desktop), desktop]),
            DisplaySpaces(displayID: external, currentSpaceID: 20, spaces: [SpaceEntry(id: 20, uuid: nil, kind: .desktop)]),
        ])
        let after = SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: laptop, currentSpaceID: 1, spaces: [SpaceEntry(id: 1, uuid: nil, kind: .desktop)]),
            DisplaySpaces(displayID: external, currentSpaceID: 20, spaces: [SpaceEntry(id: 20, uuid: nil, kind: .desktop), desktop]),
        ])
        moves.observe(before, eventsBefore: 0, eventsAfter: 0)
        #expect(moves.observe(after, eventsBefore: 0, eventsAfter: 0).isEmpty)
    }

    @Test func aReadingMustBeFullscreenAndAgreeWithItsSpace() {
        var moves = SteadySpaceMoves()
        moves.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        moves.observe(map(fullscreenOn: external), eventsBefore: 0, eventsAfter: 0)
        #expect(!moves.confirms(reading(on: external, fullscreen: false)))
        #expect(!moves.confirms(reading(on: external, fullscreen: nil)))
        #expect(!moves.confirms(reading(on: external, spaceDisplay: laptop)))
        #expect(!moves.confirms(reading(on: external, uuid: "99999999-0000-0000-0000-000000000000")))
        #expect(!moves.confirms(reading(on: external, kind: .desktop)))
    }

    @Test func aRecordIsDroppedWhenItsSpaceIsGone() {
        var moves = SteadySpaceMoves()
        moves.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        moves.observe(map(fullscreenOn: external), eventsBefore: 0, eventsAfter: 0)
        // The window left fullscreen and entered it again: a new Space with a new UUID.
        moves.observe(map(fullscreenOn: external, id: 31, uuid: "F1F1F1F1-0000-0000-0000-000000000000"),
                      eventsBefore: 0, eventsAfter: 0)
        #expect(moves.destinations.isEmpty)
    }

    @Test func aLaterMoveAcrossADisplayEventKeepsTheUsersRecord() {
        var moves = SteadySpaceMoves()
        moves.observe(map(fullscreenOn: laptop), eventsBefore: 0, eventsAfter: 0)
        moves.observe(map(fullscreenOn: external), eventsBefore: 0, eventsAfter: 0)
        // The external display left and came back; macOS put the Space on the laptop meanwhile.
        moves.observe(map(fullscreenOn: laptop), eventsBefore: 2, eventsAfter: 2)
        #expect(moves.destinations == [fullscreenUUID: external])
        #expect(!moves.confirms(reading(on: laptop)))
    }

    @Test func atLaunchOnlyTheFirstFullscreenReadingOfEachWindowIsTaken() {
        let first = reading(on: external)
        let seen = reading(on: external)
        let windowed = reading(on: external, fullscreen: false)
        let disagreeing = reading(on: external, spaceDisplay: laptop)
        let taken = LaunchLayout.taken([first, seen, windowed, disagreeing], alreadyRead: [seen.window.sessionID])
        #expect(taken == [first.window.sessionID])
    }

    @Test func directLifetimeNeedsABootSessionAndALaunchDate() {
        let launch = Date(timeIntervalSince1970: 1_000)
        #expect(WindowLifetimeReference.direct(bootSessionID: nil, processID: 5, processLaunchDate: launch, windowID: 9) == nil)
        #expect(WindowLifetimeReference.direct(bootSessionID: UUID(), processID: 5, processLaunchDate: nil, windowID: 9) == nil)
        #expect(WindowLifetimeReference.direct(bootSessionID: UUID(), processID: 5, processLaunchDate: launch, windowID: 0) == nil)
        #expect(WindowLifetimeReference.direct(bootSessionID: UUID(), processID: 5, processLaunchDate: launch, windowID: 9)?.windowID == 9)
    }

    @Test func aWindowWithATwinOrNotListedIsNotSingle() {
        let frame = Frame(x: 0, y: 0, width: 100, height: 100)
        let records = [SystemWindowRecord(processID: 1, windowID: 10, frame: frame),
                       SystemWindowRecord(processID: 1, windowID: 11, frame: frame),
                       SystemWindowRecord(processID: 2, windowID: 20, frame: frame),
                       SystemWindowRecord(processID: 1, windowID: 12, frame: Frame(x: 5, y: 0, width: 100, height: 100))]
        #expect(!SystemWindowRecord.isSingle(10, in: records))
        #expect(SystemWindowRecord.isSingle(12, in: records))
        #expect(SystemWindowRecord.isSingle(20, in: records))
        #expect(!SystemWindowRecord.isSingle(99, in: records))
    }
}
