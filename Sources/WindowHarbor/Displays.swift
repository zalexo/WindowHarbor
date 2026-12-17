import AppKit
import CoreGraphics
import HarborCore

enum Displays {
    /// Call on main. AppKit is bottom-left; AX is top-left of the main display.
    static func snapshot() -> Environment {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let displays = NSScreen.screens.compactMap { screen -> Display? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            let uuidString = CFUUIDCreateString(nil, uuid) as String
            func convert(_ rect: NSRect) -> Frame {
                Frame(x: rect.minX, y: primaryHeight - rect.maxY,
                      width: rect.width, height: rect.height)
            }
            return Display(id: uuidString, name: screen.localizedName,
                           vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                           serial: CGDisplaySerialNumber(id), builtIn: CGDisplayIsBuiltin(id) != 0,
                           frame: convert(screen.frame), visibleFrame: convert(screen.visibleFrame))
        }
        let environment = Environment(displays: displays)
        TraceLog.displaySnapshotIfChanged(count: environment.displays.count, usable: environment.isUsable,
                                          ids: environment.displays.map(\.id), signature: environment.key)
        return environment
    }
}
