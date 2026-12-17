import Foundation
import Testing
@testable import HarborCore

/// What a profile may keep of a desktop. Hand-written, invented numbers.
struct SpaceEvidenceTests {
    private let left = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let right = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
    private let window = WindowIdentity(sessionID: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!,
                                        bundleID: "example.fixture")
    private let display = Display(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", name: "Left",
                                  frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                  visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))

    private var environment: Environment { Environment(displays: [display]) }

    private func evidence(_ uuid: String? = "22222222-0000-0000-0000-000000000000", ordinal: Int? = 2) -> SpaceEvidence {
        SpaceEvidence(uuid: uuid, kind: .desktop, displayID: left, ordinal: ordinal)
    }

    private func reading(space: SpaceEvidence?, x: Double = 100) -> PlacementReading {
        PlacementReading(window: window, axFullScreen: false, displayID: display.id,
                         frame: Frame(x: x, y: 100, width: 300, height: 200),
                         visibleFrame: display.visibleFrame, space: space)
    }

    private func encoded(_ database: ProfileDatabase) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(database), as: UTF8.self)
    }

    // MARK: Format

    @Test func aProfileWithoutTheNewKeysDecodesAndEncodesBackWithoutThem() throws {
        var database = ProfileDatabase()
        database.profiles[environment.key] = Profile(environment: environment, placements: [
            Placement(window: window, displayID: display.id,
                      normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.3, height: 0.3), mode: .floating,
                      updatedAt: Date(timeIntervalSince1970: 10))])
        let text = try encoded(database)
        #expect(!text.contains("\"space\"") && !text.contains("\"spaces\"") && !text.contains("bootTime"))
        let decoded = try JSONDecoder().decode(ProfileDatabase.self, from: Data(text.utf8))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.profiles[environment.key]?.placements.first?.space == nil)
        #expect(decoded.profiles[environment.key]?.spaces == nil)
        #expect(try encoded(decoded) == text)
    }

    @Test func evidenceRoundTripsAndKeepsSchemaVersionOne() throws {
        var database = ProfileDatabase()
        let layout = SpaceLayout(rows: [.init(displayID: left, spaces: [evidence(nil, ordinal: 1), evidence()])],
                                 bootTime: Date(timeIntervalSince1970: 500))
        database.profiles[environment.key] = Profile(environment: environment, placements: [
            Placement(window: window, displayID: display.id,
                      normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.3, height: 0.3), mode: .floating,
                      updatedAt: Date(timeIntervalSince1970: 10), space: evidence())], spaces: layout)
        let text = try encoded(database)
        #expect(text.contains("\"schemaVersion\" : 1"))
        let decoded = try JSONDecoder().decode(ProfileDatabase.self, from: Data(text.utf8))
        #expect(decoded.profiles[environment.key]?.placements.first?.space == evidence())
        #expect(decoded.profiles[environment.key]?.spaces == layout)
    }

    // MARK: Layout

    private var map: SpaceMap {
        SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: left, currentSpaceID: 1, spaces: [
                SpaceEntry(id: 1, uuid: nil, kind: .desktop),
                SpaceEntry(id: 3, uuid: "33333333-0000-0000-0000-000000000000", kind: .fullscreen),
                SpaceEntry(id: 2, uuid: "22222222-0000-0000-0000-000000000000", kind: .desktop)]),
            DisplaySpaces(displayID: right, currentSpaceID: 20, spaces: [
                SpaceEntry(id: 20, uuid: "44444444-0000-0000-0000-000000000000", kind: .desktop)]),
            DisplaySpaces(displayID: nil, currentSpaceID: 9, spaces: [SpaceEntry(id: 9, uuid: nil, kind: .desktop)]),
        ])
    }

    @Test func theLayoutHoldsDesktopsOnlyWithOrdinalsAndNoSessionIds() throws {
        let layout = SpaceLayout(map: map, bootTime: Date(timeIntervalSince1970: 500))
        #expect(layout.rows.map(\.displayID) == [left, right])
        #expect(layout.rows[0].spaces.map(\.ordinal) == [1, 2])
        #expect(layout.rows[0].spaces.map(\.uuid) == [nil, "22222222-0000-0000-0000-000000000000"])
        #expect(layout.rows[0].spaces.allSatisfy { $0.kind == .desktop })
        let text = String(decoding: try JSONEncoder().encode(layout), as: UTF8.self)
        #expect(!text.contains("ManagedSpaceID") && !text.contains("33333333"))
    }

    @Test func aWindowReadingCarriesEvidenceWithItsOrdinalAndNoOrdinalForFullscreen() {
        let desktop = WindowSpaceResolution.reading(spaceIDs: [2], in: map)
        #expect(desktop.evidence == evidence())
        let fullscreen = WindowSpaceResolution.reading(spaceIDs: [3], in: map)
        #expect(fullscreen.evidence == SpaceEvidence(uuid: "33333333-0000-0000-0000-000000000000",
                                                     kind: .fullscreen, displayID: left, ordinal: nil))
        #expect(WindowSpaceResolution.reading(spaceIDs: [1, 20], in: map).evidence == nil)
        #expect(WindowSpaceResolution.reading(spaceIDs: [999], in: map).evidence == nil)
    }

    @Test func evidenceIsTrustedOnlyWhileTheBootTimeMatches() {
        let layout = SpaceLayout(rows: [], bootTime: Date(timeIntervalSince1970: 500))
        #expect(layout.isTrusted(bootTime: Date(timeIntervalSince1970: 500)))
        #expect(layout.isTrusted(bootTime: Date(timeIntervalSince1970: 540)))
        #expect(!layout.isTrusted(bootTime: Date(timeIntervalSince1970: 700)))
        #expect(!layout.isTrusted(bootTime: nil))
    }

    @Test func aSmallClockStepKeepsTheStoredBootTimeSoTheFileIsNotRewritten() {
        let stored = SpaceLayout(rows: [.init(displayID: left, spaces: [evidence()])], bootTime: Date(timeIntervalSince1970: 500))
        let fresh = SpaceLayout(rows: stored.rows, bootTime: Date(timeIntervalSince1970: 520))
        #expect(stored.updated(with: fresh) == stored)
        let restarted = SpaceLayout(rows: stored.rows, bootTime: Date(timeIntervalSince1970: 90_000))
        #expect(stored.updated(with: restarted) == restarted)
    }

    @Test func afterARestartTheOverlapCountsUuidsThatReturned() {
        let old = SpaceLayout(rows: [.init(displayID: left, spaces: [evidence("A"), evidence("B"), evidence(nil)])],
                              bootTime: Date(timeIntervalSince1970: 1))
        let new = SpaceLayout(rows: [.init(displayID: left, spaces: [evidence("B"), evidence("C")])],
                              bootTime: Date(timeIntervalSince1970: 90_000))
        let overlap = old.uuidOverlap(with: new)
        #expect(overlap.stored == 2 && overlap.stillPresent == 1)
    }

    // MARK: Learning

    @Test func theFrameAndTheEvidenceAreWrittenTogether() {
        let updates = PlacementLearning.updates(from: [reading(space: evidence())], saved: [])
        #expect(updates.count == 1 && updates[0].space == evidence())
    }

    @Test func anUnknownReadingKeepsStoredEvidenceAndNeverClearsIt() {
        var profile = Profile(environment: environment)
        profile.merge(PlacementLearning.updates(from: [reading(space: evidence())], saved: []))
        let updates = PlacementLearning.updates(from: [reading(space: nil, x: 200)], saved: profile.placements)
        #expect(updates.count == 1 && updates[0].space == evidence())
        profile.merge(updates)
        #expect(profile.placements[0].space == evidence())
        #expect(profile.placements[0].normalizedFrame.x == 0.2)
    }

    @Test func anEvidenceOnlyChangeIsOneUpdate() {
        var profile = Profile(environment: environment)
        profile.merge(PlacementLearning.updates(from: [reading(space: evidence())], saved: []))
        let moved = PlacementLearning.updates(from: [reading(space: evidence("99999999-0000-0000-0000-000000000000", ordinal: 3))],
                                              saved: profile.placements)
        #expect(moved.count == 1)
        profile.merge(moved)
        #expect(profile.placements.count == 1)
        #expect(profile.placements[0].space?.ordinal == 3)
        // The same reading again changes nothing.
        let before = profile.placements
        profile.merge(PlacementLearning.updates(from: [reading(space: evidence("99999999-0000-0000-0000-000000000000", ordinal: 3))],
                                                saved: profile.placements))
        #expect(profile.placements == before)
    }

    @Test func afterARestartAnUnknownReadingDoesNotCarryTheOldEvidenceForward() {
        var profile = Profile(environment: environment)
        profile.merge(PlacementLearning.updates(from: [reading(space: evidence())], saved: []))
        let updates = PlacementLearning.updates(from: [reading(space: nil, x: 200)], saved: profile.placements,
                                                keepStoredSpace: false)
        #expect(updates.count == 1 && updates[0].space == nil)
    }
}
