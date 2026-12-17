import Foundation
import Testing
@testable import HarborCore

struct SavedSetupSummaryTests {
    private func display(_ id: String, name: String, x: Double = 0, width: Double = 2560, height: Double = 1440,
                         builtIn: Bool = false) -> Display {
        let frame = Frame(x: x, y: 0, width: width, height: height)
        return Display(id: id, name: name, builtIn: builtIn, frame: frame, visibleFrame: frame)
    }

    private func row(_ display: String, changed: Double) -> Placement {
        Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.app", accessibilityID: "private-id"),
                  displayID: display, normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .floating,
                  updatedAt: Date(timeIntervalSince1970: changed))
    }

    @Test func namesFallBackToSizeAndBuiltInDisplayComesFirst() {
        let laptop = display("L", name: "Built-in Retina Display", x: 0, width: 1512, height: 982, builtIn: true)
        let left = display("A", name: "  G32qc-30 ", x: -2560)
        let right = display("B", name: "VX3218C-QHD", x: 1512)
        let unnamed = display("U", name: "  ", width: 1920, height: 1080)
        #expect(SavedSetupSummary.label(for: left) == "G32qc-30")
        #expect(SavedSetupSummary.label(for: unnamed) == "1920×1080")

        var database = ProfileDatabase()
        let desk = Environment(displays: [right, laptop, left])
        database.profiles[desk.key] = Profile(environment: desk, placements: [row("A", changed: 100), row("B", changed: 300)])
        let alone = Environment(displays: [laptop])
        database.profiles[alone.key] = Profile(environment: alone, placements: [row("L", changed: 200)])
        let other = Environment(displays: [unnamed])
        database.profiles[other.key] = Profile(environment: other)

        let summaries = SavedSetupSummary.summaries(from: database)
        #expect(summaries.map(\.title) == ["1920×1080", "Built-in Retina Display",
                                          "Built-in Retina Display + G32qc-30 + VX3218C-QHD"])
        #expect(summaries.map(\.savedWindows) == [0, 1, 2])
        #expect(summaries.map(\.environmentKey) == [other.key, alone.key, desk.key])
        #expect(summaries[0].lastChange == nil)
        #expect(summaries[2].lastChange == Date(timeIntervalSince1970: 300))
    }

    @Test func summaryCarriesNoWindowIdentityOrIdentifier() {
        let screen = display("A", name: "Fixture")
        let env = Environment(displays: [screen])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [row("A", changed: 1)])
        let described = String(describing: SavedSetupSummary.summaries(from: database))
        #expect(!described.contains("private-id"))
        #expect(!described.contains("example.app"))
        #expect(SavedSetupSummary.summaries(from: ProfileDatabase()).isEmpty)
    }
}
