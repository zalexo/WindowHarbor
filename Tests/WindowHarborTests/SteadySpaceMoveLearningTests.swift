import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// A fullscreen Space moved by the user before the first window reading of a scope (seen on the
/// Mac on 16 November 2026: the move came while WindowHarbor waited for Accessibility). A scripted
/// Space source, a stub registry, fake AX and temporary files. No real window or desktop is touched.
private let laptopID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
private let externalID = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
private let fullscreenUUID = "F0F0F0F0-0000-0000-0000-000000000000"

private final class MovableSource: SpaceSource, @unchecked Sendable {
    /// Display that owns fullscreen Space 30. Any thread.
    let owner = OSAllocatedUnfairLock(initialState: laptopID)
    var missingSymbols: [String] { [] }
    func managedDisplaySpaces() -> [Any]? {
        let owner = owner.withLock { $0 }
        func display(_ id: String, desktop: Int) -> [String: Any] {
            var spaces: [[String: Any]] = [["ManagedSpaceID": desktop, "uuid": "D\(desktop)D\(desktop)D\(desktop)D\(desktop)-0000-0000-0000-000000000000", "type": 0]]
            if owner == id { spaces.append(["ManagedSpaceID": 30, "uuid": fullscreenUUID, "type": 4]) }
            return ["Display Identifier": id, "Current Space": ["ManagedSpaceID": owner == id ? 30 : desktop], "Spaces": spaces]
        }
        return [display(laptopID, desktop: 1), display(externalID, desktop: 2)]
    }
    func spaces(ofWindow number: UInt32) -> [UInt64]? { [30] }
}

private final class MemoryMarker: SpaceReadMarkerStore, @unchecked Sendable {
    private let text = OSAllocatedUnfairLock<String?>(initialState: nil)
    func read() -> String? { text.withLock { $0 } }
    func write(_ value: String) -> Bool { text.withLock { $0 = value }; return true }
    func clear() { text.withLock { $0 = nil } }
}

private final class OneWindowRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    var numbers: [UUID: UInt32] = [:]
    var linkingEnabled = false
    func enableHiddenDiscovery() -> Bool { false }
    func discoverHiddenWindows(wanted: [Int32: Set<UInt32>], force: Bool) -> HiddenDiscoveryOutcome { HiddenDiscoveryOutcome() }
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map { $0.identity.sessionID }) }
    func scanningWindowCount() -> Int? { nil }
    func windowNumbers() -> [UUID: UInt32] { linkingEnabled ? numbers : [:] }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { [:] }
    func windowLinkSummary() -> WindowLinkSummary { WindowLinkSummary() }
    func enableWindowNumbers() { linkingEnabled = true }
    var directWindowNumberAvailable: Bool? { true }
}

private final class Signals: @unchecked Sendable {
    private let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
    let saved = DispatchSemaphore(value: 0), unchanged = DispatchSemaphore(value: 0)
    let settled = DispatchSemaphore(value: 0)
    func receive(_ event: TraceEvent) {
        let text = event.message
        messages.withLock { $0.append(text) }
        if text.contains("outcome=saved") { saved.signal() }
        if text.contains("outcome=unchanged") { unchanged.signal() }
        if text.contains("phase=result") && text.contains("outcome=") { settled.signal() }
    }
    func lines(containing text: String) -> [String] { messages.withLock { $0.filter { $0.contains(text) } } }
}

@MainActor
struct SteadySpaceMoveLearningTests {
    private let laptop = Display(id: laptopID, name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: externalID, name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))

    fileprivate final class Rig {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: ProfileStore
        let env: Environment
        let source = MovableSource()
        let registry = OneWindowRegistry()
        let ax = FullscreenStubAX(pid: -930)
        let signals = Signals()
        let identity = WindowIdentity(sessionID: UUID(), bundleID: "example.fullscreen")
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
        var engine: Engine!

        init(displays: [Display], savedOn display: Display, mode: WindowMode = .nativeFullScreen,
             spaceOn spaceDisplay: Display? = nil) throws {
            env = Environment(displays: displays)
            store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
            var database = ProfileDatabase()
            let saved = Placement(window: identity, displayID: display.id,
                                  normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: mode)
            database.profiles[env.key] = Profile(environment: env, placements: [saved])
            try store.save(database); try store.save(database)
            if let spaceDisplay { source.owner.withLock { $0 = spaceDisplay.id } }
            ax.fullscreen = mode == .nativeFullScreen
            ax.frame = display.frame
            registry.windows = [LiveWindow(element: ax.element, identity: identity, pid: -1, launchDate: nil)]
            registry.numbers = [identity.sessionID: 77]
            let clock = self.clock
            engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: signals.receive, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] }, spaceSource: source, spaceMarkerStore: MemoryMarker())
            let deadline = Date().addingTimeInterval(3)
            while engine.spaceAvailability == nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            engine.queue.sync {}
        }

        func settle() {
            engine.freeze()
            engine.settle(env)
            #expect(signals.settled.wait(timeout: .now() + 3) == .success)
            engine.queue.sync {}
        }

        /// macOS moves Space 30 with its window, as a drag in Mission Control does.
        func moveSpace(to display: Display) {
            source.owner.withLock { $0 = display.id }
            engine.queue.sync { ax.frame = display.frame }
        }

        /// One automatic capture after the cooldown; true when it wrote the profile.
        func capture() -> Bool {
            clock.withLock { $0 = $0.addingTimeInterval(10) }
            engine.requestCapture(manual: false, delay: 0)
            var wrote: Bool?
            let deadline = Date().addingTimeInterval(3)
            while wrote == nil, Date() < deadline {
                if signals.saved.wait(timeout: .now() + 0.02) == .success { wrote = true }
                else if signals.unchanged.wait(timeout: .now() + 0.02) == .success { wrote = false }
            }
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            #expect(wrote != nil)
            return wrote ?? false
        }

        var row: Placement? { try? store.load().profiles[env.key]?.placements.first }

        func finish() {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test func aSpaceMovedBeforeTheFirstWindowReadingOfAScopeIsLearned() throws {
        // The launch is over: the window was read, then the displays changed once. The Space
        // moves before the first window reading of the new scope; only the map saw it.
        let rig = try Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.settle()
        _ = rig.capture()
        rig.engine.noteDisplayEvent()
        rig.settle()
        rig.moveSpace(to: external)
        #expect(rig.capture())
        #expect(rig.row?.displayID == externalID)
        #expect(rig.row?.space?.uuid == fullscreenUUID)
        #expect(rig.signals.lines(containing: "phase=spaceMoved").allSatisfy { $0.contains("steady=true") })
        #expect(rig.signals.lines(containing: "phase=learnedDisplayFromSpaceMove").count == 1)
    }

    @Test func aSpaceMovedAcrossADisplayEventIsNotLearned() throws {
        let rig = try Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.settle()
        rig.engine.noteDisplayEvent()
        rig.moveSpace(to: external)
        _ = rig.capture()
        #expect(rig.row?.displayID == laptopID)
        #expect(rig.signals.lines(containing: "phase=spaceMoved").allSatisfy { $0.contains("steady=false") })
        #expect(rig.signals.lines(containing: "phase=learnedDisplay").isEmpty)
    }

    @Test func atLaunchTheWindowIsTakenWhereItStands() throws {
        // Moved while WindowHarbor was not running: at launch the screen is the layout.
        let rig = try Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.moveSpace(to: external)
        rig.settle()
        #expect(rig.capture())
        #expect(rig.row?.displayID == externalID)
        #expect(rig.signals.lines(containing: "phase=learnedDisplayAtLaunch").count == 1)
    }

    @Test func afterADisplayEventTheFirstReadingNoLongerReplacesTheSavedDisplay() throws {
        // The window was never read at launch; the displays changed before its first reading.
        // That first reading may show where macOS left it, so the saved display stays.
        let rig = try Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.settle()
        rig.engine.noteDisplayEvent()
        rig.moveSpace(to: external)
        _ = rig.capture()
        #expect(rig.row?.displayID == laptopID)
        #expect(rig.signals.lines(containing: "phase=learnedDisplay").isEmpty)
    }

    @Test func anOrdinaryWindowMadeFullscreenOnAnotherDisplayIsLearned() throws {
        // Seen on the Mac on 18 November 2026: Firefox opened on the laptop went fullscreen
        // on an external display; the refusal left the laptop saved, and a restore after
        // sleep sent it back there. The Space map does not move here: no Space evidence helps.
        let rig = try Rig(displays: [laptop, external], savedOn: laptop, mode: .maximized, spaceOn: external)
        defer { rig.finish() }
        rig.settle()
        _ = rig.capture()
        rig.engine.queue.sync { rig.ax.fullscreen = true; rig.ax.frame = external.frame }
        _ = rig.capture()
        #expect(rig.capture())
        #expect(rig.row?.displayID == externalID)
        #expect(rig.row?.mode == .nativeFullScreen)
        #expect(rig.signals.lines(containing: "phase=learnedDisplay ").count == 1)
    }
}

/// Failed windows. Off the main actor: the waits would otherwise hold up main-thread
/// callbacks of other tests.
struct FailedWindowLearningTests {
    private let laptop = Display(id: laptopID, name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: externalID, name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))

    /// Waits for a trace line written on the Engine queue or by a delayed fullscreen step.
    private func waitFor(_ text: String, in rig: SteadySpaceMoveLearningTests.Rig) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while rig.signals.lines(containing: text).isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        rig.engine.queue.sync {}
        return !rig.signals.lines(containing: text).isEmpty
    }

    @Test func aWindowWhoseRestoreFailedIsLearnedOnceTheUserTurnsFullscreenOffAndOn() throws {
        // Seen on 2 December 2026: two Firefox windows could not be carried back to the laptop.
        // The user left them on the external display and turned fullscreen off and on. A failed
        // window was never learned, so the next wake of the displays carried them away again.
        let rig = try SteadySpaceMoveLearningTests.Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.settle()
        _ = rig.capture()
        rig.engine.noteDisplayEvent()
        rig.moveSpace(to: external)
        rig.engine.queue.sync { rig.ax.acceptFullscreen = false }
        rig.engine.freeze(topologyBreak: true)
        rig.engine.settle(rig.env)
        #expect(waitFor("phase=failedExitRequest", in: rig))
        rig.engine.queue.sync { rig.ax.acceptFullscreen = true }
        #expect(!rig.capture()) // The failed window is only a baseline.
        #expect(rig.row?.displayID == laptopID)
        rig.engine.queue.sync { rig.ax.fullscreen = false }
        #expect(rig.capture())
        rig.engine.queue.sync { rig.ax.fullscreen = true }
        #expect(rig.capture())
        #expect(rig.row?.displayID == externalID)
        #expect(rig.row?.mode == .nativeFullScreen)
        #expect(rig.signals.lines(containing: "phase=releasedAfterUserChange").count == 1)
    }

    @Test func aWindowWhoseRestoreFailedStaysUnlearnedWhileTheUserLeavesItAlone() throws {
        let rig = try SteadySpaceMoveLearningTests.Rig(displays: [laptop, external], savedOn: laptop)
        defer { rig.finish() }
        rig.settle()
        _ = rig.capture()
        rig.engine.noteDisplayEvent()
        rig.moveSpace(to: external)
        rig.engine.queue.sync { rig.ax.acceptFullscreen = false }
        rig.engine.freeze(topologyBreak: true)
        rig.engine.settle(rig.env)
        #expect(waitFor("phase=failedExitRequest", in: rig))
        for _ in 0..<3 { #expect(!rig.capture()) }
        #expect(rig.row?.displayID == laptopID)
        #expect(rig.signals.lines(containing: "phase=releasedAfterUserChange").isEmpty)
    }
}
