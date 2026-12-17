import AppKit
import Foundation

@MainActor
protocol ManualUpdateDriver: AnyObject {
    var canCheckForUpdates: Bool { get }
    var onAvailabilityChanged: (() -> Void)? { get set }
    func start() throws
    func checkForUpdates()
}

/// Owns one lazy driver independently of the menu items that AppDelegate rebuilds.
/// Construction and menu refresh do not create Sparkle or perform an update check.
@MainActor
final class ApplicationUpdater {
    var onAvailabilityChanged: (() -> Void)?
    var onError: ((Error) -> Void)?
    private let makeDriver: () throws -> ManualUpdateDriver
    private var driver: ManualUpdateDriver?
    private var starting = false

    init(makeDriver: @escaping () throws -> ManualUpdateDriver) {
        self.makeDriver = makeDriver
    }

    var canCheckForUpdates: Bool {
        !starting && (driver?.canCheckForUpdates ?? true)
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        do {
            if driver == nil {
                starting = true
                onAvailabilityChanged?()
                let candidate = try makeDriver()
                candidate.onAvailabilityChanged = { [weak self] in
                    self?.onAvailabilityChanged?()
                }
                try candidate.start()
                driver = candidate
                starting = false
            }
            if driver?.canCheckForUpdates == true {
                driver?.checkForUpdates()
            }
            onAvailabilityChanged?()
        } catch {
            driver = nil
            starting = false
            onAvailabilityChanged?()
            onError?(error)
        }
    }
}

/// A user click authorizes one foreground check. Installation uses native Sparkle
/// consent/signature validation and the app delegate's asynchronous termination drain.
@MainActor
final class ManualUpdatePolicy {
    private var requestedUserCheck = false

    func requestUserCheck() { requestedUserCheck = true }

    func admitCheck(userInitiated: Bool) throws {
        guard userInitiated, requestedUserCheck else {
            throw NSError(domain: "WindowHarbor.ManualUpdate", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Updates can only be checked from the menu."])
        }
        requestedUserCheck = false
    }

    func admitInstallation(archiveURL: URL?) throws {
        guard let url = archiveURL, url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw NSError(domain: "WindowHarbor.ManualUpdate", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Updates require a direct HTTPS archive URL."])
        }
    }
}

#if WINDOWHARBOR_SPARKLE_DEBUG
import Sparkle

/// Uses standard Sparkle download/install/relaunch, initiated from the menu only.
/// NSApplication termination is coordinated by AppDelegate and Engine.
@MainActor
final class SparkleUpdateDriver: NSObject, ManualUpdateDriver, SPUUpdaterDelegate {
    var onAvailabilityChanged: (() -> Void)?
    private var controller: SPUStandardUpdaterController!
    private var availabilityObservation: NSKeyValueObservation?
    private let policy = ManualUpdatePolicy()

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false,
                                                 updaterDelegate: self, userDriverDelegate: nil)
        availabilityObservation = controller.updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.onAvailabilityChanged?() }
        }
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    func start() throws {
        try controller.updater.start()
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        policy.requestUserCheck()
        controller.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try policy.admitCheck(userInitiated: updateCheck == .updates)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { ["beta"] }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }

    func feedParameters(for updater: SPUUpdater, sendingSystemProfile sendingProfile: Bool) -> [[String: String]] { [] }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        try policy.admitInstallation(archiveURL: updateItem.fileURL)
    }
}
#endif
