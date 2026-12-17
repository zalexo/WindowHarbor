import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class DiscoveryTrace {
    var messages: [String] = [] // Engine.queue only, or after a barrier.
    var attempted: DispatchSemaphore?
    func receive(_ event: TraceEvent) {
        messages.append(event.message)
        if event.category == "engine", event.message.contains("phase=attempted") { attempted?.signal() }
    }
}

/// Routes inert element handles to independent fake window state. Never calls real AX.
private final class DiscoveryAX {
    let windows = [-101, -102, -103].map { FullscreenStubAX(pid: pid_t($0)) }
    private func state(_ element: AXUIElement) -> FullscreenStubAX {
        windows.first { CFEqual($0.element, element) }!
    }
    var adapter: FullscreenAX {
        FullscreenAX(focusedWindow: { _ in self.windows[0].element },
                     frame: { self.state($0).adapter.frame($0) },
                     isFullscreen: { self.state($0).adapter.isFullscreen($0) },
                     setFullscreen: { self.state($1).adapter.setFullscreen($0, $1) },
                     setFrame: { self.state($1).adapter.setFrame($0, $1) },
                     pressFullscreenButton: { self.state($0).adapter.pressFullscreenButton($0) },
                     isMinimized: { self.state($0).adapter.isMinimized($0) })
    }
}

@MainActor
struct SameApplicationDiscoveryTests {
    // A synchronous helper deliberately holds main while the AX queue handles the request.
    private func catchUp(_ engine: Engine, trace: DiscoveryTrace) {
        let attempted = DispatchSemaphore(value: 0)
        engine.queue.sync { trace.attempted = attempted }
        engine.requestCapture(manual: false, delay: 0)
        #expect(attempted.wait(timeout: .now() + 2) == .success)
        engine.queue.sync { trace.attempted = nil }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func ordinaryWindowDoesNotSuppressOtherFullscreenWindowsOfTheSameApp(arriveTogether: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let left = Display(id: "fixture-left", name: "Left", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                           visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
        let right = Display(id: "fixture-right", name: "Right", frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                            visibleFrame: Frame(x: 1000, y: 0, width: 1000, height: 800))
        let environment = Environment(displays: [left, right])
        let ax = DiscoveryAX(), registry = FullscreenStubRegistry(), time = VirtualFullscreenTime()
        let identities = (0..<3).map { _ in WindowIdentity(sessionID: UUID(), bundleID: "example.fixture.editor") }
        let live = zip(ax.windows, identities).map {
            LiveWindow(element: $0.element, identity: $1, pid: -1, launchDate: nil)
        }
        ax.windows[0].fullscreen = false
        ax.windows[0].frame = Frame(x: 100, y: 80, width: 500, height: 320)
        ax.windows[1].frame = right.frame
        ax.windows[2].frame = left.frame
        var database = ProfileDatabase()
        database.profiles[environment.key] = Profile(environment: environment, placements: [
            Placement(window: identities[0], displayID: left.id,
                      normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.4), mode: .floating),
            Placement(window: identities[1], displayID: left.id,
                      normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen),
            Placement(window: identities[2], displayID: right.id,
                      normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1), mode: .nativeFullScreen)
        ])
        try store.save(database)
        try store.save(database)
        let original = try Data(contentsOf: store.url)
        let backupURL = store.url.appendingPathExtension("backup")
        let backup = try Data(contentsOf: backupURL)
        registry.windows = [live[0]]
        let trace = DiscoveryTrace(), status = FullscreenStatusProbe()
        let engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: trace.receive, now: { Date(timeIntervalSince1970: 100) },
                            fullscreenAX: ax.adapter, scheduleFullscreen: time.schedule,
                            scheduleWork: EngineDelays().schedule)
        engine.onStatus = status.receive
        defer {
            engine.setPaused(true)
            engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
        engine.freeze()
        await status.performing({ engine.settle(environment) }, accepting: { $0 == "Monitoring windows" })
        engine.restoreNow(environment)
        engine.queue.sync {}; ProfileWork.queue.sync {}; engine.queue.sync {}
        #expect(ax.windows[1].frameWrites == 0 && ax.windows[2].frameWrites == 0)
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)

        engine.queue.sync { registry.windows = arriveTogether ? live : Array(live.prefix(2)) }
        catchUp(engine, trace: trace)
        time.advance(to: 2)
        #expect(ax.windows[1].frame.approximatelyEquals(left.visibleFrame))
        #expect(ax.windows[1].frameWrites > 0)
        if !arriveTogether {
            #expect(ax.windows[2].frameWrites == 0)
            let firstWrites = ax.windows[1].frameWrites
            engine.queue.sync { registry.windows = live }
            catchUp(engine, trace: trace)
            time.advance(to: 4)
            #expect(ax.windows[1].frameWrites == firstWrites)
        }
        #expect(ax.windows[2].frame.approximatelyEquals(right.visibleFrame))
        #expect(ax.windows[2].frameWrites > 0)
        #expect(ax.windows[1].fullscreen && ax.windows[2].fullscreen)
        #expect(ax.windows[0].frameWrites == 0)
        let verified = engine.queue.sync { trace.messages.filter { $0.contains("phase=verified") } }
        #expect(verified.count == 2)
        ProfileWork.queue.sync {}; engine.queue.sync {}
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == backup)
        #expect(try store.load().profiles[environment.key]?.placements.count == 3)
    }
}
