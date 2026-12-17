import ApplicationServices
import CoreGraphics
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

@MainActor
struct WindowLifetimeIntegrationTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func savedWindowSurvivesSpaceTransitionAndObserverRestart(observerRestart: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let display = Display(id: "fixture", name: "Fixture", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                              visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
        let env = Environment(displays: [display])
        let other = Environment(displays: [Display(id: "other-fixture", name: "Other", frame: display.frame, visibleFrame: display.visibleFrame)])
        let ax = FullscreenStubAX(pid: -200)
        ax.fullscreen = false
        ax.frame = Frame(x: 100, y: 100, width: 500, height: 400)
        let desired = ax.frame
        let reference = WindowLifetimeReference(bootSessionID: UUID(), processID: 123,
                                                processLaunchDate: Date(timeIntervalSince1970: 50), windowID: 77)
        func live() -> LiveWindow {
            LiveWindow(element: ax.element,
                       identity: WindowIdentity(sessionID: UUID(), bundleID: "example.fixture", accessibilityID: "NSWindow", lifetime: reference),
                       pid: 123, launchDate: reference.processLaunchDate)
        }
        let stored = DispatchSemaphore(value: 0), settled = DispatchSemaphore(value: 0), restored = DispatchSemaphore(value: 0)
        var clock = Date(timeIntervalSince1970: 100)
        func makeEngine(_ registry: FullscreenStubRegistry) -> Engine {
            Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true }, trace: {
                if $0.message.contains("outcome=saved") { stored.signal() }
                if $0.message.contains("phase=result") && $0.message.contains("outcome=") { settled.signal() }
                if $0.message.contains("phase=result") && $0.message.contains("attempted=") { restored.signal() }
            }, now: { clock }, fullscreenAX: ax.adapter,
                   scheduleWork: EngineDelays().schedule)
        }
        func settle(_ engine: Engine, _ environment: Environment) {
            engine.freeze(topologyBreak: true)
            engine.settle(environment)
            #expect(settled.wait(timeout: .now() + 3) == .success)
            engine.queue.sync {}
        }
        let firstRegistry = FullscreenStubRegistry()
        firstRegistry.windows = [live()]
        let first = makeEngine(firstRegistry)
        settle(first, env)
        first.queue.sync { clock = clock.addingTimeInterval(10) }
        first.requestCapture(manual: true)
        #expect(stored.wait(timeout: .now() + 3) == .success)
        first.queue.sync {}
        let saved = try #require(store.load().profiles[env.key]?.placements.first)
        #expect(saved.window.lifetime == reference)
        #expect(saved.targetFrame(on: display) == desired)
        #expect(ax.frameWrites == 0)
        let secondRegistry = observerRestart ? FullscreenStubRegistry() : firstRegistry
        let second: Engine
        if observerRestart {
            first.setPaused(true)
            first.queue.sync {}; ProfileWork.queue.sync {}; first.queue.sync {}
            second = makeEngine(secondRegistry)
        } else {
            second = first
        }
        defer {
            second.setPaused(true)
            second.queue.sync {}; ProfileWork.queue.sync {}; second.queue.sync {}
            try? FileManager.default.removeItem(at: folder)
        }
        try store.save(store.load()) // Seed a known-good fixture backup.
        // Model the old AX element disappearing, then the same system window returning
        // with a new registry UUID on another Space. No process relaunch is needed.
        second.queue.sync { secondRegistry.windows = [live()] }
        #expect(secondRegistry.windows[0].identity.sessionID != saved.window.sessionID)
        ax.frame = Frame(x: 400, y: 300, width: 300, height: 200)
        if observerRestart { settle(second, env) } else { settle(second, other) }
        let before = try Data(contentsOf: store.url)
        let backupURL = store.url.appendingPathExtension("backup")
        let backup = try Data(contentsOf: backupURL)
        if observerRestart {
            second.restoreNow(env)
        } else {
            second.freeze(topologyBreak: true)
            second.settle(env) // Automatic return to the known monitor setup.
        }
        #expect(restored.wait(timeout: .now() + 3) == .success)
        second.queue.sync {}
        #expect(ax.frame == desired)
        #expect(ax.frameWrites == 1)
        #expect(try Data(contentsOf: store.url) == before)
        #expect(try Data(contentsOf: backupURL) == backup)
    }

    @Test func publicMetadataAdapterRetainsOnlyNumericRecordsAndRejectsMalformedSnapshots() throws {
        let row: [String: Any] = [kCGWindowLayer as String: 0, kCGWindowOwnerPID as String: 123,
                                  kCGWindowNumber as String: 77,
                                  kCGWindowBounds as String: ["X": -100, "Y": 20, "Width": 500, "Height": 400],
                                  "kCGWindowName": "Invented fixture, ignored"]
        let expected = SystemWindowRecord(processID: 123, windowID: 77, frame: Frame(x: -100, y: 20, width: 500, height: 400))
        #expect(SystemWindowMetadata.records(from: [row]) == [expected])
        var nonWindow = row; nonWindow[kCGWindowLayer as String] = 25
        #expect(SystemWindowMetadata.records(from: [row, nonWindow]) == [expected])
        var zeroSurface = row
        zeroSurface[kCGWindowBounds as String] = ["X": 0, "Y": 0, "Width": 0, "Height": 0]
        #expect(SystemWindowMetadata.records(from: [row, zeroSurface]) == [expected])
        var bad = row; bad.removeValue(forKey: kCGWindowBounds as String)
        #expect(SystemWindowMetadata.records(from: [row, bad]) == nil)
        bad = row; bad[kCGWindowOwnerPID as String] = -1
        #expect(SystemWindowMetadata.records(from: [bad]) == nil)
        bad = row; bad[kCGWindowNumber as String] = 0
        #expect(SystemWindowMetadata.records(from: [bad]) == nil)
    }
}
