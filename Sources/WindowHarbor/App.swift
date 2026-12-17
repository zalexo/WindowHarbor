import AppKit
import ApplicationServices
import CoreGraphics
import HarborCore
import ServiceManagement

final class DisplayMonitor {
    private static let topologyChangeFlags: CGDisplayChangeSummaryFlags = [
        .beginConfigurationFlag, .addFlag, .removeFlag, .movedFlag,
        .setMainFlag, .setModeFlag, .mirrorFlag, .unMirrorFlag, .desktopShapeChangedFlag
    ]
    let onChange: (_ topologyBreak: Bool) -> Void
    private let deliveryLock = NSLock()
    private var enabled = false
    private static let callback: CGDisplayReconfigurationCallBack = { _, flags, context in
        guard let context else { return }
        let monitor = Unmanaged<DisplayMonitor>.fromOpaque(context).takeUnretainedValue()
        monitor.deliveryLock.lock()
        defer { monitor.deliveryLock.unlock() }
        guard monitor.enabled else { return }
        monitor.onChange(!flags.intersection(DisplayMonitor.topologyChangeFlags).isEmpty)
    }
    init(onChange: @escaping (_ topologyBreak: Bool) -> Void) { self.onChange = onChange }
    func start() {
        deliveryLock.lock()
        enabled = true
        deliveryLock.unlock()
        CGDisplayRegisterReconfigurationCallback(Self.callback, Unmanaged.passUnretained(self).toOpaque())
    }

    func stop() {
        // Wait only for the short callback's enqueue work, never AX or disk IO.
        deliveryLock.lock()
        enabled = false
        deliveryLock.unlock()
        CGDisplayRemoveReconfigurationCallback(Self.callback, Unmanaged.passUnretained(self).toOpaque())
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let statusMenu = NSMenu()
    private var engine: Engine!
    private var monitor: DisplayMonitor!
    private var statusText = "Starting…"
    private var observedWindowCount: Int?
    /// Windows the Space read puts on desktops that are not shown; nil when reads are unavailable.
    private var windowsOnOtherDesktops: Int?
    private let spaceMetadataMonitor = SpaceMetadataMonitor()
    private var spaceMetadataDescription = "Not yet read"
    private var paused = false
    private var canUndoRestore = false
    private var canRecoverProfile = false
    private var recoveringProfile = false
    private var lastKnownTrusted = false
    private var lastActiveAppPID: pid_t?
    private var displaySampler = DisplaySettleSampler()
    private var timer: Timer?
    private var readinessTimer: Timer?
    private var aboutWindow: NSWindow?
    /// Nil until the profile database has been loaded; an empty list is a loaded empty database.
    private var savedSetups: [SavedSetupSummary]?
    private var setupsWindow: NSWindow?
    private var shownSetups: (setups: [SavedSetupSummary], currentKey: String)?
    private var notifications: [NSObjectProtocol] = []
    private var terminationInProgress = false
    private var terminationReplyReady = false
    private var sourcesStoppedForTermination = false
    #if WINDOWHARBOR_SPARKLE_DEBUG
    private var applicationUpdater: ApplicationUpdater?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let profileURL = Self.supportDirectoryURL.appendingPathComponent("profiles.json")
        ProfileStartup.start(profileURL: profileURL, ready: { [weak self] lease in
            guard let self, !self.terminationInProgress else { return }
            self.engine = Engine(profileURL: lease.profileURL, writerLease: lease,
                                 spaceSource: SkyLightSpaceSource.shared,
                                 spaceReadsDisabled: UserDefaults.standard.bool(forKey: SpaceReadCheck.disabledDefaultsKey),
                                 hiddenDiscoveryDisabled: UserDefaults.standard.bool(forKey: SpaceReadCheck.hiddenDiscoveryDisabledDefaultsKey))
            self.startMonitoring()
        }, failure: { error in
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            let code: Int32 = (error as? ProfileWriterLeaseError) == .profileInUse ? 75 : 1
            DispatchQueue.main.async { exit(code) }
        })
    }

    private func startMonitoring() {
        let arguments = CommandLine.arguments
        lastKnownTrusted = AXIsProcessTrusted()
        if !arguments.contains("--diagnose") && !arguments.contains("--record-topology") {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        TraceLog.write(TraceEvent.launch(trusted: lastKnownTrusted))
        NSApp.setActivationPolicy(.accessory)
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != ProcessInfo.processInfo.processIdentifier {
            lastActiveAppPID = frontPID
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu.delegate = self
        item.menu = statusMenu
        #if WINDOWHARBOR_SPARKLE_DEBUG
        // ProfileStartup.ready and all AppKit/menu work already run on main.
        MainActor.assumeIsolated {
            let updater = ApplicationUpdater { SparkleUpdateDriver() }
            updater.onAvailabilityChanged = { [weak self] in self?.updateMenu() }
            updater.onError = { [weak self] error in self?.showError("Could not check for updates", error: error) }
            applicationUpdater = updater
        }
        #endif
        updateStatusIcon()
        engine.onSpaceAvailability = { [weak self] _ in self?.updateMenu() }
        engine.onWindowsOnOtherDesktops = { [weak self] count in
            self?.windowsOnOtherDesktops = count
            self?.updateMenu()
        }
        // Both arrive with every scan, mostly unchanged. The menu is rebuilt when it opens, so a
        // repeated value needs no rebuild; an open About window still gets its refresh.
        engine.onStatus = { [weak self] text in
            guard let self, self.statusText != text else { return }
            self.statusText = text
            self.updateMenu()
        }
        engine.onWindowCountChanged = { [weak self] count in
            guard let self, self.observedWindowCount != count || self.aboutWindow?.isVisible == true else { return }
            self.observedWindowCount = count
            self.updateMenu(observeSpaces: true)
        }
        engine.onRecoveryAvailabilityChanged = { [weak self] available in
            self?.canRecoverProfile = available
            self?.updateMenu()
        }
        engine.onUndoAvailabilityChanged = { [weak self] available in
            self?.canUndoRestore = available
            self?.updateMenu()
        }
        engine.onSavedSetupsChanged = { [weak self] setups in
            self?.savedSetups = setups
            self?.updateMenu()
        }
        startMonitoringSources()
        updateMenu()
        freezeMonitoring(topologyBreak: false); scheduleSettle()
    }

    private func startMonitoringSources() {
        spaceMetadataMonitor.resume()
        monitor = DisplayMonitor { [weak self] topologyBreak in
            // Display reconfiguration thread: do not call AX or NSScreen here.
            guard let self else { return }
            self.engine.noteDisplayEvent()
            self.freezeMonitoring(topologyBreak: topologyBreak)
            DispatchQueue.main.async { self.scheduleSettle() }
        }
        monitor.start()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.sourcesStoppedForTermination else { return }
                self.engine.noteDisplayEvent()
                self.freezeMonitoring(topologyBreak: false); self.scheduleSettle()
            })
        }
        notifications.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.sourcesStoppedForTermination else { return }
            let spaceEpoch = SpaceSession.noteChange()
            let environment = Displays.snapshot()
            TraceLog.write(TraceEvent.activeSpaceChanged(
                displays: environment.displays.count,
                scanningWindows: self.engine.scanningWindowCount(),
                observation: self.engine.observationTrace(
                    displayUUIDs: environment.displays.map(\.id),
                    environmentKey: environment.key,
                    spaceEpoch: spaceEpoch)))
            guard !self.engine.isRelocatingFullscreen else { return }
            self.engine.noteActiveSpaceChanged()
        })
        notifications.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, !self.sourcesStoppedForTermination else { return }
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self.lastActiveAppPID = app.processIdentifier
                if !self.engine.isRelocatingFullscreen {
                    self.engine.noteActiveSpaceChanged()
                }
            }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.sourcesStoppedForTermination else { return }
                self.engine.noteDisplayEvent()
                self.displaySampler.cancel(); self.freezeMonitoring(topologyBreak: false)
            })
        }
        notifications.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.sourcesStoppedForTermination else { return }
            self.engine.noteDisplayEvent()
            let snapshot = Displays.snapshot()
            self.freezeMonitoring(topologyBreak: !snapshot.isUsable)
            self.engine.observeSampling(snapshot)
            self.scheduleSettle()
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.sourcesStoppedForTermination else { return }
                self.engine.requestCapture()
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            guard let self, !self.sourcesStoppedForTermination else { return }
            self.engine.reconcile(Displays.snapshot()); self.updateMenu()
        }
        readinessTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.pollSystemReadiness()
        }
    }

    private func stopMonitoringSources() {
        sourcesStoppedForTermination = true
        displaySampler.cancel()
        timer?.invalidate(); timer = nil
        readinessTimer?.invalidate(); readinessTimer = nil
        monitor?.stop()
        for observer in notifications {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        notifications.removeAll()
        spaceMetadataMonitor.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReplyReady { return .terminateNow }
        if terminationInProgress { return .terminateLater }
        terminationInProgress = true
        statusMenu.items.forEach { $0.isEnabled = false }
        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.terminationReplyReady = true
                sender.reply(toApplicationShouldTerminate: true)
            case .failure(let error):
                self.terminationInProgress = false
                if self.sourcesStoppedForTermination {
                    self.sourcesStoppedForTermination = false
                    self.startMonitoringSources()
                    self.freezeMonitoring(topologyBreak: false)
                    self.scheduleSettle()
                }
                self.updateMenu()
                sender.reply(toApplicationShouldTerminate: false)
                self.showError("Could not finish quitting WindowHarbor", error: error)
            }
        }
        if let engine {
            engine.prepareForTermination(stopProducers: { [weak self] in
                self?.stopMonitoringSources()
            }, completion: completion)
        } else {
            // Startup may still be acquiring its lease. Its ready callback observes
            // terminationInProgress and cannot construct Engine after this request.
            ProfileWork.queue.async {
                DispatchQueue.main.async { completion(.success(())) }
            }
        }
        return .terminateLater
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        pollSystemReadiness()
        updateMenu()
    }

    private func pollSystemReadiness() {
        guard !sourcesStoppedForTermination else { return }
        let nowTrusted = AXIsProcessTrusted()
        guard nowTrusted != lastKnownTrusted else { return }
        lastKnownTrusted = nowTrusted
        observedWindowCount = nil
        TraceLog.write(TraceEvent.accessibilityTrustStatus(trusted: nowTrusted))
        if nowTrusted {
            statusText = "Monitoring windows"
            freezeMonitoring(topologyBreak: false)
            scheduleSettle()
        }
        updateMenu()
    }

    private func freezeMonitoring(topologyBreak: Bool = false) {
        TraceLog.write(TraceEvent.freeze())
        engine.freeze(topologyBreak: topologyBreak)
    }

    private func scheduleSettle() {
        guard !sourcesStoppedForTermination else { return }
        let generation = displaySampler.restart()
        TraceLog.write(TraceEvent.samplingScheduled(generation: generation))
        engine.observeSampling(Displays.snapshot())
        sample(generation: generation)
    }
    private func sample(generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.sourcesStoppedForTermination, self.displaySampler.run == generation else { return }
            let environment = Displays.snapshot()
            self.engine.observeSampling(environment)
            switch self.displaySampler.observe(run: generation, key: environment.key, usable: environment.isUsable) {
            case .superseded:
                return
            case .settled:
                TraceLog.write(TraceEvent.samplingStable(
                    generation: generation, displays: environment.displays.count,
                    usable: environment.isUsable,
                    observation: self.engine.observationTrace(
                        displayUUIDs: environment.displays.map(\.id),
                        environmentKey: environment.key,
                        spaceEpoch: SpaceSession.current)))
                self.engine.settle(environment)
            case .readAgain:
                self.sample(generation: generation)
            case .abandoned(let attempts):
                TraceLog.write(TraceEvent.samplingAbandoned(generation: generation, attempts: attempts))
                self.statusText = "Displays unstable — learning suspended"
                self.updateMenu()
            }
        }
    }

    private func updateStatusIcon() {
        let trusted = AXIsProcessTrusted()
        let symbolName: String
        let description: String
        if paused {
            symbolName = "pause.rectangle"
            description = "WindowHarbor (Paused)"
        } else if !trusted {
            symbolName = "exclamationmark.triangle"
            description = "WindowHarbor (Accessibility Required)"
        } else {
            symbolName = "rectangle.3.group"
            description = "WindowHarbor"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
    }

    private func windowCountDescription(trusted: Bool) -> String {
        guard trusted else { return "Unavailable (Accessibility required)" }
        guard let observedWindowCount else { return "Waiting for first scan" }
        return "\(observedWindowCount)\(paused ? " (paused)" : "")"
    }

    private func requestSpaceMetadata(in environment: Environment) {
        guard !terminationInProgress else { return }
        spaceMetadataMonitor.request(environment: environment) { [weak self] observation in
            self?.spaceMetadataDescription = SpaceMetadataMonitor.description(observation)
            self?.updateMenu()
        }
    }

    private func updateMenu(observeSpaces: Bool = false) {
        guard !terminationInProgress else { return }
        updateStatusIcon()
        statusMenu.removeAllItems()
        @discardableResult func add(_ title: String, _ action: Selector? = nil) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            if terminationInProgress { entry.isEnabled = false }
            statusMenu.addItem(entry); return entry
        }
        let trusted = AXIsProcessTrusted()
        let headerStatus: String
        if !trusted {
            headerStatus = "Accessibility permission required"
        } else {
            headerStatus = statusText
        }
        add(headerStatus).isEnabled = false
        if let notice = engine.spaceAvailability?.menuNotice {
            add(notice).isEnabled = false
        }
        let offerSave = AboutPanel.shouldOfferSave(status: headerStatus)
        if offerSave {
            add("Save Current Positions", #selector(saveNow)).isEnabled = trusted && !recoveringProfile
        }
        let environment = Displays.snapshot()
        let displayCount = environment.displays.count
        // Spaces metadata is shown only in About, so it is read only while About is open.
        if observeSpaces, aboutWindow?.isVisible == true { requestSpaceMetadata(in: environment) }
        let countDescription = windowCountDescription(trusted: trusted)
        add("\(displayCount) active displays").isEnabled = false
        let windowsItem = add("Windows: \(countDescription)")
        windowsItem.isEnabled = false
        windowsItem.toolTip = "Windows available to WindowHarbor. Windows on other Spaces may be unavailable."
        // Hidden when there is nothing to say; the notice above already covers unavailable reads.
        if engine.spaceAvailability?.state == .ready, trusted,
           let line = windowsOnOtherDesktops.flatMap(SpaceMenuText.otherDesktopsLine(count:)) {
            let otherItem = add(line)
            otherItem.isEnabled = false
            otherItem.toolTip = "Counted from the system's list of desktops. WindowHarbor only reads this; it does not move windows between desktops."
        }
        let setupsItem = add(savedSetups.map { "Saved Setups (\($0.count))…" } ?? "Saved Setups…",
                             #selector(showSavedSetups))
        setupsItem.isEnabled = savedSetups != nil
        setupsItem.toolTip = "Show the display setups that have a saved window layout."
        refreshSavedSetupsWindow(currentKey: environment.key)
        if let aboutWindow, aboutWindow.isVisible {
            AboutPanel.update(aboutWindow, status: statusText, displayCount: displayCount,
                              trusted: trusted, windowCountDescription: countDescription,
                              spaceMetadataDescription: spaceMetadataDescription,
                              canSavePositions: !recoveringProfile)
        }
        statusMenu.addItem(.separator())
        add("Restore This Setup Now", #selector(restoreNow)).isEnabled = trusted && !recoveringProfile
        add("Undo Last Geometry Restore", #selector(undoLastRestore)).isEnabled = trusted && canUndoRestore && !engine.isRelocatingFullscreen && !recoveringProfile
        if !offerSave {
            add("Save Current Positions", #selector(saveNow)).isEnabled = trusted && !recoveringProfile
        }
        add("Maximize Frontmost Window", #selector(maximizeFrontmost)).isEnabled = trusted && !recoveringProfile
        add(paused ? "Resume Automatic Mode" : "Pause Automatic Mode", #selector(togglePause)).isEnabled = !recoveringProfile
        statusMenu.addItem(.separator())
        if canRecoverProfile {
            add("Recover Saved Layouts from Backup…", #selector(recoverProfile))
        }
        add("Open Local Profiles Folder", #selector(openProfiles))
        add("Archive Diagnostic Logs…", #selector(archiveDiagnostics))
        statusMenu.addItem(.separator())
        let accessItem = add(
            trusted ? "Accessibility Access Granted" : "Grant Accessibility Access… (Required)",
            #selector(grantAccess)
        )
        accessItem.state = trusted ? .on : .off
        let login = add("Launch at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        statusMenu.addItem(.separator())
        add("About WindowHarbor…", #selector(showAbout))
        #if WINDOWHARBOR_SPARKLE_DEBUG
        let updateItem = add("Check for Updates…", #selector(checkForUpdates))
        updateItem.isEnabled = MainActor.assumeIsolated { applicationUpdater?.canCheckForUpdates ?? false }
        updateItem.toolTip = "Check for a new version, then download and install it with Sparkle."
        #endif
        add("Quit WindowHarbor", #selector(quit))
        if terminationInProgress { statusMenu.items.forEach { $0.isEnabled = false } }
    }
    #if WINDOWHARBOR_SPARKLE_DEBUG
    @objc private func checkForUpdates() {
        guard !terminationInProgress else { return }
        MainActor.assumeIsolated {
            guard let applicationUpdater, applicationUpdater.canCheckForUpdates else { return }
            NSApp.activate(ignoringOtherApps: true)
            applicationUpdater.checkForUpdates()
        }
    }
    #endif
    @objc private func showAbout() {
        guard !terminationInProgress else { return }
        NSApp.activate(ignoringOtherApps: true)
        aboutWindow?.close()

        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
        let buildNumber = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        let trusted = AXIsProcessTrusted()
        let environment = Displays.snapshot()
        let displays = environment.displays.count
        requestSpaceMetadata(in: environment)

        let window = AboutPanel.make(
            shortVersion: shortVersion, buildNumber: buildNumber,
            status: statusText, displayCount: displays, trusted: trusted,
            windowCountDescription: windowCountDescription(trusted: trusted),
            spaceMetadataDescription: spaceMetadataDescription, target: self,
            openProfiles: #selector(openProfilesFromAbout), close: #selector(closeAboutWindow),
            savePositions: #selector(saveNow), canSavePositions: !recoveringProfile)
        window.center()
        window.makeKeyAndOrderFront(nil)
        aboutWindow = window
    }

    @objc private func showSavedSetups() {
        guard !terminationInProgress else { return }
        guard let savedSetups else { return }
        NSApp.activate(ignoringOtherApps: true)
        setupsWindow?.close()
        let currentKey = Displays.snapshot().key
        let window = SavedSetupsPanel.make(setups: savedSetups, currentKey: currentKey, target: self,
                                           close: #selector(closeSavedSetupsWindow))
        shownSetups = (savedSetups, currentKey)
        window.center()
        window.makeKeyAndOrderFront(nil)
        setupsWindow = window
    }

    /// Rebuilds the open window only when its rows or the connected setup actually changed.
    private func refreshSavedSetupsWindow(currentKey: String) {
        guard let setupsWindow, setupsWindow.isVisible, let savedSetups else { return }
        if let shownSetups, shownSetups.setups == savedSetups, shownSetups.currentKey == currentKey { return }
        SavedSetupsPanel.update(setupsWindow, setups: savedSetups, currentKey: currentKey, target: self,
                                close: #selector(closeSavedSetupsWindow))
        shownSetups = (savedSetups, currentKey)
    }

    @objc private func closeSavedSetupsWindow() {
        guard !terminationInProgress else { return }
        setupsWindow?.close()
    }

    @objc private func openProfilesFromAbout() {
        guard !terminationInProgress else { return }
        openProfiles()
    }

    @objc private func closeAboutWindow() {
        guard !terminationInProgress else { return }
        aboutWindow?.close()
    }
    @objc private func grantAccess() {
        guard !terminationInProgress else { return }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        updateMenu()
    }
    @objc private func restoreNow() {
        guard !terminationInProgress else { return }
        engine.restoreNow(Displays.snapshot())
    }
    @objc private func undoLastRestore() {
        guard !terminationInProgress else { return }
        engine.undoLastRestore(Displays.snapshot())
    }
    @objc private func saveNow() {
        guard !terminationInProgress else { return }
        engine.requestCapture(manual: true)
    }
    @objc private func maximizeFrontmost() {
        guard !terminationInProgress else { return }
        engine.maximizeFrontmostWindow(Displays.snapshot(), preferredPID: lastActiveAppPID)
    }
    @objc private func togglePause() {
        guard !terminationInProgress else { return }
        paused.toggle(); engine.setPaused(paused)
        if !paused { freezeMonitoring(); scheduleSettle() }
        updateMenu()
    }
    @objc private func toggleLogin() {
        guard !terminationInProgress else { return }
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            updateMenu()
        } catch { showError("Could not update Launch at Login", error: error) }
    }
    private func showError(_ title: String, error: Error) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = error.localizedDescription
        alert.runModal()
    }
    @objc private func recoverProfile() {
        guard !terminationInProgress else { return }
        guard canRecoverProfile, !recoveringProfile else { return }
        let alert = NSAlert()
        alert.messageText = "Recover saved layouts from backup?"
        alert.informativeText = "The backup will be validated first. The current file will be preserved separately before replacement. No windows will be moved, and automatic mode will stay paused until you resume it."
        alert.addButton(withTitle: "Recover Backup")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        recoveringProfile = true
        paused = true
        updateMenu()
        engine.recoverProfileFromBackup { [weak self] result in
            guard let self else { return }
            self.recoveringProfile = false
            self.paused = true
            self.updateMenu()
            if case .failure(let error) = result { self.showError("Could not recover saved layouts", error: error) }
        }
    }

    @objc private func openProfiles() {
        guard !terminationInProgress else { return }
        ProfileFolder.prepareForOpening(at: Self.supportDirectoryURL) { [weak self] result in
            guard let self, !self.terminationInProgress else { return }
            switch result {
            case .success(let url): NSWorkspace.shared.open(url)
            case .failure(let error): self.showError("Could not open profiles", error: error)
            }
        }
    }
    @objc private func archiveDiagnostics() {
        guard !terminationInProgress else { return }
        let metadata = DiagnosticMetadata(
            timestamp: Date(),
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            accessibilityTrusted: AXIsProcessTrusted(),
            engineStatus: statusText,
            environment: Displays.snapshot()
        )
        let directoryURL = Self.supportDirectoryURL
        ProfileWork.queue.async { [weak self] in
            let result = Result {
                try DiagnosticArchiver.createArchive(in: directoryURL, metadata: metadata)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.terminationInProgress else { return }
                switch result {
                case .success(let zipURL):
                    self.statusText = "Local diagnostic archive created (contains identifiers): \(zipURL.lastPathComponent)"
                    self.updateMenu()
                    NSWorkspace.shared.activateFileViewerSelecting([zipURL])
                case .failure(let error):
                    self.showError("Could not archive diagnostic logs", error: error)
                }
            }
        }
    }
    private static var supportDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowHarbor", isDirectory: true)
    }
    @objc private func quit() {
        guard !terminationInProgress else { return }
        NSApp.terminate(nil)
    }
}

@main
enum WindowHarborApp {
    static func main() {
        if CommandLine.arguments.contains("--diagnose") {
            // Read-only smoke check: no observers, profile writes or window movement.
            print("WindowHarbor 0.1.0")
            print("Active logical displays: \(Displays.snapshot().displays.count)")
            print("Accessibility granted: \(AXIsProcessTrusted())")
            for line in SpaceDiagnosis.lines() { print(line) }
            return
        }
        if CommandLine.arguments.contains("--record-topology") {
            // Public display journal. No AppDelegate, engine, profile writes, or window movement.
            TopologyRecorder().run()
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
