import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// The restore rule and the stored evidence. A scripted source,
/// a stub registry, fake AX and temporary files. No real SkyLight, window or desktop is touched,
/// and nothing here moves a real window.
private let leftID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
private let rightID = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

private func displayEntry(_ id: String, current: Int, spaces: [Int]) -> [String: Any] {
    ["Display Identifier": id, "Current Space": ["ManagedSpaceID": current],
     "Spaces": spaces.map { ["ManagedSpaceID": $0, "uuid": "\($0)\($0)\($0)\($0)\($0)\($0)\($0)\($0)-0000-0000-0000-000000000000", "type": 0] as [String: Any] }]
}

/// Left display: desktops 1 (current) and 2. Right display: desktops 20 and 21.
private func twoDisplayMap(rightCurrent: Int = 20) -> [Any] {
    [displayEntry(leftID, current: 1, spaces: [1, 2]), displayEntry(rightID, current: rightCurrent, spaces: [20, 21])]
}

private func sharedMap() -> [Any] {
    [displayEntry("Main", current: 1, spaces: [1, 2, 20, 21])]
}

private final class Source: SpaceSource, @unchecked Sendable {
    var map: () -> [Any]? = { twoDisplayMap() }
    var windowSpaces: (UInt32) -> [UInt64]? = { _ in [1] }
    var missingSymbols: [String] { [] }
    func managedDisplaySpaces() -> [Any]? { map() }
    func spaces(ofWindow number: UInt32) -> [UInt64]? { windowSpaces(number) }
}

private final class Marker: SpaceReadMarkerStore, @unchecked Sendable {
    private let text = OSAllocatedUnfairLock<String?>(initialState: nil)
    func read() -> String? { text.withLock { $0 } }
    func write(_ value: String) -> Bool { text.withLock { $0 = value }; return true }
    func clear() { text.withLock { $0 = nil } }
}

private final class Registry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    var numbers: [UUID: UInt32] = [:]
    var linking = false
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map { $0.identity.sessionID }) }
    func scanningWindowCount() -> Int? { nil }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { [:] }
    func windowNumbers() -> [UUID: UInt32] { linking ? numbers : [:] }
    func enableWindowNumbers() { linking = true }
    var directWindowNumberAvailable: Bool? { true }
}

private final class Lines: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let statuses = OSAllocatedUnfairLock<[String]>(initialState: [])
    let settled = DispatchSemaphore(value: 0)
    func receive(_ event: TraceEvent) {
        state.withLock { $0.append("\(event.category) \(event.message)") }
        if event.message.contains("phase=result") && event.message.contains("outcome=") { settled.signal() }
    }
    func status(_ text: String) { statuses.withLock { $0.append(text) } }
    var all: [String] { state.withLock { $0 } }
    var allStatuses: [String] { statuses.withLock { $0 } }
    func containing(_ text: String) -> [String] { all.filter { $0.contains(text) } }
}

private enum Scenario {
    /// No source at all: today's behaviour.
    case noSource
    case source((Source) -> Void)
}

@MainActor
private final class Rig {
    let left = Display(id: leftID, name: "Left", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                       visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    let right = Display(id: rightID, name: "Right", frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                        visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: ProfileStore
    let env: Environment
    let engine: Engine
    let registry = Registry()
    let source: Source?
    let lines = Lines()
    let ax = FullscreenStubAX(pid: -920)
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
    let boot = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 500))
    let window: LiveWindow
    /// Where the window is saved: on the left display, at this normalized frame.
    let savedFrame = Frame(x: 0.1, y: 0.1, width: 0.3, height: 0.3)

    init(_ scenario: Scenario, saved: Bool = true, windowOnRight: Bool = true, fullscreen: Bool = false,
         storedEvidence: SpaceEvidence? = nil) throws {
        store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        env = Environment(displays: [left, right])
        let identity = WindowIdentity(sessionID: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!,
                                      bundleID: "example.fixture")
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(
            environment: env,
            placements: saved ? [Placement(window: identity, displayID: leftID, normalizedFrame: savedFrame,
                                           mode: .floating, space: storedEvidence)] : [])
        try store.save(database); try store.save(database)
        window = LiveWindow(element: ax.element, identity: identity, pid: -1, launchDate: nil)
        ax.fullscreen = fullscreen
        ax.frame = windowOnRight ? Frame(x: 1100, y: 100, width: 300, height: 200)
                                 : Frame(x: 100, y: 100, width: 300, height: 200)
        registry.windows = [window]
        registry.numbers = [identity.sessionID: 700]
        switch scenario {
        case .noSource: source = nil
        case .source(let configure):
            let made = Source()
            configure(made)
            source = made
        }
        let clock = self.clock, boot = self.boot, lines = self.lines
        engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                        trace: lines.receive, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                        scheduleFullscreen: { _, _, _ in },
                        scheduleWork: EngineDelays().schedule,
                        runningLaunches: { [] }, spaceSource: source, spaceMarkerStore: Marker(),
                        bootTime: { boot.withLock { $0 } })
        engine.onStatus = { lines.status($0) }
        if source != nil {
            let deadline = Date().addingTimeInterval(3)
            while engine.spaceAvailability == nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            engine.queue.sync {}
        }
    }

    /// The first settle of a launch never restores. A display change after it does: that is the
    /// moment the plan is about, so both happen here and the second one runs a restore pass.
    func settle() {
        engine.freeze()
        engine.settle(env)
        #expect(lines.settled.wait(timeout: .now() + 3) == .success)
        engine.queue.sync {}
        engine.freeze(topologyBreak: true)
        engine.settle(env)
        #expect(lines.settled.wait(timeout: .now() + 3) == .success)
        engine.queue.sync {}
    }

    /// One automatic capture past the cooldown. Waits for its own trace line.
    func capture(manual: Bool = false) {
        clock.withLock { $0 = $0.addingTimeInterval(20) }
        func finished() -> Int { lines.containing("outcome=").filter { !$0.contains("outcome=queued") }.count }
        let before = finished()
        engine.requestCapture(manual: manual, delay: 0)
        let deadline = Date().addingTimeInterval(3)
        while finished() <= before, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
    }

    func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.01); engine.queue.sync {} }
    }

    var storedProfile: Profile? { try? store.load().profiles[env.key] }

    var restorePasses: Int { lines.containing("phase=attempted").count }

    /// Statuses reach `onStatus` through the main queue; let it deliver them.
    func drainMain() async { try? await Task.sleep(nanoseconds: 200_000_000) }

    func finish() {
        engine.setPaused(true)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The window sits on the hidden desktop 21 of the right display; its row is saved on the left.
private let hiddenOnRight: (Source) -> Void = { $0.windowSpaces = { _ in [21] } }

@MainActor
struct SpaceRestoreRuleTests {
    @Test(.timeLimit(.minutes(1)))
    func aHiddenDesktopOfAnotherDisplayDefersTheWindowAndSaysSo() async throws {
        let rig = try Rig(.source(hiddenOnRight))
        defer { rig.finish() }
        rig.settle()
        await rig.drainMain()
        #expect(rig.ax.frameWrites == 0)
        #expect(rig.lines.containing("phase=deferred").count == 1)
        let line = try #require(rig.lines.containing("phase=deferred").first)
        #expect(line.contains("savedDisplay=AAAAAAAA") && line.contains("spaceDisplay=BBBBBBBB"))
        #expect(rig.lines.containing("phase=result").contains { $0.contains("deferred=1") })
        #expect(rig.lines.allStatuses.contains { $0.contains("1 window waits for its desktop") })
        // A row that is deferred is not learned over: the file still says "left".
        rig.capture()
        #expect(rig.storedProfile?.placements.first?.displayID == leftID)
        #expect(rig.storedProfile?.placements.first?.normalizedFrame == rig.savedFrame)
    }

    @Test(.timeLimit(.minutes(1)))
    func manualRestoreFollowsTheSameRuleAndReportsHowManyWait() async throws {
        let rig = try Rig(.source(hiddenOnRight))
        defer { rig.finish() }
        rig.settle()
        await rig.drainMain()
        rig.engine.restoreNow(rig.env)
        rig.engine.queue.sync {}
        rig.waitUntil { rig.restorePasses >= 2 }
        await rig.drainMain()
        #expect(rig.ax.frameWrites == 0)
        #expect(rig.lines.allStatuses.filter { $0.contains("1 window waits for its desktop") }.count >= 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeferredWindowIsRestoredOnceItsDesktopIsShown() throws {
        let rightCurrent = OSAllocatedUnfairLock(initialState: 20)
        let rig = try Rig(.source { source in
            source.windowSpaces = { _ in [21] }
            source.map = { twoDisplayMap(rightCurrent: rightCurrent.withLock { $0 }) }
        })
        defer { rig.finish() }
        rig.settle()
        #expect(rig.ax.frameWrites == 0)
        rightCurrent.withLock { $0 = 21 }
        rig.capture()
        rig.waitUntil { rig.ax.frameWrites > 0 }
        #expect(rig.ax.frameWrites > 0)
        // The window is now on the saved display.
        #expect(rig.engine.queue.sync { rig.ax.frame.x } < 1000)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeferredWindowDoesNotMakeCaptureRestoreAgainAndLearningReopens() throws {
        let rig = try Rig(.source(hiddenOnRight))
        defer { rig.finish() }
        rig.settle()
        let passes = rig.restorePasses
        #expect(passes == 1)
        for _ in 0..<4 { rig.capture() }
        // Captures past the cooldown never started another restore pass, and none was refused
        // because a pass was open: they reached the learning step.
        #expect(rig.restorePasses == passes)
        #expect(rig.lines.containing("outcome=skipped").allSatisfy { !$0.contains("reason=gateClosed") })
        #expect(rig.lines.containing("outcome=unchanged").count + rig.lines.containing("outcome=saved").count >= 4)
        #expect(rig.ax.frameWrites == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func storedEvidenceDoesNotChangeTheRestoreDecision() throws {
        let stored = SpaceEvidence(uuid: "99999999-0000-0000-0000-000000000000", kind: .desktop,
                                   displayID: leftID, ordinal: 1)
        let rig = try Rig(.source(hiddenOnRight), storedEvidence: stored)
        defer { rig.finish() }
        rig.settle()
        #expect(rig.ax.frameWrites == 0)
        #expect(rig.lines.containing("phase=deferred").count == 1)
    }

    /// Every case where the reading is missing, doubtful or outside the rule takes today's path:
    /// the frame is written and nothing is deferred.
    @Test(.timeLimit(.minutes(1)), arguments: [
        "noSource", "failedRead", "unstable", "shared", "unlinked", "shownDesktop",
        "hiddenOnSavedDisplay", "failedWindowCall", "windowOnTwoSpaces", "unknownSpaceID",
    ])
    func everyOtherCaseTakesTodaysPath(_ name: String) throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        var scenario: Scenario = .source(hiddenOnRight)
        var numbers = true
        switch name {
        case "noSource": scenario = .noSource
        case "failedRead": scenario = .source { $0.map = { nil } }
        case "unstable":
            scenario = .source { source in
                source.windowSpaces = { _ in [21] }
                source.map = { let n = reads.withLock { v -> Int in v += 1; return v }; return twoDisplayMap(rightCurrent: n % 2 == 0 ? 21 : 20) }
            }
        case "shared": scenario = .source { $0.map = { sharedMap() }; $0.windowSpaces = { _ in [21] } }
        case "unlinked": numbers = false
        case "shownDesktop": scenario = .source { $0.windowSpaces = { _ in [20] } }
        case "hiddenOnSavedDisplay": scenario = .source { $0.windowSpaces = { _ in [2] } }
        case "failedWindowCall": scenario = .source { $0.windowSpaces = { _ in nil } }
        case "windowOnTwoSpaces": scenario = .source { $0.windowSpaces = { _ in [20, 21] } }
        case "unknownSpaceID": scenario = .source { $0.windowSpaces = { _ in [999] } }
        default: Issue.record("unknown case \(name)")
        }
        let rig = try Rig(scenario)
        defer { rig.finish() }
        if !numbers { rig.registry.numbers = [:] }
        rig.settle()
        #expect(rig.ax.frameWrites > 0, "\(name)")
        #expect(rig.lines.containing("phase=deferred").isEmpty, "\(name)")
        #expect(!rig.lines.allStatuses.contains { $0.contains("wait for") || $0.contains("waits for") }, "\(name)")
    }

    @Test(.timeLimit(.minutes(1)))
    func aFullscreenWindowOnAHiddenDesktopTakesTheFullscreenPath() throws {
        let rig = try Rig(.source(hiddenOnRight), fullscreen: true)
        defer { rig.finish() }
        rig.settle()
        #expect(rig.lines.containing("phase=deferred").isEmpty)
        #expect(!rig.lines.allStatuses.contains { $0.contains("waits for") || $0.contains("wait for") })
    }

    // MARK: Stored evidence

    @Test(.timeLimit(.minutes(1)))
    func evidenceIsStoredWithTheFrameAndHoldsNoSessionNumbers() throws {
        let rig = try Rig(.source { $0.windowSpaces = { _ in [2] } }, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle()
        rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.first?.space != nil }
        let profile = try #require(rig.storedProfile)
        let space = try #require(profile.placements.first?.space)
        #expect(space.kind == .desktop && space.displayID == leftID && space.ordinal == 2)
        #expect(space.uuid == "22222222-0000-0000-0000-000000000000")
        let layout = try #require(profile.spaces)
        #expect(layout.bootTime == Date(timeIntervalSince1970: 500))
        #expect(layout.rows.map(\.displayID) == [leftID, rightID])
        #expect(layout.rows.first?.spaces.map(\.ordinal) == [1, 2])
        let text = try String(contentsOf: rig.store.url, encoding: .utf8)
        #expect(!text.contains("ManagedSpaceID") && !text.contains("windowNumber"))
        #expect(!text.lowercased().contains("title"))
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutASourceTheFileHasNoSpaceKeys() throws {
        let rig = try Rig(.noSource, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle(); rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.isEmpty == false }
        let text = try String(contentsOf: rig.store.url, encoding: .utf8)
        #expect(!text.contains("\"space\"") && !text.contains("\"spaces\"") && !text.contains("bootTime"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownReadingKeepsTheStoredEvidence() throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let rig = try Rig(.source { source in
            source.windowSpaces = { _ in [2] }
            source.map = { failing.withLock { $0 } ? nil : twoDisplayMap() }
        }, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle(); rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.first?.space != nil }
        let before = try #require(rig.storedProfile?.placements.first?.space)
        failing.withLock { $0 = true }
        // The window moves, so there is a real update to save; the reading is unknown.
        rig.ax.frame = Frame(x: 200, y: 200, width: 300, height: 200)
        rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.first?.normalizedFrame.x == 0.2 }
        let after = try #require(rig.storedProfile?.placements.first)
        #expect(after.normalizedFrame.x == 0.2)
        #expect(after.space == before)
        #expect(rig.storedProfile?.spaces != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func evidenceSurvivesARestartOfTheAppAndIsTrustedOnlyForTheSameBoot() throws {
        let rig = try Rig(.source { $0.windowSpaces = { _ in [2] } }, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle(); rig.capture()
        rig.waitUntil { rig.storedProfile?.spaces != nil }
        // A second engine on the same file stands for a restart of WindowHarbor.
        let loaded = try #require(rig.storedProfile)
        #expect(loaded.placements.first?.space?.ordinal == 2)
        let layout = try #require(loaded.spaces)
        #expect(layout.isTrusted(bootTime: Date(timeIntervalSince1970: 500)))
        #expect(layout.isTrusted(bootTime: Date(timeIntervalSince1970: 530)))
        #expect(!layout.isTrusted(bootTime: Date(timeIntervalSince1970: 500 + 3_600)))
        #expect(!layout.isTrusted(bootTime: nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func afterARestartOfTheMacOldEvidenceIsHistoryAndIsNotCarriedAsCurrent() throws {
        let readable = OSAllocatedUnfairLock(initialState: true)
        let rig = try Rig(.source { source in
            source.windowSpaces = { _ in readable.withLock { $0 } ? [2] : nil }
        }, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle(); rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.first?.space != nil }
        // The Mac restarts; the new desktop map is read, but the window's own Space is not.
        rig.boot.withLock { $0 = Date(timeIntervalSince1970: 90_000) }
        readable.withLock { $0 = false }
        rig.capture()
        rig.waitUntil { rig.storedProfile?.spaces?.bootTime == Date(timeIntervalSince1970: 90_000) }
        let profile = try #require(rig.storedProfile)
        #expect(profile.spaces?.bootTime == Date(timeIntervalSince1970: 90_000))
        #expect(profile.placements.first?.space == nil)
        #expect(rig.lines.containing("phase=bootChanged storedUUIDs=").count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnstableReadStoresNoEvidence() throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let rig = try Rig(.source { source in
            source.windowSpaces = { _ in [2] }
            source.map = { let n = reads.withLock { v -> Int in v += 1; return v }; return twoDisplayMap(rightCurrent: n % 2 == 0 ? 21 : 20) }
        }, saved: false, windowOnRight: false)
        defer { rig.finish() }
        rig.settle(); rig.capture()
        rig.waitUntil { rig.storedProfile?.placements.isEmpty == false }
        let profile = try #require(rig.storedProfile)
        #expect(profile.placements.first?.space == nil)
        #expect(profile.spaces == nil)
    }
}
