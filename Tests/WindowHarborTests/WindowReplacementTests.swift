import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// Seen on 9 December 2026: Orca updated itself while only the laptop display was connected; its
/// only window closed and a new one opened on the laptop. When the external display came back,
/// the new window stayed on the laptop, because its saved place belonged to the old window.
/// Fake AX, a fake registry and temporary files. No real window is read or moved.
private final class SwapRegistry: WindowRegistry, @unchecked Sendable {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map(\.identity.sessionID)) }
    func scanningWindowCount() -> Int? { nil }
    var numbers: [UUID: UInt32] = [:]
    var listed: Set<UInt32>?
    func windowNumbers() -> [UUID: UInt32] { numbers }
    func systemWindowIDs() -> Set<UInt32>? { listed }
}

private final class Lines: @unchecked Sendable {
    private let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
    func receive(_ event: TraceEvent) { messages.withLock { $0.append(event.message) } }
    func count(_ text: String) -> Int { messages.withLock { $0.filter { $0.contains(text) }.count } }
    func wait(for text: String, count: Int = 1) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while self.count(text) < count, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return self.count(text) >= count
    }
}

/// Off the main actor: the waits would otherwise hold up main-thread callbacks of other tests.
struct WindowReplacementTests {
    private let laptop = Display(id: "laptop", name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: "external", name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))

    private func window(_ index: Int, _ id: UUID, bundleID: String = "example.single") -> LiveWindow {
        LiveWindow(element: AXUIElementCreateApplication(pid_t(-960 - index)),
                   identity: WindowIdentity(sessionID: id, bundleID: bundleID), pid: -1, launchDate: nil)
    }

    private func row(_ id: UUID, on display: Display) -> Placement {
        Placement(window: WindowIdentity(sessionID: id, bundleID: "example.single"), displayID: display.id,
                  normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5), mode: .floating)
    }

    /// One window saved on the external display of the two-display setup and on the laptop alone.
    /// The engine runs on the laptop alone. `replace` swaps the live windows between scans.
    private func run(scansAfterReplacement: Int = 2, prepare: (SwapRegistry, UUID) -> Void = { _, _ in },
                     isMinimized: ((AXUIElement) -> Bool?)? = nil, onFolder: (URL) -> Void = { _ in },
                     _ replace: (SwapRegistry, UUID) -> Void,
                     _ check: (ProfileStore, Environment, Lines, FullscreenStubAX, Engine) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let alone = Environment(displays: [laptop]), both = Environment(displays: [laptop, external])
        let old = UUID()
        var database = ProfileDatabase()
        database.profiles[alone.key] = Profile(environment: alone, placements: [row(old, on: laptop)])
        database.profiles[both.key] = Profile(environment: both, placements: [row(old, on: external)])
        try store.save(database); try store.save(database)
        let registry = SwapRegistry(), ax = FullscreenStubAX(pid: -959), lines = Lines()
        registry.windows = [window(0, old)]
        prepare(registry, old)
        onFolder(folder)
        var adapter = ax.adapter
        if let isMinimized { adapter.isMinimized = isMinimized }
        ax.fullscreen = false
        ax.frame = Frame(x: 100, y: 80, width: 500, height: 400)
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: lines.receive, now: { clock.withLock { $0 } }, fullscreenAX: adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        engine.freeze()
        engine.settle(alone)
        #expect(lines.wait(for: "outcome=skippedSameKey"))
        func scan() {
            engine.queue.sync { clock.withLock { $0 = $0.addingTimeInterval(5) } }
            let before = lines.count("phase=windowMatching")
            engine.requestCapture(manual: false, delay: 0)
            _ = lines.wait(for: "phase=windowMatching", count: before + 1)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        scan()
        engine.queue.sync { replace(registry, old) }
        scan()
        engine.queue.sync { replace(registry, old) }
        for _ in 0..<scansAfterReplacement { scan() }
        try check(store, both, lines, ax, engine)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacedOnlyWindowGoesBackToItsDisplayWhenTheDisplaysReturn() throws {
        let new = UUID()
        var step = 0
        try run({ registry, _ in
            step += 1
            registry.windows = step == 1 ? [] : [window(1, new)] // The update closes, then reopens.
        }) { store, both, lines, ax, engine in
            #expect(lines.count("phase=windowReplaced") == 1)
            let rows = try #require(store.load().profiles[both.key]?.placements)
            #expect(rows.map(\.window.sessionID) == [new])
            #expect(rows.first?.displayID == "external")
            // The external display returns: the new window is restored where the old one lived.
            engine.noteDisplayEvent()
            engine.freeze(topologyBreak: true)
            engine.settle(both)
            #expect(lines.wait(for: "outcome=restored"))
            engine.queue.sync {}
            #expect(engine.queue.sync { ax.frame.x } >= 1000)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowReplacedWhileTheRestorePassScansIsStillRestored() throws {
        // The new window first shows up in the scan of the restore pass itself.
        let new = UUID()
        var step = 0
        try run(scansAfterReplacement: 0, { registry, _ in
            step += 1
            registry.windows = step == 1 ? [] : [window(1, new)]
        }) { _, both, lines, ax, engine in
            engine.noteDisplayEvent()
            engine.freeze(topologyBreak: true)
            engine.settle(both)
            #expect(lines.wait(for: "outcome=restored"))
            engine.queue.sync {}
            #expect(lines.count("phase=windowReplaced") == 1)
            #expect(engine.queue.sync { ax.frame.x } >= 1000)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondWindowOfTheApplicationKeepsTheOldPlaceUnclaimed() throws {
        let first = UUID(), second = UUID()
        var step = 0
        try run({ registry, _ in
            step += 1
            registry.windows = step == 1 ? [] : [window(1, first), window(2, second)]
        }) { store, both, lines, _, _ in
            #expect(lines.count("phase=windowReplaced") == 0)
            let rows = try #require(store.load().profiles[both.key]?.placements)
            #expect(!rows.contains { $0.window.sessionID == first || $0.window.sessionID == second })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func restoreThisSetupNowWritesWhyItCannotRun() throws {
        try run({ _, _ in }) { _, both, lines, _, engine in
            // The engine still stands on the laptop alone; the command names two displays.
            engine.restoreNow(both)
            #expect(lines.wait(for: "phase=manualRestore outcome=refused reason=otherDisplays"))
            #expect(lines.count("phase=manualRestore outcome=requested") == 1)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowThatWasMinimizedAllAlongDoesNotTakeTheClosedWindowsPlace() throws {
        let other = UUID()
        let sibling = window(1, other)
        let hidden = OSAllocatedUnfairLock(initialState: true)
        var step = 0
        try run(prepare: { registry, _ in registry.windows.append(sibling) },
                isMinimized: { CFEqual($0, sibling.element) && hidden.withLock { $0 } },
                { registry, _ in
            step += 1
            registry.windows = [sibling]
            if step == 2 { hidden.withLock { $0 = false } }
        }) { store, both, lines, _, _ in
            #expect(lines.count("phase=windowTransition") > 0 || lines.count("appeared") > 0)
            #expect(lines.count("phase=windowReplaced") == 0)
            let rows = try #require(store.load().profiles[both.key]?.placements)
            #expect(!rows.contains { $0.window.sessionID == other })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowFirstReadOnAnotherDesktopDoesNotTakeTheClosedWindowsPlace() throws {
        let other = UUID()
        var step = 0
        try run(prepare: { registry, old in registry.numbers = [old: 10, other: 20]; registry.listed = [10, 20] },
                { registry, _ in
            step += 1
            registry.listed = [20]
            registry.windows = step == 1 ? [] : [window(1, other)]
        }) { store, both, lines, _, _ in
            #expect(lines.count("phase=windowReplaced") == 0)
            let rows = try #require(store.load().profiles[both.key]?.placements)
            #expect(!rows.contains { $0.window.sessionID == other })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aRenameWhoseSaveFailedIsWrittenByALaterCapture() throws {
        let new = UUID()
        var step = 0
        var folder: URL?
        try run(scansAfterReplacement: 1, onFolder: { folder = $0 }, { registry, _ in
            step += 1
            registry.windows = step == 1 ? [] : [window(1, new)]
            guard step == 2, let folder else { return }
            try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder.path)
        }) { store, both, lines, _, engine in
            if let folder { try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.path) }
            #expect(lines.wait(for: "outcome=saveFailed"))
            #expect(try store.load().profiles[both.key]?.placements.map(\.window.sessionID) != [new])
            let saved = lines.count("outcome=saved")
            engine.requestCapture(manual: false, delay: 0)
            #expect(lines.wait(for: "outcome=saved", count: saved + 1))
            #expect(try store.load().profiles[both.key]?.placements.map(\.window.sessionID) == [new])
        }
    }
}
