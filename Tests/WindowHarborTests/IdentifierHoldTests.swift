import ApplicationServices
import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

/// Seen on 12 December 2026: WhatsApp's window had the AXIdentifier of an old saved row but stood
/// elsewhere. The row could not be bound, and while it existed the window was held: never learned,
/// so after each wake of the displays it stayed where macOS left it.
/// Fake AX, a fake registry and temporary files. No real window is read or moved.
private final class OneRegistry: WindowRegistry, @unchecked Sendable {
    var onChange: ((AXUIElement, String) -> Void)?
    var windows: [LiveWindow] = []
    func configureMessagingTimeout() {}
    func scan(observation: TraceObservation) -> [LiveWindow] { windows }
    func forget(_ element: AXUIElement) {}
    func aliveSessionIDs() -> Set<UUID> { Set(windows.map(\.identity.sessionID)) }
    func scanningWindowCount() -> Int? { nil }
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
struct IdentifierHoldTests {
    private let laptop = Display(id: "laptop", name: "Laptop", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                                 visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    private let external = Display(id: "external", name: "External",
                                   frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                                   visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))

    @Test(.timeLimit(.minutes(1)))
    func aWindowStandingAwayFromItsOldRowIsLearnedAndThenRestored() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let env = Environment(displays: [laptop, external])
        // The row of an earlier window of the application: same identifier, another frame.
        let old = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "example.chat", accessibilityID: "main-chat"),
                            displayID: external.id, normalizedFrame: Frame(x: 0, y: 0, width: 0.4, height: 0.4),
                            mode: .floating, updatedAt: Date(timeIntervalSince1970: 900))
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [old])
        try store.save(database); try store.save(database)
        let registry = OneRegistry(), ax = FullscreenStubAX(pid: -970), lines = Lines()
        let live = WindowIdentity(sessionID: UUID(), bundleID: "example.chat", accessibilityID: "main-chat")
        registry.windows = [LiveWindow(element: ax.element, identity: live, pid: -1, launchDate: nil)]
        ax.fullscreen = false
        let home = Frame(x: 1400, y: 300, width: 500, height: 400) // On the external display.
        ax.frame = home
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000))
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: lines.receive, now: { clock.withLock { $0 } }, fullscreenAX: ax.adapter,
                            scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [ProcessLaunch(processID: 1, launchDate: Date(timeIntervalSince1970: 1))] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        engine.freeze()
        engine.settle(env)
        #expect(lines.wait(for: "outcome=skippedSameKey"))
        engine.queue.sync { clock.withLock { $0 = $0.addingTimeInterval(10) } }
        engine.requestCapture(manual: false, delay: 0)
        #expect(lines.wait(for: "outcome=saved"))
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        #expect(lines.count("unresolved=1") == 0)
        let rows = try #require(store.load().profiles[env.key]?.placements)
        #expect(rows.map(\.window.sessionID) == [live.sessionID]) // Learned; the old row is gone.
        #expect(rows.first?.displayID == external.id)

        // The displays wake and macOS leaves the window on the laptop: restore brings it back.
        engine.queue.sync { ax.frame = Frame(x: 100, y: 100, width: 500, height: 400) }
        engine.noteDisplayEvent()
        engine.freeze(topologyBreak: true)
        engine.settle(env)
        #expect(lines.wait(for: "outcome=restored"))
        engine.queue.sync {}
        #expect(engine.queue.sync { ax.frame } == home)
        #expect(lines.count("phase=failedGeometry") == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFrameThatCannotBeSetNamesTheApplicationInTheTrace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let env = Environment(displays: [laptop, external])
        let identity = WindowIdentity(sessionID: UUID(), bundleID: "example.stubborn")
        var database = ProfileDatabase()
        database.profiles[env.key] = Profile(environment: env, placements: [
            Placement(window: identity, displayID: external.id,
                      normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5), mode: .floating)])
        try store.save(database); try store.save(database)
        let registry = OneRegistry(), ax = FullscreenStubAX(pid: -971), lines = Lines()
        registry.windows = [LiveWindow(element: ax.element, identity: identity, pid: -1, launchDate: nil)]
        ax.fullscreen = false
        ax.frame = Frame(x: 100, y: 100, width: 500, height: 400)
        ax.applyFrame = false // The application ignores the frame.
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: lines.receive, now: { Date(timeIntervalSince1970: 1_000) },
                            fullscreenAX: ax.adapter, scheduleWork: EngineDelays().schedule,
                            runningLaunches: { [] })
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        }
        engine.freeze()
        engine.settle(env)
        #expect(lines.wait(for: "outcome=skippedSameKey"))
        engine.noteDisplayEvent()
        engine.freeze(topologyBreak: true)
        engine.settle(env)
        #expect(lines.wait(for: "phase=failedGeometry bundleID=example.stubborn"))
    }
}
