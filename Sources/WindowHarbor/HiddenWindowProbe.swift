import ApplicationServices
import Darwin
import Foundation
import HarborCore

/// The calls behind the discovery of windows on desktops never shown.
/// `_AXUIElementCreateWithRemoteToken` is looked up at run time; a missing symbol means the
/// feature is off. The element is used only for reads: role, subrole and window number. No title,
/// no action. Frames are still written through the public Accessibility calls.
struct HiddenWindowProbe {
    /// Makes the element a process would have under that id. Nil when the system has none.
    var element: (Int32, UInt64) -> AXUIElement?
    var role: (AXUIElement) -> String?
    var subrole: (AXUIElement) -> String?
    var number: (AXUIElement) -> UInt32?
    /// Monotonic nanoseconds.
    var clock: () -> UInt64

    private typealias RemoteToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    /// Nil when either private symbol is missing.
    static let system: HiddenWindowProbe? = {
        guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "_AXUIElementCreateWithRemoteToken"),
              let number = AXWindowNumberCall.system else { return nil }
        let create = unsafeBitCast(symbol, to: RemoteToken.self)
        return HiddenWindowProbe(
            element: { pid, id in
                // 20 bytes, little endian: pid, 0, 0x636f636f, element id. Built in place and copied once.
                withUnsafeTemporaryAllocation(byteCount: 20, alignment: 8) { raw in
                    raw.storeBytes(of: pid.littleEndian, toByteOffset: 0, as: Int32.self)
                    raw.storeBytes(of: Int32(0).littleEndian, toByteOffset: 4, as: Int32.self)
                    raw.storeBytes(of: Int32(0x636f636f).littleEndian, toByteOffset: 8, as: Int32.self)
                    raw.storeBytes(of: id.littleEndian, toByteOffset: 12, as: UInt64.self)
                    guard let base = raw.baseAddress,
                          let data = CFDataCreate(nil, base.assumingMemoryBound(to: UInt8.self), 20) else { return nil }
                    return create(data)?.takeRetainedValue()
                }
            },
            role: { AX.string($0, kAXRoleAttribute) },
            subrole: { AX.string($0, kAXSubroleAttribute) },
            number: number,
            clock: { DispatchTime.now().uptimeNanoseconds })
    }()
}
