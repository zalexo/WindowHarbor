import Foundation
import Testing
@testable import HarborCore

struct SpaceMetadataObservationTests {
    private let environment = Environment(displays: [Display(id: "fixture", name: "Fixture",
        frame: Frame(x: 0, y: 0, width: 1000, height: 800), visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))])
    private func root(_ monitors: [[String: Any]]) -> [String: Any] {
        ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": monitors]]]
    }
    private func write(_ root: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0).write(to: url)
    }

    @Test func aggregatesEveryMonitorAndTileWithoutTouchingSourceOrProfiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("spaces.plist")
        try write(root([
            ["Display Identifier": "fixture", "Spaces": [["type": 4, "pid": 11, "fs_wid": 101]]],
            ["Display Identifier": "other", "Spaces": [["type": 0]]],
            ["Display Identifier": "third", "Spaces": [
                ["type": 4, "TileLayoutManager": ["TileSpaces": [
                    ["pid": 12, "TileWindowID": 102, "name": "Invented ignored fixture text"],
                    ["pid": 12, "TileWindowID": 103]
                ]]],
                ["type": 4] // Incomplete record is explicit, not an invented window.
            ]]
        ]), to: url)
        let source = try Data(contentsOf: url)
        let profiles = folder.appendingPathComponent("profiles.json")
        let backup = folder.appendingPathComponent("profiles.json.backup")
        try Data("unchanged profile fixture".utf8).write(to: profiles)
        try Data("unchanged backup fixture".utf8).write(to: backup)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) ==
                .records(fullscreen: 3, displays: 3, incomplete: 1))
        #expect(try Data(contentsOf: url) == source)
        #expect(try String(contentsOf: profiles, encoding: .utf8) == "unchanged profile fixture")
        #expect(try String(contentsOf: backup, encoding: .utf8) == "unchanged backup fixture")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }

    @Test func absentInvalidUnsupportedAndEmptyInputsRemainDistinct() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) == .missing)
        try Data("not a plist".utf8).write(to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) == .invalidData)
        try write(["unknown": true], to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) == .unsupportedSchema)
        try write(root([]), to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) ==
                .records(fullscreen: 0, displays: 0, incomplete: 0))
    }

    @Test func monitorWithoutSpacesDoesNotDiscardOtherMonitorsOrPretendComplete() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try write(root([
            ["Display Identifier": "first", "Spaces": [["type": 4, "pid": 1, "fs_wid": 11]]],
            ["Display Identifier": "stored-without-spaces"],
            ["Display Identifier": "last", "Spaces": [["type": 4, "pid": 2, "fs_wid": 22]]]
        ]), to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) ==
                .records(fullscreen: 2, displays: 3, incomplete: 1))
        try write(root([["Display Identifier": "unknown", "Spaces": "wrong type"]]), to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) == .unsupportedSchema)
    }

    @Test func oversizedInputIsRejectedBeforeParsing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: 2 * 1024 * 1024 + 1).write(to: url)
        #expect(SpaceMetadataObservation.read(from: url, environment: environment) == .oversized)
    }
}
