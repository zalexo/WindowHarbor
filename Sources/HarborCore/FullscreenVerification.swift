import Foundation

/// Verifies only observable mode and geometry. It cannot establish Space identity,
/// Split View membership or focus preservation.
public enum FullscreenVerification {
    public static let delay: TimeInterval = 1.2
    /// Readbacks after a fullscreen entry request, `delay` apart. Each one before the last
    /// may be followed by one repeated request; the last one decides.
    public static let entryReadbacks = 4

    /// A repeated entry request is allowed only for a window that is known to be still
    /// windowed and readable. Unknown state, a minimized window, or fullscreen on the wrong
    /// display is a result, not a request that went missing.
    public static func mayRepeatEntry(afterReadback readback: Int, fullscreen: Bool?,
                                      minimized: Bool?, frame: Frame?) -> Bool {
        readback >= 1 && readback < entryReadbacks && fullscreen == false && minimized == false
            && frame?.isValid == true
    }

    public static func accepts(mode: WindowMode, fullscreen: Bool?, minimized: Bool?,
                               frame: Frame?, target: Display, environment: Environment) -> Bool {
        guard minimized == false, let frame, frame.isValid, environment.isUsable,
              environment.displays.contains(target) else { return false }
        switch mode {
        case .nativeFullScreen:
            guard fullscreen == true else { return false }
        case .maximized:
            guard fullscreen == false, frame.approximatelyEquals(target.visibleFrame) else { return false }
        default:
            return false
        }
        let targetArea = frame.intersectionArea(with: target.frame)
        // A tie or missing intersection cannot establish the destination. Never use
        // screen enumeration order to break ambiguity.
        return targetArea > 0 && environment.displays.filter { $0.id != target.id }
            .allSatisfy { frame.intersectionArea(with: $0.frame) < targetArea }
    }
}
