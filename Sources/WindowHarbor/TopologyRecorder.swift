import AppKit
import CoreGraphics
import Darwin
import HarborCore

/// Bounded asynchronous journal of public display topology for `--record-topology`.
/// Does not create the window engine, read Accessibility, or move windows.
final class TopologyRecorder {
    private var workspaceObservers: [NSObjectProtocol] = []
    private lazy var pipeline = TopologyRecordingPipeline(
        store: TopologyLogStore(directoryURL: FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowHarbor", isDirectory: true)),
        sample: { [weak self] event in self?.sampleDisplay(&event) },
        reportError: { error in
            FileHandle.standardError.write(Data("Could not write topology log: \(error.localizedDescription)\n".utf8))
        })
    private static let workspaceNotifications: [Notification.Name] = [
        NSWorkspace.activeSpaceDidChangeNotification,
        NSWorkspace.didWakeNotification,
        NSWorkspace.screensDidWakeNotification,
        NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidBecomeActiveNotification,
        NSWorkspace.sessionDidResignActiveNotification
    ]

    func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        pipeline.start { result in
            switch result {
            case .success:
                self.registerDisplayCallback()
                self.observeWorkspace()
            case .failure:
                // Report on the IO queue; no stderr write on main.
                ProfileWork.queue.async {
                    self.complain("Could not prepare topology log or acquire its writer lease")
                    exit(1)
                }
            }
        }
        withExtendedLifetime(self) { app.run() }
        exit(0)
    }

    private func registerDisplayCallback() {
        let status = CGDisplayRegisterReconfigurationCallback({ display, flags, context in
            guard let context else { return }
            Unmanaged<TopologyRecorder>.fromOpaque(context).takeUnretainedValue()
                .pipeline.recordDisplay(display, flags: UInt32(truncatingIfNeeded: flags.rawValue))
        }, Unmanaged.passUnretained(self).toOpaque())
        if status != .success {
            ProfileWork.queue.async {
                self.complain("Could not observe display configuration")
                exit(1)
            }
        }
    }

    /// Notification name and time only. `activeSpaceDidChangeNotification` has no Space id; none is invented.
    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in Self.workspaceNotifications {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                self?.pipeline.recordWorkspace(notification.name.rawValue)
            })
        }
    }

    /// Runs on main after receipt; CG/NSScreen fields describe sample time, not callback time.
    private func sampleDisplay(_ event: inout TopologyEvent) {
        guard let display = event.runtimeDisplayID else { return }
        if let uuid = copyUUID(display) { event.uuid = uuid }
        if CGDisplayIsOnline(display) != 0 {
            event.vendor = CGDisplayVendorNumber(display)
            event.model = CGDisplayModelNumber(display)
            event.serial = CGDisplaySerialNumber(display)
            event.builtIn = CGDisplayIsBuiltin(display) != 0
            event.mirror = CGDisplayIsInMirrorSet(display) != 0
            event.primary = CGDisplayIsMain(display) != 0
            event.rotation = CGDisplayRotation(display)
            let bounds = CGDisplayBounds(display)
            let frame = Frame(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: bounds.height)
            if frame.isValid { event.frame = frame }
            if let mode = copyMode(display) {
                event.mode = mode
                if mode.width > 0 { event.scale = Double(mode.pixelWidth) / Double(mode.width) }
            }
            let geometry = readScreenGeometry(display: display)
            if let frame = geometry.frame { event.frame = frame }
            event.visibleFrame = geometry.visibleFrame
            if let scale = geometry.scale { event.scale = scale }
        }
    }

    private func copyUUID(_ display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func copyMode(_ display: CGDirectDisplayID) -> TopologyDisplayMode? {
        guard let mode = CGDisplayCopyDisplayMode(display) else { return nil }
        return TopologyDisplayMode(width: mode.width, height: mode.height,
                                   pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                                   refreshRate: mode.refreshRate, ioFlags: mode.ioFlags,
                                   ioDisplayModeID: mode.ioDisplayModeID)
    }

    /// Main-thread AppKit sample; avoid Displays.snapshot's trace side effect.
    private func readScreenGeometry(display: CGDirectDisplayID) -> (frame: Frame?, visibleFrame: Frame?, scale: Double?) {
        var frame: Frame?
        var visible: Frame?
        var scale: Double?
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDirectDisplayID(number.uint32Value) == display else { continue }
            let factor = screen.backingScaleFactor
            if factor.isFinite, factor > 0 { scale = factor }
            if frame == nil { frame = converted(screen.frame, primaryHeight: primaryHeight) }
            if visible == nil { visible = converted(screen.visibleFrame, primaryHeight: primaryHeight) }
            break
        }
        return (frame, visible, scale)
    }

    private func converted(_ rect: NSRect, primaryHeight: CGFloat) -> Frame? {
        let frame = Frame(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        return frame.isValid ? frame : nil
    }

    private func complain(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }
}
