import AppKit
import ApplicationServices
import HarborCore
import Testing
@testable import WindowHarbor

@MainActor
struct SavedSetupsPanelTests {
    private let setups = [
        SavedSetupSummary(environmentKey: "laptop", displayLabels: ["Built-in Retina Display"],
                          savedWindows: 6, lastChange: Date(timeIntervalSince1970: 1_000_000)),
        SavedSetupSummary(environmentKey: "airplay", displayLabels: ["(AirPlay) (1)", "(AirPlay) (2)"],
                          savedWindows: 0),
        SavedSetupSummary(environmentKey: "desk",
                          displayLabels: ["Built-in Retina Display", "G32qc-30", "VX3218C-QHD"],
                          savedWindows: 20, lastChange: Date(timeIntervalSince1970: 2_000_000))
    ]

    private func fields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { fields(in: $0) }
    }

    private func value(_ id: String, in panel: NSWindow) throws -> String {
        let content = try #require(panel.contentView)
        return try #require(fields(in: content).first { $0.identifier?.rawValue == id }).stringValue
    }

    private func make(_ setups: [SavedSetupSummary], current: String?, target: NSObject) -> NSPanel {
        _ = NSApplication.shared
        return SavedSetupsPanel.make(setups: setups, currentKey: current, target: target,
                                     close: #selector(NSObject.description))
    }

    @Test func tableListsEverySetupAndMarksOnlyTheConnectedOne() throws {
        let target = NSObject()
        let panel = make(setups, current: "desk", target: target)
        defer { panel.close() }
        #expect(try value("setups.headline", in: panel)
            == "3 saved display setups · the connected displays are saved with 20 windows")
        #expect(try value("setups.title.0", in: panel) == "Built-in Retina Display")
        #expect(try value("setups.title.2", in: panel) == "Built-in Retina Display + G32qc-30 + VX3218C-QHD")
        #expect(try value("setups.windows.0", in: panel) == "6")
        #expect(try value("setups.windows.1", in: panel) == "0")
        #expect(try value("setups.changed.1", in: panel) == "—")
        // English text and digits whatever the system language is.
        let changed = try value("setups.changed.2", in: panel)
        #expect(changed.contains(" Jan 1970, ") && changed.allSatisfy(\.isASCII))
        #expect(try (0..<3).map { try value("setups.current.\($0)", in: panel) } == ["", "", "✓"])
        let content = try #require(panel.contentView)
        #expect(content.bounds.width == SavedSetupsPanel.width)
        for field in fields(in: content) {
            let frame = field.convert(field.bounds, to: content)
            #expect(frame.minX >= 20 && frame.maxX <= content.bounds.maxX - 20)
            #expect(frame.minY >= 20 && frame.maxY <= content.bounds.maxY - 20)
        }
    }

    @Test func refreshFollowsTheConnectedSetupAndKeepsTheTopLeftCorner() throws {
        let target = NSObject()
        let panel = make(setups, current: "laptop", target: target)
        defer { panel.close() }
        #expect(try (0..<3).map { try value("setups.current.\($0)", in: panel) } == ["✓", "", ""])
        panel.setFrameOrigin(NSPoint(x: 120, y: 240))
        let corner = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        SavedSetupsPanel.update(panel, setups: Array(setups.prefix(1)), currentKey: "unknown", target: target,
                                close: #selector(NSObject.description))
        #expect(try value("setups.headline", in: panel)
            == "1 saved display setup · the connected displays are not saved yet")
        #expect(try value("setups.current.0", in: panel) == "")
        #expect(NSPoint(x: panel.frame.minX, y: panel.frame.maxY) == corner)
    }

    @Test func emptyDatabaseAndLongNamesStayReadable() throws {
        let target = NSObject()
        let empty = make([], current: "anything", target: target)
        defer { empty.close() }
        #expect(try value("setups.empty", in: empty) == "No saved setups yet.")
        #expect(try value("setups.headline", in: empty)
            == "0 saved display setups · the connected displays are not saved yet")
        let long = SavedSetupSummary(environmentKey: "long",
                                     displayLabels: Array(repeating: "Extremely Long External Display Name", count: 5),
                                     savedWindows: 1, lastChange: nil)
        let short = make([setups[0]], current: nil, target: target)
        let wrapped = make([long], current: nil, target: target)
        defer { short.close(); wrapped.close() }
        #expect(try value("setups.headline", in: short) == "1 saved display setup")
        #expect(try #require(wrapped.contentView).bounds.width == SavedSetupsPanel.width)
        #expect(try #require(wrapped.contentView).bounds.height > #require(short.contentView).bounds.height)
    }
}

@MainActor
private final class SetupsProbe {
    var values: [[SavedSetupSummary]] = []
    private var waiting: CheckedContinuation<Void, Never>?
    func receive(_ value: [SavedSetupSummary]) {
        #expect(Thread.isMainThread)
        values.append(value)
        let next = waiting
        waiting = nil
        next?.resume()
    }
    func next() async { await withCheckedContinuation { waiting = $0 } }
}

@MainActor
struct SavedSetupsNotificationTests {
    @Test(.timeLimit(.minutes(1)))
    func loadedAndSavedDatabasesArePublishedOnMain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let area = Frame(x: 0, y: 0, width: 1000, height: 800)
        let env = Environment(displays: [Display(id: "fixture", name: "Fixture", frame: area, visibleFrame: area)])
        let stale = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture"),
                              displayID: "fixture", normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                              mode: .floating)
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [stale])
        try store.save(database)
        let registry = FullscreenStubRegistry(), ax = FullscreenStubAX()
        ax.fullscreen = false
        registry.windows = [LiveWindow(element: AXUIElementCreateApplication(pid_t(-400)),
                                       identity: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture"),
                                       pid: -1, launchDate: nil)]
        var clock = Date(timeIntervalSince1970: 1_000)
        let probe = SetupsProbe()
        // An empty process list keeps the stale row, so the saved count is exactly two.
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: { _ in }, now: { clock }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule, runningLaunches: { [] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
        engine.onSavedSetupsChanged = probe.receive
        await probe.next()
        #expect(probe.values == [[SavedSetupSummary(environmentKey: env.key, displayLabels: ["Fixture"],
                                                    savedWindows: 1, lastChange: stale.updatedAt)]])
        engine.freeze()
        engine.settle(env)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        engine.queue.sync { clock = clock.addingTimeInterval(10) }
        engine.requestCapture(manual: false, delay: 0)
        await probe.next()
        #expect(probe.values.count == 2)
        #expect(probe.values.last?.map(\.savedWindows) == [2])
        #expect(probe.values.last?.map(\.title) == ["Fixture"])
    }
}
