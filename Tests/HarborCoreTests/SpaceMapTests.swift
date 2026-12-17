import Foundation
import Testing
@testable import HarborCore

/// Fixtures follow the shape of `SLSCopyManagedDisplaySpaces`, with invented ids, repeated-digit
/// UUIDs and a deliberate fake `name` field that must never appear in any output.
struct SpaceMapParserTests {
    private let laptop = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let external = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
    private let tv = "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC"

    private func space(_ id: Int, uuid: String, type: Int = 0) -> [String: Any] {
        ["ManagedSpaceID": id, "id64": id, "uuid": uuid, "type": type, "name": "Fixture Title"]
    }

    private func display(_ identifier: String, current: Int?, _ spaces: [[String: Any]]) -> [String: Any] {
        var entry: [String: Any] = ["Display Identifier": identifier, "Spaces": spaces]
        if let current { entry["Current Space"] = ["ManagedSpaceID": current, "uuid": "ignored"] }
        return entry
    }

    private func parsed(_ raw: [Any]) -> (SpaceMap, Int)? {
        guard case .map(let map, let skipped) = SpaceMapParser.parse(raw) else { return nil }
        return (map, skipped)
    }

    @Test func threeDisplaysWithDesktopsAndFullscreenSpaces() throws {
        let raw: [Any] = [
            display(laptop, current: 5, [space(5, uuid: "11111111-1111-1111-1111-111111111111"),
                                         space(6, uuid: "22222222-2222-2222-2222-222222222222", type: 4)]),
            display(external, current: 8, [space(8, uuid: "33333333-3333-3333-3333-333333333333")]),
            display(tv, current: 9, [space(9, uuid: "44444444-4444-4444-4444-444444444444")]),
        ]
        let (map, skipped) = try #require(parsed(raw))
        #expect(skipped == 0)
        #expect(map.mode == .perDisplay)
        #expect(map.displays.map(\.displayID) == [laptop, external, tv])
        #expect(map.displays[0].currentSpaceID == 5)
        #expect(map.displays[0].spaces.map(\.kind) == [.desktop, .fullscreen])
        #expect(map.displays[0].spaces.map(\.id) == [5, 6])
    }

    @Test func emptyUUIDIsNilAndMainAloneIsShared() throws {
        let raw: [Any] = [display("Main", current: 1, [space(1, uuid: ""), space(2, uuid: "22222222-2222-2222-2222-222222222222")])]
        let (map, _) = try #require(parsed(raw))
        #expect(map.mode == .shared)
        #expect(map.displays[0].displayID == nil)
        #expect(map.displays[0].spaces[0].uuid == nil)
        #expect(map.displays[0].spaces[1].uuid != nil)
    }

    @Test func mainBesideUUIDsHasNoDisplayIdAndStaysPerDisplay() throws {
        let raw: [Any] = [display("Main", current: 1, [space(1, uuid: "")]), display(external, current: 8, [space(8, uuid: "33333333-3333-3333-3333-333333333333")])]
        let (map, _) = try #require(parsed(raw))
        #expect(map.mode == .perDisplay)
        #expect(map.displays.map(\.displayID) == [nil, external])
    }

    @Test func missingCurrentSpaceIsNil() throws {
        let (map, _) = try #require(parsed([display(laptop, current: nil, [space(5, uuid: "")])]))
        #expect(map.displays[0].currentSpaceID == nil)
        #expect(map.displays[0].spaces.count == 1)
    }

    @Test func unknownTypeIsKeptAsOther() throws {
        let (map, _) = try #require(parsed([display(laptop, current: 5, [space(5, uuid: "", type: 2)])]))
        #expect(map.displays[0].spaces[0].kind == .other(2))
        #expect(map.displays[0].spaces[0].kind.token == "other2")
    }

    @Test func wrongOuterShapeIsUnexpected() {
        #expect(SpaceMapParser.parse([]) == .unexpectedShape)
        #expect(SpaceMapParser.parse(["text"]) == .unexpectedShape)
        #expect(SpaceMapParser.parse([["Spaces": []]]) == .unexpectedShape)
        #expect(SpaceMapParser.parse([["Display Identifier": laptop]]) == .unexpectedShape)
        #expect(SpaceMapParser.parse([["Display Identifier": laptop, "Spaces": "none"]]) == .unexpectedShape)
        #expect(SpaceMapParser.parse([["Display Identifier": 7, "Spaces": []]]) == .unexpectedShape)
        #expect(SpaceMapParser.parse([["Display Identifier": laptop, "Spaces": [], "Current Space": 3]]) == .unexpectedShape)
    }

    @Test func oneBadEntryAmongGoodOnesIsSkippedAndCounted() throws {
        let spaces: [[String: Any]] = [
            space(5, uuid: ""),
            ["ManagedSpaceID": "five", "uuid": "", "type": 0],
            ["uuid": "", "type": 0],
            ["ManagedSpaceID": 7, "uuid": "", "type": "zero"],
            ["ManagedSpaceID": 8, "uuid": 12, "type": 0],
            space(9, uuid: ""),
        ]
        let (map, skipped) = try #require(parsed([display(laptop, current: 5, spaces)]))
        #expect(skipped == 4)
        #expect(map.displays[0].spaces.map(\.id) == [5, 9])
    }

    @Test func outputNeverContainsTitlesOrOtherKeys() throws {
        let (map, _) = try #require(parsed([display(laptop, current: 5, [space(5, uuid: "11111111-1111-1111-1111-111111111111", type: 4)])]))
        let text = String(describing: map) + map.summaryLines.joined()
        #expect(!text.contains("Fixture Title"))
        #expect(!text.contains("ignored"))
        #expect(map.summaryLines == ["display=AAAAAAAA current=5 spaces=5/fullscreen/11111111"])
    }

    @Test func summaryNamesMainAndMissingValues() throws {
        let (map, _) = try #require(parsed([display("Main", current: nil, [space(1, uuid: "")])]))
        #expect(map.summaryLines == ["display=main current=- spaces=1/desktop/-"])
    }
}

struct SpaceMapDiffTests {
    private let one = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let two = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    private func entry(_ id: UInt64, _ kind: SpaceKind = .desktop) -> SpaceEntry { SpaceEntry(id: id, uuid: nil, kind: kind) }
    private func map(_ displays: [DisplaySpaces]) -> SpaceMap { SpaceMap(mode: .perDisplay, displays: displays) }

    @Test func identicalMapsHaveNoDifference() {
        let m = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1)])])
        #expect(SpaceMapDiff(from: m, to: m).isEmpty)
    }

    @Test func spaceMovingBetweenDisplays() {
        let before = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1), entry(2)]),
                          DisplaySpaces(displayID: two, currentSpaceID: 3, spaces: [entry(3)])])
        let after = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1)]),
                         DisplaySpaces(displayID: two, currentSpaceID: 3, spaces: [entry(3), entry(2)])])
        let diff = SpaceMapDiff(from: before, to: after)
        #expect(diff.moved == [.init(spaceID: 2, fromDisplayID: one, toDisplayID: two)])
        #expect(diff.added.isEmpty && diff.removed.isEmpty && diff.currentChanged.isEmpty)
    }

    @Test func fullscreenSpaceAppearsThenSettlesOnAnotherDisplay() {
        let base = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1)]),
                        DisplaySpaces(displayID: two, currentSpaceID: 3, spaces: [entry(3)])])
        let appeared = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1), entry(9, .fullscreen)]),
                            DisplaySpaces(displayID: two, currentSpaceID: 3, spaces: [entry(3)])])
        let settled = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1)]),
                           DisplaySpaces(displayID: two, currentSpaceID: 3, spaces: [entry(3), entry(9, .fullscreen)])])
        #expect(SpaceMapDiff(from: base, to: appeared).added == [.init(spaceID: 9, displayID: one)])
        #expect(SpaceMapDiff(from: appeared, to: settled).moved == [.init(spaceID: 9, fromDisplayID: one, toDisplayID: two)])
        #expect(SpaceMapDiff(from: settled, to: base).removed == [.init(spaceID: 9, displayID: two)])
    }

    @Test func currentSpaceChangeOnly() {
        let before = map([DisplaySpaces(displayID: one, currentSpaceID: 1, spaces: [entry(1), entry(2)])])
        let after = map([DisplaySpaces(displayID: one, currentSpaceID: 2, spaces: [entry(1), entry(2)])])
        let diff = SpaceMapDiff(from: before, to: after)
        #expect(diff.currentChanged == [.init(displayID: one, from: 1, to: 2)])
        #expect(diff.added.isEmpty && diff.removed.isEmpty && diff.moved.isEmpty)
    }
}

struct SpaceSourceTraceTests {
    @Test func launchLinesForEveryState() {
        #expect(TraceEvent.spaceSource(state: .ready).message == "phase=spaceSource state=ready")
        #expect(TraceEvent.spaceSource(state: .disabled).message == "phase=spaceSource state=disabled")
        #expect(TraceEvent.spaceSource(state: .guardTripped).message == "phase=spaceSource state=guardTripped")
        #expect(TraceEvent.spaceSource(state: .unexpectedShape).message == "phase=spaceSource state=unexpectedShape")
        #expect(TraceEvent.spaceSource(state: .missingSymbols, missing: ["SLSCopySpacesForWindows"]).message ==
            "phase=spaceSource state=missingSymbols missing=SLSCopySpacesForWindows")
        #expect(TraceEvent.spaceSource(state: .ready).category == "launch")
    }
}
