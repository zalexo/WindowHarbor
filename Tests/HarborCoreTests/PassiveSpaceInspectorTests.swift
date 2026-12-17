import Foundation
import Testing
@testable import HarborCore

// Authored synthetic fixtures, not a dump of a workstation or Spaces preferences.
// UUIDs are repeated-digit placeholders; display labels, PIDs, IDs and geometry are invented.
struct PassiveSpaceInspectorTests {
    private let laptopID = "11111111-1111-4111-8111-111111111111"
    private let leftExternalID = "22222222-2222-4222-8222-222222222222"
    private let rightExternalID = "33333333-3333-4333-8333-333333333333"

    private var threeDisplayEnvironment: Environment {
        Environment(displays: [
            Display(
                id: laptopID,
                name: "Fixture Internal",
                builtIn: true,
                frame: Frame(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: Frame(x: 0, y: 30, width: 1440, height: 870)
            ),
            Display(
                id: leftExternalID,
                name: "Fixture Left",
                builtIn: false,
                frame: Frame(x: -480, y: -1080, width: 1920, height: 1080),
                visibleFrame: Frame(x: -480, y: -1050, width: 1920, height: 1050)
            ),
            Display(
                id: rightExternalID,
                name: "Fixture Right",
                builtIn: false,
                frame: Frame(x: 1440, y: -1080, width: 1920, height: 1080),
                visibleFrame: Frame(x: 1440, y: -1050, width: 1920, height: 1050)
            )
        ])
    }

    @Test func testParsesFullscreenTilesAndResolvesDisplaysWithoutReadingTitles() {
        let samplePlist: [String: Any] = [
            "SpacesDisplayConfiguration": [
                "Management Data": [
                    "Monitors": [
                        [
                            "Display Identifier": "Main",
                            "Spaces": [
                                [
                                    "ManagedSpaceID": 1,
                                    "type": 0,
                                    "uuid": ""
                                ],
                                [
                                    "ManagedSpaceID": 12,
                                    "type": 4,
                                    "uuid": "44444444-4444-4444-8444-444444444444",
                                    "pid": 1001,
                                    "fs_wid": 201
                                ]
                            ]
                        ],
                        [
                            "Display Identifier": leftExternalID,
                            "Spaces": [
                                [
                                    "ManagedSpaceID": 10,
                                    "type": 0,
                                    "uuid": "55555555-5555-4555-8555-555555555555"
                                ],
                                [
                                    "ManagedSpaceID": 11,
                                    "type": 4,
                                    "uuid": "66666666-6666-4666-8666-666666666666",
                                    "pid": 2002,
                                    "fs_wid": 202,
                                    "TileLayoutManager": [
                                        "Layout Rect": [
                                            "X": -480,
                                            "Y": -1080,
                                            "Width": 1920,
                                            "Height": 1080
                                        ],
                                        "TileSpaces": [
                                            [
                                                "pid": 2002,
                                                "TileWindowID": 202,
                                                "fromSpace": "77777777-7777-4777-8777-777777777777",
                                                "name": "Sensitive Window Title Ignored",
                                                "TileRect": [
                                                    "X": -480,
                                                    "Y": -1080,
                                                    "Width": 1920,
                                                    "Height": 1080
                                                ],
                                                "SizeConstraints": [
                                                    "Preferred": [
                                                        "Width": 1200,
                                                        "Height": 900
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let bundleByPID: [Int32: String] = [
            1001: "example.fixture.editor",
            2002: "example.fixture.browser"
        ]

        let result = PassiveSpaceInspector.parseMetadata(
            from: samplePlist,
            environment: threeDisplayEnvironment,
            bundleIDByPID: bundleByPID
        )
        guard case .unverifiedMetadata(let tiles, let incomplete) = result else {
            Issue.record("Recognized metadata must remain explicitly unverified"); return
        }
        #expect(incomplete == 0)
        #expect(tiles.count == 2)

        let editorTile = tiles.first { $0.bundleID == "example.fixture.editor" }
        #expect(editorTile?.displayID == laptopID)
        #expect(editorTile?.tileWindowID == 201)

        let browserTile = tiles.first { $0.bundleID == "example.fixture.browser" }
        #expect(browserTile?.displayID == leftExternalID)
        #expect(browserTile?.tileWindowID == 202)
        #expect(browserTile?.spaceUUID == "66666666-6666-4666-8666-666666666666")
        #expect(browserTile?.fromSpaceUUID == "77777777-7777-4777-8777-777777777777")
        #expect(browserTile?.preferredSize == Frame(x: 0, y: 0, width: 1200, height: 900))
    }

    @Test func testSameAppSplitViewRemainsTwoMetadataTilesWithoutInventedWindowIdentity() {
        let tiles: [[String: Any]] = [101, 102].map {
            ["pid": 123, "TileWindowID": $0,
             "TileRect": ["X": 0, "Y": 0, "Width": 500, "Height": 600]]
        }
        let root: [String: Any] = ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": [
            ["Display Identifier": laptopID, "Spaces": [
                ["type": 4, "uuid": "synthetic-space", "TileLayoutManager": ["TileSpaces": tiles]]
            ]]
        ]]]]
        let result = PassiveSpaceInspector.parseMetadata(
            from: root, environment: threeDisplayEnvironment, bundleIDByPID: [123: "example.app"])
        guard case .unverifiedMetadata(let parsed, let incomplete) = result else {
            Issue.record("Recognized metadata must remain explicitly unverified"); return
        }
        #expect(incomplete == 0)
        #expect(parsed.count == 2)
        #expect(Set(parsed.map(\.tileWindowID)) == [101, 102])
        #expect(Set(parsed.map(\.spaceUUID)) == ["synthetic-space"])
        #expect(parsed.allSatisfy { $0.bundleID == "example.app" && $0.displayID == laptopID })
    }
    @Test func unsupportedInputIsNotReportedAsAnEmptyInventory() {
        let unsupported: [[String: Any]] = [[:], ["SpacesDisplayConfiguration": [:]],
            ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": "unknown"]]],
            ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": [["Spaces": []]]]]]]
        for root in unsupported {
            #expect(PassiveSpaceInspector.parseMetadata(from: root, environment: threeDisplayEnvironment,
                                                       bundleIDByPID: [:]) == .unsupportedSchema)
        }
        let empty: [String: Any] = ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": []]]]
        #expect(PassiveSpaceInspector.parseMetadata(from: empty, environment: threeDisplayEnvironment,
                                                   bundleIDByPID: [:]) == .unverifiedMetadata(tiles: [], incompleteEntries: 0))
    }

    @Test func incompleteTilesAreExplicitAndNeverGainAWindowIdentity() {
        let root: [String: Any] = ["SpacesDisplayConfiguration": ["Management Data": ["Monitors": [
            ["Display Identifier": laptopID, "Spaces": [
                ["type": 4, "uuid": "synthetic-space"],
                ["type": 4, "uuid": "synthetic-space", "TileLayoutManager": ["TileSpaces": [["pid": 42]]]]
            ]]
        ]]]]
        #expect(PassiveSpaceInspector.parseMetadata(from: root, environment: threeDisplayEnvironment,
                                                   bundleIDByPID: [42: "example.fixture"]) ==
                .unverifiedMetadata(tiles: [], incompleteEntries: 2))
    }

}
