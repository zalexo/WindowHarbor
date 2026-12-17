import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// Space reads inside the scan, trace only. A scripted source, a stub
/// registry, fake AX and temporary files. No real SkyLight, window or desktop is touched.
private let leftDisplay = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
private let rightDisplay = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

private func displayEntry(_ id: String, current: Int, spaces: [Int]) -> [String: Any] {
    ["Display Identifier": id, "Current Space": ["ManagedSpaceID": current],
     "Spaces": spaces.map { ["ManagedSpaceID": $0, "uuid": "\($0)\($0)\($0)\($0)\($0)\($0)\($0)\($0)-0000-0000-0000-000000000000", "type": 0] as [String: Any] }]
}

/// Maps: desktops 1 and 2 on the left (1 current), 20 and 21 on the right (20 current).
private func baseMap(rightCurrent: Int = 20) -> [Any] {
    [displayEntry(leftDisplay, current: 1, spaces: [1, 2]), displayEntry(rightDisplay, current: rightCurrent, spaces: [20, 21])]
}

private final class ScriptedSource: SpaceSource, @unchecked Sendable {
    struct Calls: Equatable {
        var mapReads = 0
        var windowReads: [UInt32] = []
        var offEngineQueue = 0
        var onMain = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: Calls())
    var missing: [String] = []
    var map: () -> [Any]? = { baseMap() }
    var windowSpaces: (UInt32) -> [UInt64]? = { _ in [1] }
    let engineQueueLabel: String
    init(engineQueueLabel: String) { self.engineQueueLabel = engineQueueLabel }

    var calls: Calls { state.withLock { $0 } }
    func resetCalls() { state.withLock { $0 = Calls() } }

    private func note(_ change: (inout Calls) -> Void) {
        let label = String(cString: __dispatch_queue_get_label(nil))
        let main = Thread.isMainThread
        state.withLock { calls in
            if label != engineQueueLabel { calls.offEngineQueue += 1 }
            if main { calls.onMain += 1 }
            change(&calls)
        }
    }
    var missingSymbols: [String] { missing }
    func managedDisplaySpaces() -> [Any]? { note { $0.mapReads += 1 }; return map() }
    func spaces(ofWindow number: UInt32) -> [UInt64]? { note { $0.windowReads.append(number) }; return windowSpaces(number) }
}

private final class MemoryMarker: SpaceReadMarkerStore, @unchecked Sendable {
    private let text = OSAllocatedUnfairLock<String?>(initialState: nil)
    func read() -> String? { text.withLock { $0 } }
    func write(_ value: String) -> Bool { text.withLock { $0 = value }; return true }
    func clear() { text.withLock { $0 = nil } }
}

private final class LinkingRegistry: WindowRegistry {
    var onChange: ((AXUIElement, String) -> Void)?
    var scans = 0
    var windows: [LiveWindow] = []
    var numbers: [UUID: UInt32] = [:]
    var cohorts: [UUID: Set<UInt32>] = [:]
    var link = WindowLinkSummary()
    var linkingEnabled = false
    // Scripted discovery.
    var discoveryAvailable = true
    var discoveryEnabled = false
    var discoverCalls: [(wanted: [Int32: Set<UInt32>], force: Bool)] = []
    var discoverResult: (([Int32: Set<UInt32>]) -> HiddenDiscoveryOutcome)?
    func enableHiddenDiscovery() -> Bool { discoveryEnabled = discoveryAvailable; return discoveryAvailable }
    func discoverHiddenWindows(wanted: [Int32: Set<UInt32>], force: Bool) -> HiddenDiscoveryOutcome {
        discoverCalls.append((wanted, force))
        return discoverResult?(wanted) ?? HiddenDiscoveryOutcome()
    }
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { scans += 1; return windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map { $0.identity.sessionID }) }
    func scanningWindowCount() -> Int? { nil }
    func windowNumbers() -> [UUID: UInt32] { linkingEnabled ? numbers : [:] }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { cohorts }
    func windowLinkSummary() -> WindowLinkSummary { link }
    func enableWindowNumbers() { linkingEnabled = true }
    var directWindowNumberAvailable: Bool? { true }
}

private final class Recorder: @unchecked Sendable {
    private let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
    let saved = DispatchSemaphore(value: 0), settled = DispatchSemaphore(value: 0), skipped = DispatchSemaphore(value: 0)
    func receive(_ event: TraceEvent) {
        let line = "\(event.category) \(event.message)"
        messages.withLock { $0.append(line) }
        if event.message.contains("outcome=saved") { saved.signal() }
        if event.message.contains("phase=result") && event.message.contains("outcome=") { settled.signal() }
        if event.message.contains("outcome=skipped") { skipped.signal() }
    }
    var lines: [String] { messages.withLock { $0 } }
    func lines(containing text: String) -> [String] { lines.filter { $0.contains(text) } }
}

private final class Rig {
    let display = Display(id: "fixture", name: "Fixture", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                          visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: ProfileStore
    let env: Environment
    let engine: Engine
    let registry = LinkingRegistry()
    let source: ScriptedSource?
    let recorder = Recorder()
    let window: LiveWindow
    let ax = FullscreenStubAX(pid: -910)
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
    let otherDesktops = OSAllocatedUnfairLock<[Int?]>(initialState: [])

    enum Kind { case none, missingSymbols, ready }

    init(_ kind: Kind, hiddenDiscoveryDisabled: Bool = false, discoveryAvailable: Bool = true, configure: (ScriptedSource) -> Void = { _ in }) throws {
        store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        env = Environment(displays: [display])
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [])
        try store.save(database); try store.save(database)
        window = LiveWindow(element: ax.element,
                            identity: WindowIdentity(sessionID: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!,
                                                     bundleID: "example.fixture"),
                            pid: -1, launchDate: nil)
        ax.fullscreen = false
        registry.windows = [window]
        registry.discoveryAvailable = discoveryAvailable
        let label = "app.windowharbor.accessibility"
        let made = kind == .none ? nil : ScriptedSource(engineQueueLabel: label)
        if kind == .missingSymbols { made?.missing = ["SLSCopySpacesForWindows"] }
        if let made { configure(made) }
        source = made
        let clock = self.clock
        engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                        trace: recorder.receive, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                        scheduleWork: EngineDelays().schedule,
                        runningLaunches: { [] }, spaceSource: made, hiddenDiscoveryDisabled: hiddenDiscoveryDisabled,
                        spaceMarkerStore: MemoryMarker())
        let rig = self
        engine.onWindowsOnOtherDesktops = { count in rig.otherDesktops.withLock { $0.append(count) } }
        if kind != .none { waitForAvailability() }
    }

    func waitForAvailability() {
        let deadline = Date().addingTimeInterval(3)
        while engine.spaceAvailability == nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        engine.queue.sync {}
    }

    func settle() {
        engine.freeze()
        engine.settle(env)
        #expect(recorder.settled.wait(timeout: .now() + 3) == .success)
        engine.queue.sync {}
    }

    /// Past the cooldown, one ordinary capture that learns the window and saves.
    func captureAndSave() {
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        engine.requestCapture(manual: false, delay: 0)
        #expect(recorder.saved.wait(timeout: .now() + 3) == .success)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
    }

    /// Lets the main queue deliver the callbacks Engine posted there.
    func drainMain() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    func finish() {
        engine.setPaused(true)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        try? FileManager.default.removeItem(at: folder)
    }

    /// The saved file, with the one wall-clock stamp per row replaced: everything else must match byte for byte.
    var profileBytes: Data {
        guard let raw = try? String(contentsOf: store.url, encoding: .utf8) else { return Data() }
        let fixed = raw.replacingOccurrences(of: #""updatedAt" : [0-9.]+"#, with: #""updatedAt" : 0"#,
                                             options: .regularExpression)
        return Data(fixed.utf8)
    }
}

@MainActor
struct SpaceReadScanTests {
    private func run(_ kind: Rig.Kind, configure: (ScriptedSource) -> Void = { _ in },
                     prepare: (Rig) -> Void = { _ in }) throws -> (Data, [String]) {
        let rig = try Rig(kind, configure: configure)
        defer { rig.finish() }
        prepare(rig)
        rig.settle()
        rig.captureAndSave()
        return (rig.profileBytes, rig.recorder.lines)
    }

    @Test(.timeLimit(.minutes(1)))
    func profileBytesAreIdenticalWithoutASourceWithMissingSymbolsAndWithAReadySource() throws {
        let none = try run(.none)
        let missing = try run(.missingSymbols)
        let ready = try run(.ready) { source in
            source.windowSpaces = { _ in [21] }  // the window reads as hidden
        } prepare: { rig in
            rig.registry.numbers = [rig.window.identity.sessionID: 700]
        }
        #expect(!none.0.isEmpty)
        #expect(none.0 == missing.0)
        // A ready source adds only the optional Space keys; everything else is identical.
        let readyText = String(decoding: ready.0, as: UTF8.self)
        let noneText = String(decoding: none.0, as: UTF8.self)
        #expect(!noneText.contains("\"space") && !noneText.contains("bootTime"))
        #expect(readyText.contains("\"spaces\"") && readyText.contains("\"space\""))
        #expect(readyText.contains("\"normalizedFrame\"") && readyText.contains("\"mode\" : \"floating\""))
        // Without data every summary line keeps the exact old text, and no read line exists.
        for lines in [none.1, missing.1] {
            #expect(lines.allSatisfy { !$0.contains("spaceState") && !$0.contains("phase=read") })
            #expect(lines.contains { $0.contains("spaceId=unavailable") })
        }
        #expect(ready.1.contains { $0.contains("phase=read state=stable linked=1") && $0.contains("hidden=1") })
        #expect(ready.1.contains { $0.contains("spaceId=AAAAAAAA:1,BBBBBBBB:20 spaceState=") })
    }

    @Test(.timeLimit(.minutes(1)))
    func oneBracketedReadPerScanOffTheMainThreadOnEnginesQueue() throws {
        let rig = try Rig(.ready) { $0.windowSpaces = { _ in [1] } }
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.settle()
        let source = try #require(rig.source)
        // The settle read is the map alone: one call, no window.
        #expect(source.calls.windowReads.isEmpty)
        source.resetCalls()
        let scansBefore = rig.registry.scans
        rig.captureAndSave()
        let scans = rig.registry.scans - scansBefore
        let calls = source.calls
        #expect(scans >= 1)
        #expect(calls.mapReads == 2 * scans)
        #expect(calls.windowReads == Array(repeating: 700, count: scans))
        #expect(calls.offEngineQueue == 0)
        #expect(calls.onMain == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCaptureSkippedBeforeItsScanReadsNothing() throws {
        let rig = try Rig(.ready)
        defer { rig.finish() }
        rig.settle()
        let source = try #require(rig.source)
        source.resetCalls()
        rig.engine.setPaused(true)
        rig.engine.requestCapture(manual: false, delay: 0)
        #expect(rig.recorder.skipped.wait(timeout: .now() + 3) == .success)
        rig.engine.queue.sync {}
        #expect(source.calls == ScriptedSource.Calls())
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingLinksOrReadsUntilTheLaunchCheckSaysReady() throws {
        let missing = try Rig(.missingSymbols)
        defer { missing.finish() }
        missing.settle(); missing.captureAndSave()
        #expect(!missing.registry.linkingEnabled)
        #expect(missing.source?.calls.mapReads == 0)
        #expect(missing.recorder.lines(containing: "phase=windowNumber").isEmpty)
        let ready = try Rig(.ready)
        defer { ready.finish() }
        #expect(ready.registry.linkingEnabled)
        #expect(ready.recorder.lines(containing: "phase=windowNumber state=ready").count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func hiddenWindowIsTracedAsLeavingAndCountedOnOtherDesktops() async throws {
        let rig = try Rig(.ready) { $0.windowSpaces = { _ in [21] } }
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.registry.link = WindowLinkSummary(mismatched: 1, unlinkedListed: [901, 902])
        rig.settle(); rig.captureAndSave(); await rig.drainMain()
        let lines = rig.recorder.lines
        #expect(lines.contains { $0.contains("transition=appeared") })
        #expect(lines.contains { $0.contains("phase=read") && $0.contains("hidden=1") && $0.contains("unregisteredHidden=2")
            && $0.contains("mismatched=1") && $0.contains("spaceReadMs=") })
        // The window's Space is hidden on the first scan; no earlier reading exists, so no movedSpace.
        #expect(!lines.contains { $0.contains("transition=movedSpace") })
        #expect(rig.otherDesktops.withLock { $0.last } == .some(3))
        let text = lines.joined(separator: "\n").lowercased()
        #expect(!text.contains("title"))
    }

    @Test(.timeLimit(.minutes(1)))
    func movingTheWindowToAnotherDesktopIsTracedWithBothSpaces() throws {
        let answer = OSAllocatedUnfairLock<[UInt64]>(initialState: [1])
        let rig = try Rig(.ready) { $0.windowSpaces = { _ in answer.withLock { $0 } } }
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.settle(); rig.captureAndSave()
        answer.withLock { $0 = [2] }
        rig.engine.requestCapture(manual: true, delay: 0)
        rig.engine.queue.sync {}
        let deadline = Date().addingTimeInterval(3)
        while rig.recorder.lines(containing: "transition=movedSpace").isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01); rig.engine.queue.sync {}
        }
        let moved = try #require(rig.recorder.lines(containing: "transition=movedSpace").first)
        #expect(moved.contains("fromSpace=1/desktop/11111111 toSpace=2/desktop/22222222 spaceShown=false"))
        #expect(rig.recorder.lines(containing: "transition=leftActiveSpace").count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnstableSnapshotIsTracedAndUsedForNothingElse() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let stable = try run(.ready, configure: { $0.windowSpaces = { _ in [21] } },
                             prepare: { $0.registry.numbers = [$0.window.identity.sessionID: 700] })
        let rig = try Rig(.ready) { source in
            source.windowSpaces = { _ in [21] }
            // From the first scan on, every other map read differs, so the bracket never matches.
            source.map = {
                let n = reads.withLock { value -> Int in value += 1; return value }
                return baseMap(rightCurrent: n >= 3 && n % 2 == 1 ? 21 : 20)
            }
        }
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.settle(); rig.captureAndSave(); await rig.drainMain()
        let read = try #require(rig.recorder.lines(containing: "phase=read").first)
        #expect(read.contains("state=unstable"))
        // Readings were thrown away: the tracker was told nothing, and the profile is the same.
        #expect(!rig.recorder.lines.contains { $0.contains("transition=leftActiveSpace") })
        // The unstable read stored no Space evidence: the file is what it is without a source.
        let text = String(decoding: rig.profileBytes, as: UTF8.self)
        #expect(!text.contains("\"space") && !text.contains("bootTime"))
        #expect(rig.profileBytes != stable.0)
        // An unstable read does not publish a count.
        #expect(rig.otherDesktops.withLock { $0.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedReadChangesNothingAndTheLineGoesBackToUnavailable() async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let rig = try Rig(.ready) { source in
            source.map = { failing.withLock { $0 } ? nil : baseMap() }
        }
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.settle()
        failing.withLock { $0 = true }
        rig.captureAndSave(); await rig.drainMain()
        #expect(rig.recorder.lines(containing: "phase=read").isEmpty)
        let last = try #require(rig.recorder.lines(containing: "outcome=saved").last)
        #expect(last.contains("spaceId=unavailable spaceEpoch="))
        #expect(rig.otherDesktops.withLock { $0.last } == .some(nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func mapLinesAppearOnFirstReadAndOnlyOnChange() throws {
        let rightCurrent = OSAllocatedUnfairLock(initialState: 20)
        let rig = try Rig(.ready) { source in source.map = { baseMap(rightCurrent: rightCurrent.withLock { $0 }) } }
        defer { rig.finish() }
        rig.settle()
        #expect(rig.recorder.lines(containing: "phase=map ").count == 2)
        rig.captureAndSave()
        #expect(rig.recorder.lines(containing: "phase=map ").count == 2)
        rightCurrent.withLock { $0 = 21 }
        rig.engine.requestCapture(manual: true, delay: 0)
        rig.engine.queue.sync {}
        let deadline = Date().addingTimeInterval(3)
        while rig.recorder.lines(containing: "phase=map ").count < 3, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01); rig.engine.queue.sync {}
        }
        let lines = rig.recorder.lines(containing: "phase=map ")
        #expect(lines.count == 3)
        #expect(lines.last?.contains("display=BBBBBBBB current=21") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGroupOfTwinWindowsIsReadOnlyWhenAllMembersShareOneSpace() throws {
        let rig = try Rig(.ready) { $0.windowSpaces = { number in number == 801 || number == 802 ? [21] : [1] } }
        defer { rig.finish() }
        rig.registry.cohorts = [rig.window.identity.sessionID: [801, 802]]
        rig.settle(); rig.captureAndSave()
        let read = try #require(rig.recorder.lines(containing: "phase=read").first)
        #expect(read.contains("linked=0 unlinked=1") && read.contains("hidden=1"))
        #expect(Set(try #require(rig.source).calls.windowReads) == [801, 802])
    }

    @Test(.timeLimit(.minutes(1)))
    func callsPerReadAreCapped() throws {
        let rig = try Rig(.ready)
        defer { rig.finish() }
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.registry.link = WindowLinkSummary(mismatched: 0, unlinkedListed: (1000..<1400).map { UInt32($0) })
        rig.settle()
        let source = try #require(rig.source)
        source.resetCalls()
        rig.captureAndSave()
        let perRead = source.calls.windowReads.count / max(1, rig.registry.scans - 1)
        #expect(perRead <= 256)
        #expect(rig.recorder.lines(containing: "phase=read state=partial").count >= 1)
    }
}

struct SystemWindowOwnersTests {
    @Test func ownersMapNumbersToProcessesAndSkipsRowsWithoutBoth() {
        let rows: [[String: Any]] = [
            [kCGWindowNumber as String: 40, kCGWindowOwnerPID as String: 7],
            [kCGWindowNumber as String: 41, kCGWindowOwnerPID as String: 8, kCGWindowLayer as String: 25],
            [kCGWindowNumber as String: 42],
            [kCGWindowOwnerPID as String: 9],
        ]
        #expect(SystemWindowMetadata.owners(from: rows) == [40: 7, 41: 8])
    }
}

/// The Engine side of the discovery of windows on desktops never shown.
@MainActor
struct HiddenDiscoveryScanTests {
    private let pidA: Int32 = 61, pidB: Int32 = 62

    /// Window 900 and 902 of process A sit on hidden desktop 21, 901 of process B on shown desktop 1.
    private func script(_ source: ScriptedSource) {
        source.windowSpaces = { number in
            switch number {
            case 900, 902: return [21]
            default: return [1]
            }
        }
    }

    private func linkUnlinked(_ rig: Rig) {
        rig.registry.numbers = [rig.window.identity.sessionID: 700]
        rig.registry.link = WindowLinkSummary(
            mismatched: 0, unlinkedListed: [900, 901, 902],
            unlinkedOwners: [900: pidA, 901: pidB, 902: pidA])
    }

    @Test(.timeLimit(.minutes(1)))
    func onlyProcessesWithAnUnlinkedWindowOnAHiddenDesktopAreAsked() throws {
        let rig = try Rig(.ready, configure: script)
        defer { rig.finish() }
        linkUnlinked(rig)
        rig.settle(); rig.captureAndSave()
        let calls = rig.registry.discoverCalls
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { $0.wanted == [pidA: [900, 902]] })
        #expect(rig.recorder.lines(containing: "phase=windowDiscovery state=ready").count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingIsAskedWhenNoWindowIsUnlinkedOrNoneIsHidden() throws {
        let none = try Rig(.ready, configure: script)
        defer { none.finish() }
        none.registry.numbers = [none.window.identity.sessionID: 700]
        none.settle(); none.captureAndSave()
        #expect(none.registry.discoverCalls.isEmpty)
        let shown = try Rig(.ready) { $0.windowSpaces = { _ in [1] } }
        defer { shown.finish() }
        linkUnlinked(shown)
        shown.settle(); shown.captureAndSave()
        #expect(shown.registry.discoverCalls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDiscoveredWindowJoinsTheScanAndIsCountedAsHiddenNotAsUnregistered() async throws {
        let rig = try Rig(.ready, configure: script)
        defer { rig.finish() }
        linkUnlinked(rig)
        let found = LiveWindow(element: AXUIElementCreateApplication(-911),
                               identity: WindowIdentity(sessionID: UUID(uuidString: "99999999-2222-4333-8444-555555555555")!,
                                                        bundleID: "example.hidden"),
                               pid: pidA, launchDate: nil, windowNumber: 900, origin: .discovered(900))
        let registry = rig.registry
        registry.discoverResult = { _ in
            // Like the real registry: the found number is linked and no longer unlinked.
            registry.numbers[found.identity.sessionID] = 900
            registry.link.unlinkedListed.removeAll { $0 == 900 }
            registry.link.unlinkedOwners.removeValue(forKey: 900)
            return HiddenDiscoveryOutcome(
                summary: HiddenDiscoverySummary(processes: 1, wanted: 2, found: 1, scannedIDs: 2000, milliseconds: 40, budgetHit: false),
                added: [found])
        }
        rig.settle(); rig.captureAndSave(); await rig.drainMain()
        let lines = rig.recorder.lines
        #expect(lines.contains { $0.contains("phase=discover pids=1 wanted=2 found=1 scannedIDs=2000 ms=40 budgetHit=false") })
        #expect(lines.contains { $0.contains("phase=read") && $0.contains("discovered=1") && $0.contains("unregisteredHidden=1") })
        #expect(lines.contains { $0.contains("phase=read") && $0.contains("hidden=1") && $0.contains("discovered=1") })
        // Window 902 stays unregistered, 900 now counts as an ordinary hidden window.
        #expect(rig.otherDesktops.withLock { $0.last } == .some(2))
        // No frame was written to any window.
        #expect(rig.ax.frameWrites == 0)
        #expect(!lines.joined(separator: "\n").lowercased().contains("title"))
    }

    @Test(.timeLimit(.minutes(1)))
    func theSearchIsForcedOnceAfterSettleAndNotAfterThat() throws {
        let rig = try Rig(.ready, configure: script)
        defer { rig.finish() }
        linkUnlinked(rig)
        rig.settle()
        rig.captureAndSave()
        let before = rig.registry.discoverCalls.count
        rig.engine.requestCapture(manual: true, delay: 0)
        rig.engine.queue.sync {}
        let deadline = Date().addingTimeInterval(3)
        while rig.registry.discoverCalls.count == before, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01); rig.engine.queue.sync {}
        }
        let forces = rig.registry.discoverCalls.map(\.force)
        #expect(forces.count >= 2)
        #expect(forces.filter { $0 }.count <= 1)
        #expect(forces.last == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSwitchAMissingSymbolAndMissingSpaceReadsAllTurnDiscoveryOff() throws {
        var bytes: [Data] = []
        var traces: [[String]] = []
        for variant in 0..<4 {
            let rig: Rig
            switch variant {
            case 0: rig = try Rig(.ready, hiddenDiscoveryDisabled: true, configure: script)
            case 1: rig = try Rig(.ready, discoveryAvailable: false, configure: script)
            case 2: rig = try Rig(.missingSymbols)
            default: rig = try Rig(.none)
            }
            defer { rig.finish() }
            linkUnlinked(rig)
            rig.settle(); rig.captureAndSave()
            #expect(rig.registry.discoverCalls.isEmpty)
            if variant != 1 { #expect(!rig.registry.discoveryEnabled) }
            #expect(rig.recorder.lines(containing: "phase=discover ").isEmpty)
            bytes.append(rig.profileBytes); traces.append(rig.recorder.lines)
        }
        // The switch changes no trace line of the feature and no byte of the profile.
        #expect(traces[0].filter { $0.contains("windowDiscovery") }.isEmpty)
        let reference = try Rig(.ready, hiddenDiscoveryDisabled: true, configure: script)
        defer { reference.finish() }
        reference.registry.numbers = [reference.window.identity.sessionID: 700]
        reference.settle(); reference.captureAndSave()
        #expect(bytes[0] == reference.profileBytes)
        #expect(bytes[2] == bytes[3])
    }
}
