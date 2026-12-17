import Foundation

public enum RestoreVerificationOutcome: Equatable, Sendable {
    case accept
    case quarantine
    case ignoreStaleEpoch
}

/// Pure decision logic for the single delayed post-restore geometry readback.
/// Does not perform AX IPC or touch AppKit.
public enum RestoreVerification {
    /// Hypothesis inside the 5-second learning cooldown; must remain strictly below cooldown
    /// so the post-cooldown capture sees any quarantined windows.
    public static let delay: TimeInterval = 1

    public static func shouldVerifyWindow(isLive: Bool, minimized: Bool?, axFullScreen: Bool?) -> Bool {
        isLive && minimized == false && axFullScreen == false
    }

    public static func verify(expectedEpoch: Int, currentEpoch: Int,
                              target: Frame, actual: Frame?) -> RestoreVerificationOutcome {
        guard currentEpoch == expectedEpoch else { return .ignoreStaleEpoch }
        guard let actual, actual.approximatelyEquals(target) else { return .quarantine }
        return .accept
    }
}
