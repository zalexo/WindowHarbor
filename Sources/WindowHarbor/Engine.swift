import AppKit
import ApplicationServices
import os
import HarborCore

/// Profile files, backups, and trace lines. Serial, off the accessibility queue and off main.
/// One queue so ProfileStore is never touched from two threads, and an older save cannot pass a newer one.
enum ProfileWork {
    static let queue = DispatchQueue(label: "app.windowharbor.profile", qos: .utility)
}

/// Invalidates in-flight work immediately from the display callback, without AX IPC.
final class Epoch {
    private let lock = NSLock()
    private var value = 0
    private var pause: (before: Int, after: Int)?
    func current() -> Int { lock.lock(); defer { lock.unlock() }; return value }
    func advance() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    /// As `advance`, remembering that nothing but a pause ended the epoch before.
    func advanceForPause() {
        lock.lock(); defer { lock.unlock() }
        pause = (value, value + 1)
        value += 1
    }
    /// Resuming freezes and settles anew, so work the pause interrupted is not to be finished.
    func forgetPause() { lock.lock(); defer { lock.unlock() }; pause = nil }
    /// The current epoch, when a pause is all that happened since `token`; nil otherwise.
    func currentIfOnlyPaused(since token: Int) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let pause, pause.before == token, pause.after == value else { return nil }
        return value
    }
}

enum ProfileRecoveryError: Error, LocalizedError {
    case notNeeded, alreadyRunning
    var errorDescription: String? {
        switch self {
        case .notNeeded: return "Recovery is available only after a profile read failure."
        case .alreadyRunning: return "Profile recovery is already running."
        }
    }
}

enum EngineTerminationError: Error, LocalizedError {
    case busy
    case profileSaveFailed(Int)

    var errorDescription: String? {
        switch self {
        case .busy: return "WindowHarbor is finishing a display transition or profile operation. Please try again when it has finished."
        case .profileSaveFailed(let code):
            return "A profile write failed (error \(code)). WindowHarbor is still running; the previous saved data was preserved. Resolve the write error and save successfully before trying again."
        }
    }
}

final class Engine {
    /// Window observation IPC only. Serial; never concurrent. Does not read or write the profile file.
    let queue = DispatchQueue(label: "app.windowharbor.accessibility", qos: .utility)
    private let epoch = Epoch()
    /// Invalidates older Save/Maximize confirmations when Undo establishes a new intent.
    private let confirmationEpoch = Epoch()
    private let registry: WindowRegistry
    private let accessibilityTrusted: () -> Bool
    private let trace: (TraceEvent) -> Void
    private let now: () -> Date
    private let fullscreenAX: FullscreenAX
    private let scheduleFullscreen: (DispatchQueue, TimeInterval, @escaping () -> Void) -> Void
    /// Every other delay of the Engine. Tests put virtual time here.
    private let scheduleWork: (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void
    /// Process launches running now, of any activation policy. Read on `queue`; no AX IPC.
    private let runningLaunches: () -> [ProcessLaunch]
    /// Display ids from the last loaded or successfully saved profile. Safe to read off the AX queue.
    private let placementDisplayIDsByKey = OSAllocatedUnfairLock<[String: [String]]>(initialState: [:])
    private let relocatingLock = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private let store: ProfileStore
    private let profileQueue: DispatchQueue
    /// Last load or successful save. Mutated only on `queue`. A failed save does not assign this.
    private var database = ProfileDatabase()
    /// Newest snapshot handed to `store.save`, until that save settles. The next capture merges onto
    /// this so a newer snapshot includes an older in-flight merge. Restore keeps using `database`.
    private var pendingDatabase: ProfileDatabase?
    private var saveSerial = 0
    private var appliedSaveSerial = 0
    /// Manual confirm of positions that already match an in-flight snapshot. Honored only if that save,
    /// or a newer one chained from it, succeeds.
    private var quarantineConfirm: (serial: Int, key: String, sessionIDs: Set<UUID>, epoch: Int, confirmation: Int)?
    /// A capture saw the same placements as an in-flight snapshot and did not enqueue another save.
    /// If that save fails, one ordinary capture is requested so the observation is not dropped.
    private var skippedWhileSaving = false
    private var profileReady = false
    private var waitingForProfile: [() -> Void] = []
    private var deferredCapture: (manual: Bool, token: Int, confirmation: Int?)?
    private var environment: Environment?
    private var gate = LearningGate()
    private var restoreGate = OncePerKeyRestore()
    private var undoBuffer = RestoreUndoBuffer()
    private var spaceTracker = WindowSpaceTracker()
    private var paused = false
    private let stopping = OSAllocatedUnfairLock(initialState: false)
    private var terminationReady = false
    private var terminationWaiters: [(Result<Void, Error>) -> Void] = []
    private var lastSaveErrorCode: Int?
    private var isStopping: Bool { stopping.withLock { $0 } }
    private var loadFailed = false
    private var recoveryInProgress = false
    private var pendingCapture: DispatchWorkItem?
    private var pendingVerification: DispatchWorkItem?
    private var pendingVerificationWindows: [(window: LiveWindow, target: Frame)] = []
    private var undoProtectedWindows: [String: Set<UUID>] = [:]
    private var failedWindows: [String: Set<UUID>] = [:]
    private var unresolvedRebindWindows: [String: Set<UUID>] = [:]
    /// Saved entries bound to their window too late to restore: the next admitted reading
    /// of each is learned where it stands, even fullscreen on another display. Cleared with the
    /// settle state at every topology break.
    private var lateBoundWindows: [String: Set<UUID>] = [:]
    /// Fullscreen state changes of windows whose restore failed; see `FullscreenToggleEvidence`.
    private var fullscreenToggles = FullscreenToggleEvidence()
    /// An application's only window replaced by a new one; see `WindowSuccession`.
    private var windowSuccession = WindowSuccession()
    /// Old session ID → identity of the window that replaced it, until the saved rows can be
    /// renamed: not while a snapshot is being saved, as rebinding waits too.
    private var pendingSuccessions: [UUID: WindowIdentity] = [:]
    /// Old → new session IDs renamed by the latest scan, so that a restore pass started before the
    /// scan targets the renamed rows.
    private var successionsInLastScan: [UUID: UUID] = [:]
    private var hasUnsavedRebind = false
    /// The snapshot being saved carries such a rebind. If the save fails, the flag above is set
    /// again: `database` already holds the rebind, so comparing placements would not show it.
    private var savingRebind = false
    private var hasObservedTopologyChange = false
    private var hasCompletedInitialTrustedSettle = false
    private var restoreProgress: RestoreProgress?
    /// Commands may start with an element not yet seen by the registry. Transfer protection
    /// to its live UUID on the next scan, without treating the element as durable identity.
    private var unverifiedCommandElements: [AXUIElement] = []
    private var fullscreenOperations = FullscreenOperations()
    private var activeFullscreenRelocations: Int { fullscreenOperations.count }
    var onRecoveryAvailabilityChanged: ((Bool) -> Void)?
    var onStatus: ((String) -> Void)?
    var onWindowCountChanged: ((Int) -> Void)?
    var onUndoAvailabilityChanged: ((Bool) -> Void)?
    /// Display names and row counts of the last loaded or successfully saved profile database.
    var onSavedSetupsChanged: (([SavedSetupSummary]) -> Void)?
    /// Called on main once the launch check of the Space source has finished.
    var onSpaceAvailability: ((SpaceAvailability) -> Void)?
    /// Called on main with the number of windows on other desktops, or nil when reads are
    /// unavailable or failed. Called only when the value changes.
    var onWindowsOnOtherDesktops: ((Int?) -> Void)?
    private let spaceSource: SpaceSource?
    private let hiddenDiscoveryDisabled: Bool
    /// Engine.queue only. True once the launch check said ready, the switch is off and the call exists.
    private var hiddenDiscoveryReady = false
    /// Engine.queue only. Set at settle; the next scan searches again even for numbers tried before.
    private var hiddenDiscoveryForce = false
    private let bootTime: () -> Date?
    /// Engine.queue only. The desktops of the latest stable read, with the boot time; set by each
    /// `observeWindowSpaces` and read by the learning write of the same capture. Nil when there is
    /// no read, it is unstable, or the boot time is unknown.
    private var spaceLayoutForWrite: SpaceLayout?
    /// Engine.queue only. The latest read, for summary lines and for map-change traces.
    private var spaceSummary: SpaceTraceSummary?
    private var lastSpaceMap: SpaceMap?
    /// Engine.queue only. Fullscreen Spaces moved while the displays stayed put; learning takes
    /// such a move as the user's (see `SteadySpaceMoves`).
    private var steadySpaceMoves = SteadySpaceMoves()
    /// Display events seen so far: reconfiguration, sleep and wake. Any thread.
    private let displayEventCount = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    /// Engine.queue only. The display event count at the first trusted settle of this launch.
    /// While it still holds, the first admitted reading of each window is taken as it stands,
    /// fullscreen display included: what is on screen when WindowHarbor starts is the layout.
    private var launchAcceptanceMark: UInt64?
    /// Engine.queue only. Windows whose first admitted reading of this launch was taken.
    private var launchReadSessions: Set<UUID> = []
    private var publishedOtherDesktops: Int??
    private let spaceAvailabilityLock = OSAllocatedUnfairLock<SpaceAvailability?>(initialState: nil)
    /// Nil until the launch check finishes, and always nil without a Space source.
    var spaceAvailability: SpaceAvailability? { spaceAvailabilityLock.withLock { $0 } }

    var isRelocatingFullscreen: Bool {
        relocatingLock.withLock { $0 } == epoch.current()
    }

    /// Thread-safe. Called for every display reconfiguration, sleep and wake, before anything
    /// else reacts. A Space move seen across such an event is never taken as the user's.
    func noteDisplayEvent() {
        displayEventCount.withLock { $0 &+= 1 }
    }

    private var displayEvents: UInt64 { displayEventCount.withLock { $0 } }

    private var learnedDatabase: ProfileDatabase { pendingDatabase ?? database }
    /// Accessibility queue only. Baselines of fullscreen windows read by admitted captures.
    private var fullscreenMoves = FullscreenMoveEvidence()

    init(profileURL: URL? = nil, writerLease: ProfileWriterLease? = nil,
         profileQueue: DispatchQueue = ProfileWork.queue,
         registry: WindowRegistry = AccessibilityRegistry(),
         accessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
         trace: @escaping (TraceEvent) -> Void = TraceLog.write,
         now: @escaping () -> Date = Date.init,
         fullscreenAX: FullscreenAX = FullscreenAX(),
         scheduleFullscreen: @escaping (DispatchQueue, TimeInterval, @escaping () -> Void) -> Void = {
             queue, delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work)
         },
         scheduleWork: @escaping (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void = {
             queue, delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work)
         },
         runningLaunches: @escaping () -> [ProcessLaunch] = {
             NSWorkspace.shared.runningApplications.compactMap { app in
                 app.launchDate.map { ProcessLaunch(processID: app.processIdentifier, launchDate: $0) }
             }
         },
         spaceSource: SpaceSource? = nil,
         spaceReadsDisabled: Bool = false,
         hiddenDiscoveryDisabled: Bool = false,
         spaceMarkerStore: SpaceReadMarkerStore? = nil,
         bootTime: @escaping () -> Date? = SystemBootTime.current) {
        self.profileQueue = profileQueue
        self.bootTime = bootTime
        self.spaceSource = spaceSource
        self.hiddenDiscoveryDisabled = hiddenDiscoveryDisabled
        self.runningLaunches = runningLaunches
        self.registry = registry
        self.accessibilityTrusted = accessibilityTrusted
        self.trace = trace
        self.now = now
        self.fullscreenAX = fullscreenAX
        self.scheduleFullscreen = scheduleFullscreen
        self.scheduleWork = scheduleWork
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowHarbor", isDirectory: true)
        store = ProfileStore(url: profileURL ?? folder.appendingPathComponent("profiles.json"), writerLease: writerLease)
        registry.onChange = { [weak self] element, notification in
            guard let self else { return }
            self.queue.async {
                guard !self.isStopping else { return }
                if notification == kAXUIElementDestroyedNotification {
                    self.registry.forget(element)
                    self.unverifiedCommandElements.removeAll { CFEqual($0, element) }
                    self.pendingVerificationWindows.removeAll { CFEqual($0.window.element, element) }
                }
                self.requestCapture()
            }
        }
        queue.async {
            self.registry.configureMessagingTimeout()
        }
        let store = self.store
        self.profileQueue.async { [weak self] in
            let loaded: ProfileDatabase?
            do {
                let db = try store.load()
                loaded = db
                trace(TraceEvent.loadSucceeded(profileCount: db.profiles.count))
            } catch {
                loaded = nil
                trace(TraceEvent.loadFailed(errorCode: (error as NSError).code))
            }
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                if let loaded {
                    self.installLoadedDatabase(loaded)
                } else {
                    self.loadFailed = true
                    self.status(Self.loadFailedStatus)
                }
                self.markProfileReady()
                self.notifyRecoveryAvailability()
            }
        }
        if let spaceSource {
            // One availability read at launch, nothing during capture or restore.
            let check = SpaceReadCheck(source: spaceSource, marker: spaceMarkerStore ?? FileSpaceReadMarkerStore.standard,
                                       ioQueue: profileQueue, disabled: spaceReadsDisabled)
            check.run(readQueue: queue) { [weak self] availability in
                guard let self else { return }
                self.spaceAvailabilityLock.withLock { $0 = availability }
                self.trace(TraceEvent.spaceSource(state: availability.state, missing: availability.missingSymbols))
                if availability.state == .ready {
                    // Only now does the registry link windows to their numbers.
                    self.registry.enableWindowNumbers()
                    if let available = self.registry.directWindowNumberAvailable {
                        self.trace(TraceEvent.windowNumberSource(ready: available))
                    }
                    if !self.hiddenDiscoveryDisabled {
                        let ready = self.registry.enableHiddenDiscovery()
                        self.hiddenDiscoveryReady = ready
                        self.trace(TraceEvent.hiddenDiscoverySource(ready: ready))
                    }
                }
                DispatchQueue.main.async { [weak self] in self?.onSpaceAvailability?(availability) }
            }
        }
    }

    private func installLoadedDatabase(_ loaded: ProfileDatabase) {
        var deduplicated = loaded
        var changed = false
        for (key, var profile) in deduplicated.profiles {
            let placements = WindowMatcher.deduplicatePlacements(profile.placements)
            if placements != profile.placements {
                profile.placements = placements
                deduplicated.profiles[key] = profile
                changed = true
            }
        }
        database = deduplicated
        hasUnsavedRebind = changed
        savingRebind = false
        rememberPlacementDisplayIDs(deduplicated)
        notifySavedSetups()
    }

    /// Closes admission on AX, drains accepted IO and its acknowledgements, then replies
    /// on main. Never captures or saves an extra snapshot. The lease stays held until exit.
    func prepareForTermination(stopProducers: @escaping () -> Void = {},
                               completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            if self.terminationReady {
                DispatchQueue.main.async { completion(.success(())) }
                return
            }
            if self.isStopping {
                self.terminationWaiters.append(completion)
                return
            }
            guard self.profileReady, !self.gate.isTransitioning,
                  self.activeFullscreenRelocations == 0, !self.recoveryInProgress else {
                DispatchQueue.main.async { completion(.failure(EngineTerminationError.busy)) }
                return
            }
            let wasPaused = self.paused
            self.terminationWaiters = [completion]
            self.stopping.withLock { $0 = true }
            self.paused = true
            _ = self.epoch.advance()
            _ = self.confirmationEpoch.advance()
            self.pendingCapture?.cancel()
            self.pendingCapture = nil
            self.cancelPendingVerification()
            self.deferredCapture = nil
            self.waitingForProfile.removeAll()
            self.registry.stopObserving()
            // A busy refusal never disturbs event sources. Accepted termination
            // stops producers on main, then drains IO, AX acknowledgements and trace IO.
            DispatchQueue.main.async {
                stopProducers()
                self.profileQueue.async {
                    self.queue.async {
                        let errorCode = self.lastSaveErrorCode
                        self.profileQueue.async {
                            self.queue.async {
                                let result: Result<Void, Error>
                                if let code = errorCode {
                                    result = .failure(EngineTerminationError.profileSaveFailed(code))
                                    self.paused = wasPaused
                                    self.stopping.withLock { $0 = false }
                                } else {
                                    self.terminationReady = true
                                    result = .success(())
                                }
                                let callbacks = self.terminationWaiters
                                self.terminationWaiters.removeAll()
                                DispatchQueue.main.async { callbacks.forEach { $0(result) } }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Called on `queue` after `database` changes. Presentation data only; no AX or file IO.
    private func notifySavedSetups() {
        let summaries = SavedSetupSummary.summaries(from: database)
        DispatchQueue.main.async { [weak self] in self?.onSavedSetupsChanged?(summaries) }
    }

    private func notifyRecoveryAvailability() {
        let available = loadFailed && !recoveryInProgress
        DispatchQueue.main.async { [weak self] in self?.onRecoveryAvailabilityChanged?(available) }
    }

    /// Explicit file recovery, never window restore. UI confirms before invoking this action.
    func recoverProfileFromBackup(completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.isStopping else {
                DispatchQueue.main.async { completion(.failure(EngineTerminationError.busy)) }
                return
            }
            self.runWhenProfileReady { [weak self] in
                guard let self else { return }
                guard !self.recoveryInProgress else {
                    DispatchQueue.main.async { completion(.failure(ProfileRecoveryError.alreadyRunning)) }; return
                }
                guard self.loadFailed else {
                    DispatchQueue.main.async { completion(.failure(ProfileRecoveryError.notNeeded)) }; return
                }
                self.recoveryInProgress = true
                self.paused = true
                _ = self.epoch.advance()
                _ = self.confirmationEpoch.advance()
                self.fullscreenOperations.cancelAll()
                self.relocatingLock.withLock { $0 = nil }
                self.pendingCapture?.cancel()
                self.deferredCapture = nil
                self.cancelPendingVerification()
                self.undoBuffer.clear()
                self.notifyUndoAvailability()
                self.restoreProgress = nil
                self.restoreGate.noteTopologyBreak()
                self.lateBoundWindows.removeAll()
                self.quarantineConfirm = nil
                self.notifyRecoveryAvailability()
                let generation = self.gate.begin()
                self.status("Validating profile backup — automatic mode paused")
                let store = self.store
                self.profileQueue.async { [weak self] in
                    let result = Result { try store.restoreFromBackup() }
                    self?.queue.async { [weak self] in
                        guard let self else { return }
                        // Topology may change during disk work. Apply the verified database anyway,
                        // keeping automatic mode paused and doing no AX work against that topology.
                        self.paused = true
                        self.recoveryInProgress = false
                        switch result {
                        case .success(let database):
                            self.installLoadedDatabase(database)
                            self.pendingDatabase = nil
                            self.skippedWhileSaving = false
                            self.unresolvedRebindWindows.removeAll()
                            self.loadFailed = false
                            self.trace(TraceEvent.loadSucceeded(profileCount: database.profiles.count))
                            self.status("Backup recovered — automatic mode paused; resume when ready")
                        case .failure(let error):
                            self.trace(TraceEvent.loadFailed(errorCode: (error as NSError).code))
                            self.status("Backup recovery failed — profile preserved; automatic mode paused")
                        }
                        _ = self.gate.finish(generation: generation, now: self.now())
                        self.notifyRecoveryAvailability()
                        DispatchQueue.main.async { completion(result.map { _ in () }) }
                    }
                }
            }
        }
    }

    /// Runs inside the scan, on this queue, and only for processes that have a
    /// listed window on a hidden desktop that no element is linked to. The wanted set is the same one the
    /// `unregisteredHidden` count of the read line uses, less processes without a bundle identifier, which
    /// the scan never registers. The registry keeps a resume cursor per process and spends one small slice
    /// of time per call; this function only decides which numbers are wanted.
    private func discoverHiddenWindows(observation: TraceObservation) -> [LiveWindow] {
        let force = hiddenDiscoveryForce
        hiddenDiscoveryForce = false
        guard hiddenDiscoveryReady, spaceReadsReady, let source = spaceSource else { return [] }
        let link = registry.windowLinkSummary()
        guard !link.unlinkedOwners.isEmpty else { return [] }
        guard let map = currentSpaceMap(source) else {
            // No trustworthy map in this scan: keep the settle's request for the next one.
            hiddenDiscoveryForce = force
            return []
        }
        var wanted: [Int32: Set<UInt32>] = [:]
        for number in link.unlinkedOwners.keys.sorted().prefix(Self.spaceCallCap) {
            guard let pid = link.unlinkedOwners[number], let ids = source.spaces(ofWindow: number),
                  WindowSpaceResolution.reading(spaceIDs: ids, in: map).visibility == .hidden else { continue }
            wanted[pid, default: []].insert(number)
        }
        guard !wanted.isEmpty else { return [] }
        let outcome = registry.discoverHiddenWindows(wanted: wanted, force: force)
        if let summary = outcome.summary { trace(TraceEvent.hiddenDiscovery(summary, observation: observation)) }
        return outcome.added
    }

    /// Publish the last completed observation independently of saves/status messages.
    /// Called only on the existing serial AX queue; UI reads no AX and starts no scan.
    private func scanWindows(observation: TraceObservation) -> [LiveWindow] {
        var live = registry.scan(observation: observation)
        live += discoverHiddenWindows(observation: observation)
        let count = Set(live.map { $0.identity.sessionID }).count
        DispatchQueue.main.async { [weak self] in self?.onWindowCountChanged?(count) }
        return live
    }

    private func status(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onStatus?(message) }
    }

    private func notifyUndoAvailability() {
        let available = undoBuffer.canUndo
        DispatchQueue.main.async { [weak self] in self?.onUndoAvailabilityChanged?(available) }
    }

    /// Thread-safe; invoked before asking AppKit for the new screen configuration.
    func freeze(topologyBreak: Bool = false) {
        guard !isStopping else { return }
        if !topologyBreak && isRelocatingFullscreen {
            return
        }
        _ = epoch.advance() // Immediately invalidates the epoch-tagged relocation flag.
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.restoreProgress = nil
            self.fullscreenOperations.cancelAll()
            self.relocatingLock.withLock { $0 = nil }
            if topologyBreak {
                if self.hasCompletedInitialTrustedSettle {
                    self.hasObservedTopologyChange = true
                }
                self.restoreGate.noteTopologyBreak()
                self.lateBoundWindows.removeAll()
            }
            self.gate.begin()
            self.pendingCapture?.cancel()
            self.cancelPendingVerification()
            self.undoBuffer.clear()
            self.notifyUndoAvailability()
            self.status("Waiting for displays to settle…")
        }
    }

    /// Breaks the active restore key if any observed display sample is unusable or differs from the active key.
    func observeSampling(_ candidate: Environment) {
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            if !candidate.isUsable || (self.restoreGate.activeKey != nil && self.restoreGate.activeKey != candidate.key) {
                if self.hasCompletedInitialTrustedSettle {
                    self.hasObservedTopologyChange = true
                }
                self.restoreGate.noteTopologyBreak()
                self.lateBoundWindows.removeAll()
            }
        }
    }

    /// Invoked when the user switches Spaces or activates an application on another Space/display.
    /// Does not freeze display topology or spam 3-second display sampling; instead schedules a quick
    /// check so any pending windows newly visible on the active Space are restored in place (even
    /// during the initial post-settle learning cooldown) and new window positions are learned naturally.
    func noteActiveSpaceChanged() {
        let token = epoch.current()
        queue.async { [weak self] in
            guard let self, !self.isStopping,
                  !self.paused,
                  !self.loadFailed,
                  !self.isRelocatingFullscreen,
                  self.epoch.current() == token,
                  self.environment != nil else {
                return
            }
            self.requestCapture(manual: false, delay: 0.35)
        }
    }

    func setPaused(_ value: Bool) {
        guard !isStopping else { return }
        if value {
            epoch.advanceForPause() // Immediately invalidates the epoch-tagged relocation flag.
        } else {
            epoch.forgetPause()
        }
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.paused = value
            if value {
                self.restoreProgress = nil
                // A cancelled fullscreen operation never reaches the step that reopens the gate.
                // Left closed, it would refuse Save, Restore and Quit until automatic mode resumes.
                if self.activeFullscreenRelocations > 0 {
                    _ = self.gate.finish(generation: self.gate.generation, now: self.now())
                }
                self.fullscreenOperations.cancelAll()
                self.relocatingLock.withLock { $0 = nil }
                self.cancelPendingVerification()
                self.undoBuffer.clear()
                self.notifyUndoAvailability()
            }
            self.status(value ? Self.pausedStatus : self.loadFailed ? Self.loadFailedStatus : "Monitoring windows")
        }
    }

    private static let pausedStatus = "Automatic learning and restore paused"
    private static let loadFailedStatus = "Profile read failed — file preserved"

    func settle(_ newEnvironment: Environment) {
        settle(newEnvironment, token: epoch.current(), afterPause: false)
    }

    /// A pause that lands while a settle is under way makes it stale, but the displays did settle.
    /// Finish that settle as a paused one: it takes the new setup and reopens the gate, and does not
    /// restore. A later display change advances the epoch again and wins.
    private func finishSettleIfOnlyPaused(_ environment: Environment, since token: Int) {
        guard let paused = epoch.currentIfOnlyPaused(since: token) else { return }
        settle(environment, token: paused, afterPause: true)
    }

    private func settle(_ newEnvironment: Environment, token: Int, afterPause: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            let displays = newEnvironment.displays.count
            guard self.epoch.current() == token else {
                self.trace(TraceEvent.settleResult(
                    epoch: token, generation: self.gate.generation, displays: displays,
                    outcome: .skippedStaleEpoch, profileHit: false,
                    observation: self.observation(for: newEnvironment)))
                self.finishSettleIfOnlyPaused(newEnvironment, since: token)
                return
            }
            guard newEnvironment.isUsable else {
                self.trace(TraceEvent.settleResult(
                    epoch: token, generation: self.gate.generation, displays: displays,
                    outcome: .skippedUnusable, profileHit: false,
                    observation: self.observation(for: newEnvironment)))
                return
            }
            self.runWhenProfileReady { [weak self] in
                guard let self else { return }
                let generation = self.gate.generation
                guard self.epoch.current() == token else {
                    self.trace(TraceEvent.settleResult(
                        epoch: token, generation: generation, displays: displays,
                        outcome: .skippedStaleEpoch,
                        profileHit: self.database.profiles[newEnvironment.key] != nil,
                        observation: self.observation(for: newEnvironment)))
                    self.finishSettleIfOnlyPaused(newEnvironment, since: token)
                    return
                }
                // Run after saves already queued, without holding the accessibility queue.
                // Restore then sees the last successful profile, not an in-flight snapshot.
                self.afterProfileSaves { [weak self] in
                    guard let self else { return }
                    let profileHit = self.database.profiles[newEnvironment.key] != nil
                    guard self.epoch.current() == token else {
                        self.trace(TraceEvent.settleResult(
                            epoch: token, generation: generation, displays: displays,
                            outcome: .skippedStaleEpoch, profileHit: profileHit,
                            observation: self.observation(for: newEnvironment)))
                        self.finishSettleIfOnlyPaused(newEnvironment, since: token)
                        return
                    }
                    let isInitialStartupSettle = (!self.hasCompletedInitialTrustedSettle && !self.hasObservedTopologyChange)
                    self.environment = newEnvironment
                    let trusted = self.accessibilityTrusted()
                    if isInitialStartupSettle, trusted, self.launchAcceptanceMark == nil {
                        self.launchAcceptanceMark = self.displayEvents
                    }
                    self.readSpaceMapForTrace(environment: newEnvironment)
                    self.hiddenDiscoveryForce = true
                    let trace = self.observation(for: newEnvironment)
                    self.trace(TraceEvent.settleStart(
                        epoch: token, generation: generation, displays: displays,
                        profileHit: profileHit, paused: self.paused,
                        loadFailed: self.loadFailed, trusted: trusted, observation: trace))
                    let outcome: TraceSettleOutcome
                    if self.paused || afterPause {
                        // Say why nothing happens instead of leaving "Waiting for displays to settle…".
                        self.status(self.loadFailed ? Self.loadFailedStatus : Self.pausedStatus)
                        outcome = .skippedPaused
                    } else if self.loadFailed {
                        self.status(Self.loadFailedStatus)
                        outcome = .skippedLoadFailed
                    } else if !trusted {
                        outcome = .skippedUntrusted
                    } else if let profile = self.database.profiles[newEnvironment.key] {
                        self.hasCompletedInitialTrustedSettle = true
                        let savedIDs = Set(
                            profile.placements
                                .filter { $0.mode == .floating || $0.mode == .maximized || $0.mode == .nativeFullScreen }
                                .map(\.window.sessionID)
                        )
                        if isInitialStartupSettle {
                            self.restoreGate.markAllRestored(
                                for: newEnvironment.key,
                                savedSessionIDs: savedIDs
                            )
                            let quarantined = self.failedWindows[newEnvironment.key]?.count ?? 0
                            self.trace(TraceEvent.restoreSkipped(
                                epoch: token, generation: generation, reason: .sameKey,
                                profileHit: true, quarantined: quarantined, observation: trace))
                            self.status("Monitoring windows")
                            outcome = .skippedSameKey
                        } else {
                            let isKeyChange = self.restoreGate.activeKey != newEnvironment.key
                            let pendingIDs = self.restoreGate.beginSettle(
                                for: newEnvironment.key,
                                savedSessionIDs: savedIDs,
                                at: self.now()
                            )
                            if isKeyChange || !pendingIDs.isEmpty {
                                self.restore(
                                    environment: newEnvironment,
                                    token: token,
                                    generation: generation,
                                    targetSessionIDs: pendingIDs
                                )
                                outcome = self.epoch.current() == token ? .restored : .skippedStaleEpoch
                            } else {
                                let quarantined = self.failedWindows[newEnvironment.key]?.count ?? 0
                                self.trace(TraceEvent.restoreSkipped(
                                    epoch: token, generation: generation, reason: .sameKey,
                                    profileHit: true, quarantined: quarantined, observation: trace))
                                self.status("Monitoring windows")
                                outcome = .skippedSameKey
                            }
                        }
                    } else {
                        self.hasCompletedInitialTrustedSettle = true
                        self.restoreGate.markAllRestored(for: newEnvironment.key)
                        self.status("New display setup — learning after cooldown")
                        outcome = .learningNew
                    }
                    self.trace(TraceEvent.settleResult(
                        epoch: token, generation: generation, displays: displays,
                        outcome: outcome, profileHit: profileHit, observation: trace))
                    guard self.epoch.current() == token else {
                        self.finishSettleIfOnlyPaused(newEnvironment, since: token)
                        return
                    }
                    if self.activeFullscreenRelocations == 0 {
                        self.gate.finish(generation: generation, now: self.now())
                        self.scheduleLearningCapture(token: token)
                    }
                }
            }
        }
    }

    /// The first capture after the learning cooldown. A new epoch, or a new gate generation
    /// when one is given, makes it stale.
    private func scheduleLearningCapture(token: Int, generation: Int? = nil) {
        scheduleWork(queue, 5.2, DispatchWorkItem { [weak self] in
            guard let self, self.epoch.current() == token,
                  generation == nil || self.gate.generation == generation else { return }
            self.capture(manual: false, token: token)
        })
    }

    func requestCapture(manual: Bool = false, delay: TimeInterval? = nil) {
        let token = epoch.current()
        let confirmation = manual ? confirmationEpoch.current() : nil
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.pendingCapture?.cancel()
            let work = DispatchWorkItem { [weak self] in
                // A started capture is no longer pending; a replaced one was cancelled and never runs.
                self?.pendingCapture = nil
                self?.capture(manual: manual, token: token, confirmation: confirmation)
            }
            self.pendingCapture = work
            let wait = delay ?? (manual ? 0 : 0.6)
            self.scheduleWork(self.queue, wait, work)
        }
    }

    /// Refresh visibleFrame on main for Dock/menu changes, without selecting a different profile.
    func reconcile(_ fresh: Environment) {
        queue.async { [weak self] in
            guard let self, !self.isStopping, self.environment?.key == fresh.key else { return }
            self.environment = fresh
            self.requestCapture()
        }
    }

    func restoreNow(_ fresh: Environment) {
        let token = epoch.current()
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.trace(TraceEvent.manualRestore(outcome: "requested"))
            self.runWhenProfileReady { [weak self] in
                guard let self else { return }
                let refusal = self.epoch.current() != token ? "displaysChanging"
                    : self.environment?.key != fresh.key ? "otherDisplays"
                    : self.gate.isTransitioning ? "restoreInProgress" : nil
                if let refusal {
                    self.trace(TraceEvent.manualRestore(outcome: "refused", reason: refusal))
                    self.status("Restore unavailable — wait for displays and restores to settle")
                    return
                }
                self.cancelPendingVerification()
                let generation = self.gate.begin()
                self.afterProfileSaves { [weak self] in
                    guard let self else { return }
                    guard self.epoch.current() == token else {
                        // Pause can land during the wait and does not open a new generation.
                        _ = self.gate.finish(generation: generation, now: self.now())
                        return
                    }
                    self.environment = fresh
                    self.restoreGate.noteTopologyBreak()
                    self.lateBoundWindows.removeAll()
                    let savedIDs = Set(
                        (self.database.profiles[fresh.key]?.placements ?? [])
                            .filter { $0.mode == .floating || $0.mode == .maximized || $0.mode == .nativeFullScreen }
                            .map(\.window.sessionID)
                    )
                    let pendingIDs = self.restoreGate.beginSettle(for: fresh.key, savedSessionIDs: savedIDs, at: self.now())
                    self.restore(environment: fresh, token: token, generation: generation, targetSessionIDs: pendingIDs)
                    guard self.epoch.current() == token else {
                        _ = self.gate.finish(generation: generation, now: self.now())
                        return
                    }
                    if self.activeFullscreenRelocations == 0 {
                        _ = self.gate.finish(generation: generation, now: self.now())
                        self.scheduleLearningCapture(token: token)
                    }
                }
            }
        }
    }

    func maximizeFrontmostWindow(_ fresh: Environment, preferredPID: pid_t? = nil) {
        let token = epoch.current()
        queue.async { [weak self] in
            guard let self, !self.isStopping, self.epoch.current() == token, !self.paused else { return }
            guard self.accessibilityTrusted() else { self.status("Accessibility permission required"); return }
            guard fresh.isUsable else { return }
            guard let element = self.fullscreenAX.focusedWindow(preferredPID) else {
                self.status("No frontmost window found to maximize"); return
            }
            guard let frame = self.fullscreenAX.frame(element), frame.isValid,
                  let display = fresh.display(for: frame),
                  let fullscreen = self.fullscreenAX.isFullscreen(element),
                  self.epoch.current() == token else {
                self.status("Maximize unavailable — window state unreadable"); return
            }
            guard let operation = self.beginFullscreenRelocationGate(token: token) else { return }
            self.protectCommandElement(element)
            if fullscreen {
                let accepted = self.fullscreenAX.setFullscreen(false, element)
                guard self.ownsFullscreenOperation(operation) else { return }
                guard accepted else {
                    self.finishMaximize(element: element, target: display,
                                        operation: operation, verified: false)
                    return
                }
                self.pollFrontmostFullscreenExitAndMaximize(element: element, display: display,
                    environment: fresh, operation: operation, attempt: 1)
            } else {
                var success = frame.approximatelyEquals(display.visibleFrame)
                for _ in 0..<2 where !success {
                    guard self.ownsFullscreenOperation(operation) else { return }
                    _ = self.fullscreenAX.setFrame(display.visibleFrame, element)
                    guard self.ownsFullscreenOperation(operation) else { return }
                    success = self.fullscreenAX.frame(element)?.approximatelyEquals(display.visibleFrame) == true
                }
                guard self.ownsFullscreenOperation(operation) else { return }
                guard success else {
                    self.finishMaximize(element: element, target: display,
                                        operation: operation, verified: false)
                    return
                }
                self.scheduleFinalStateReadback(element: element, target: display, environment: fresh,
                    mode: .maximized, operation: operation) { engine, verified in
                        engine.finishMaximize(element: element, target: display,
                                              operation: operation, verified: verified)
                    }
            }
        }
    }

    /// Returns windowed geometry without changing the saved layout, including later learning.
    /// Fullscreen/Space transitions are outside Undo's supported scope.
    func undoLastRestore(_ fresh: Environment) {
        let token = epoch.current()
        queue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.runWhenProfileReady { [weak self] in
                guard let self, self.epoch.current() == token else { return }
                guard !self.gate.isTransitioning else {
                    self.status("Wait for restoration to finish before Undo"); return
                }
                guard self.accessibilityTrusted() else {
                    self.status("Accessibility permission required"); return
                }
                guard fresh.isUsable, self.environment?.key == fresh.key else {
                    self.status("Nothing to undo for this setup"); return
                }
                guard let snapshot = self.undoBuffer.consume(forEnvironmentKey: fresh.key, currentEpoch: token) else {
                    self.notifyUndoAvailability()
                    self.status("Nothing to undo (window geometry only)"); return
                }
                self.notifyUndoAvailability()
                _ = self.confirmationEpoch.advance()
                self.quarantineConfirm = nil
                self.undoProtectedWindows[fresh.key, default: []].formUnion(snapshot.windows.map { $0.window.sessionID })
                self.pendingCapture?.cancel()
                self.cancelPendingVerification()
                self.restoreProgress = nil
                let generation = self.gate.begin()
                // Let earlier saves settle before moving anything; never wait for IO on this queue.
                self.afterProfileSaves { [weak self] in
                    self?.performUndoGeometry(snapshot, environment: fresh, token: token, generation: generation)
                }
            }
        }
    }

    private func performUndoGeometry(_ snapshot: RestoreUndoSnapshot, environment: Environment,
                                     token: Int, generation: Int) {
        guard epoch.current() == token, gate.generation == generation,
              self.environment?.key == environment.key else { return }
        defer {
            if epoch.current() == token { _ = gate.finish(generation: generation, now: now()) }
        }
        guard accessibilityTrusted() else { status("Accessibility permission required — saved layout protected"); return }
        let live = scanWindows(observation: observation(for: environment))
        let identities = live.map(\.identity)
        var reverted = 0, skipped = 0, failed = 0
        for entry in snapshot.windows {
            guard epoch.current() == token else { return }
            guard let match = WindowMatcher.match(entry.window, among: identities),
                  let window = live.first(where: { $0.identity.sessionID == match.sessionID }) else {
                skipped += 1; continue
            }
            let minimized = fullscreenAX.isMinimized(window.element)
            guard epoch.current() == token else { return }
            let fullscreen = fullscreenAX.isFullscreen(window.element)
            guard epoch.current() == token else { return }
            guard minimized == false, fullscreen == false else { skipped += 1; continue }
            var success = fullscreenAX.frame(window.element)?.approximatelyEquals(entry.frame) == true
            for _ in 0..<2 where !success {
                guard epoch.current() == token else { return }
                _ = fullscreenAX.setFrame(entry.frame, window.element)
                guard epoch.current() == token else { return }
                success = fullscreenAX.frame(window.element)?.approximatelyEquals(entry.frame) == true
            }
            guard epoch.current() == token else { return }
            if success { reverted += 1 } else { failed += 1 }
        }
        guard epoch.current() == token else { return }
        status("Undid geometry (\(reverted) reverted · \(skipped) skipped · \(failed) failed) — saved layout preserved; Save to accept")
    }

    private func capture(manual: Bool, token: Int, confirmation: Int? = nil) {
        guard !isStopping else { return }
        guard profileReady else {
            deferredCapture = (manual || deferredCapture?.manual == true, token,
                               manual ? confirmation : deferredCapture?.confirmation)
            return
        }
        let generation = gate.generation
        let displays = environment?.displays.count ?? 0
        let base = learnedDatabase
        let quarantined = environment.map { failedWindows[$0.key]?.count ?? 0 } ?? 0
        let profileHit = environment.map { base.profiles[$0.key] != nil } ?? false
        func skip(_ reason: TraceCaptureReason) {
            self.trace(TraceEvent.capture(
                outcome: .skipped, reason: reason, manual: manual, epoch: token,
                generation: generation, displays: displays, updates: 0,
                quarantined: quarantined, profileHit: profileHit,
                observation: self.observation(for: self.environment)))
        }
        guard !loadFailed else {
            skip(.loadFailed)
            if manual { status("Save unavailable — saved layouts could not be read; file preserved") }
            return
        }
        guard !paused || manual else { skip(.paused); return }
        guard self.accessibilityTrusted() else { skip(.untrusted); return }
        guard epoch.current() == token else { skip(.staleEpoch); return }
        guard !manual || confirmation == confirmationEpoch.current() else { skip(.staleConfirmation); return }
        guard let environment else { skip(.noEnvironment); return }
        guard environment.isUsable else { skip(.unusable); return }
        let permission = gate.capturePermission(
            at: self.now(), manual: manual,
            hasPendingRestore: !restoreGate.pending(for: environment.key).isEmpty,
            isRelocating: activeFullscreenRelocations > 0 || isRelocatingFullscreen)
        guard permission != .blocked else {
            skip(.gateClosed)
            if manual { status("Save unavailable — wait for displays and restores to settle") }
            return
        }
        let canLearnNow = permission == .learn
        let live = scanWindows(observation: observation(for: environment))
        for window in live where unverifiedCommandElements.contains(where: { CFEqual($0, window.element) }) {
            failedWindows[environment.key, default: []].insert(window.identity.sessionID)
            unverifiedCommandElements.removeAll { CFEqual($0, window.element) }
        }
        guard let trackedBySession = observeWindowSpaces(live: live, in: environment, token: token) else {
            skip(.staleEpoch)
            return
        }
        _ = rebindSavedProfileIfNeeded(
            environment: environment,
            live: live,
            tracked: trackedBySession, token: token
        )
        let currentBase = learnedDatabase
        if !manual, let existingProfile = database.profiles[environment.key] {
            let pendingIDs = restoreGate.pending(for: environment.key)
            let identities = live.map(\.identity)
            if !pendingIDs.isEmpty {
                let hasLivePendingWindow = existingProfile.placements.contains { placement in
                    guard pendingIDs.contains(placement.window.sessionID),
                          placement.mode == .floating || placement.mode == .maximized || placement.mode == .nativeFullScreen,
                          environment.displays.contains(where: { $0.id == placement.displayID }),
                          let match = WindowMatcher.match(placement.window, among: identities),
                          let obs = trackedBySession[match.sessionID],
                          obs.minimized == false else {
                        return false
                    }
                    // The same rule as the restore loop: a window it would only defer does not
                    // count, or capture would start a restore every 5.2 s and keep learning closed.
                    guard SpaceRestorePolicy.mayRestoreNow(
                        facts: obs.restoreFacts, axFullScreen: obs.axFullScreen,
                        savedDisplayID: placement.displayID) else { return false }
                    if placement.mode == .nativeFullScreen {
                        return obs.axFullScreen != nil
                    }
                    return obs.axFullScreen == false || (obs.axFullScreen == true && obs.displayID != placement.displayID)
                }
                if hasLivePendingWindow {
                    let restoreGen = gate.begin()
                    restore(
                        environment: environment,
                        token: token,
                        generation: restoreGen,
                        targetSessionIDs: pendingIDs,
                        preScannedLive: live,
                        preScannedSpaces: trackedBySession
                    )
                    guard epoch.current() == token else {
                        // A pause can land during the pass and opens no new generation.
                        gate.finish(generation: restoreGen, now: self.now())
                        return
                    }
                    if activeFullscreenRelocations == 0 {
                        gate.finish(generation: restoreGen, now: self.now())
                        scheduleLearningCapture(token: token)
                    }
                    return
                }
            }
        }
        guard canLearnNow else { skip(.gateClosed); return }
        var profile = currentBase.profiles[environment.key] ?? Profile(environment: environment)
        var readings: [PlacementReading] = []
        // Windows whose restore failed are read too, but only as evidence of a change by the user.
        var quarantinedReadings: [PlacementReading] = []
        for window in live {
            guard epoch.current() == token else { skip(.staleEpoch); return }
            if !manual && unresolvedRebindWindows[environment.key, default: []].contains(window.identity.sessionID) { continue }
            let quarantined = !manual && failedWindows[environment.key, default: []].contains(window.identity.sessionID)
            if !manual && undoProtectedWindows[environment.key, default: []].contains(window.identity.sessionID) { continue }
            if !manual && restoreGate.isPending(window.identity.sessionID, for: environment.key) { continue }
            guard let obs = trackedBySession[window.identity.sessionID],
                  obs.minimized == false,
                  let frame = obs.frame,
                  let displayID = obs.displayID,
                  let display = environment.displays.first(where: { $0.id == displayID }) else {
                // No display intersection: leave a stored placement display id untouched.
                continue
            }
            let reading = PlacementReading(
                window: window.identity, axFullScreen: obs.axFullScreen,
                displayID: display.id, frame: frame, visibleFrame: display.visibleFrame,
                space: obs.spaceEvidence)
            if quarantined { quarantinedReadings.append(reading) } else { readings.append(reading) }
        }
        guard epoch.current() == token else { skip(.staleEpoch); return }
        guard gate.capturePermission(at: self.now(), manual: manual, hasPendingRestore: false,
                                    isRelocating: activeFullscreenRelocations > 0 || isRelocatingFullscreen) == .learn else {
            skip(.gateClosed); return
        }
        let pendingForLearning = manual ? Set<UUID>() : restoreGate.pending(for: environment.key)
        // Only admitted automatic readings are evidence. Held, quarantined and pending windows
        // are not among them, so they lose their baseline instead of counting as moved later.
        // Manual Save accepts every readable display by itself: its readings become baselines
        // and never confirm a move.
        let moveScope = FullscreenMoveEvidence.Scope(
            environmentKey: environment.key, epoch: token, generation: gate.generation)
        let movedWhileStable: Set<UUID>
        var movedWithSpace: Set<UUID> = []
        var takenAtLaunch: Set<UUID> = []
        var releasedByUser: Set<UUID> = []
        var learnedAfterLateMatch: Set<UUID> = []
        if manual {
            fullscreenMoves.rebase(readings, scope: moveScope)
            movedWhileStable = []
        } else {
            let evidence = readings + quarantinedReadings
            // A fullscreen Space the map saw moving while the displays stayed put is the user's
            // move too, even when it happened before the first window reading of this scope.
            movedWithSpace = Set(evidence.filter { steadySpaceMoves.confirms($0) }.map(\.window.sessionID))
            // What stands on screen when WindowHarbor starts is the layout, whatever was saved
            // before: the first reading of each window counts until the displays change.
            if let mark = launchAcceptanceMark, displayEvents == mark {
                takenAtLaunch = LaunchLayout.taken(readings, alreadyRead: launchReadSessions)
                launchReadSessions.formUnion(readings.map(\.window.sessionID))
            }
            let moved = fullscreenMoves.observe(evidence, scope: moveScope)
            // A failed window stays unlearned until the user changes it: turns fullscreen on or
            // off, or moves it as above. Then it is learned where it stands.
            let toggled = fullscreenToggles.observe(quarantinedReadings, scope: moveScope)
            let userChanged = moved.union(movedWithSpace).union(toggled)
            for reading in quarantinedReadings where userChanged.contains(reading.window.sessionID) {
                failedWindows[environment.key]?.remove(reading.window.sessionID)
                releasedByUser.insert(reading.window.sessionID)
                readings.append(reading)
                self.trace(TraceEvent.windowKept(phase: "releasedAfterUserChange", bundleID: reading.window.bundleID,
                                                 sessionID: reading.window.sessionID, epoch: token,
                                                 generation: gate.generation))
            }
            learnedAfterLateMatch = Set(readings.map(\.window.sessionID))
                .intersection(lateBoundWindows[environment.key] ?? [])
            movedWhileStable = moved.union(movedWithSpace).union(takenAtLaunch)
                .union(releasedByUser).union(learnedAfterLateMatch)
        }
        // Desktops are stored in this same admitted write, and only from a stable read. After a
        // restart of the Mac the stored UUIDs are history: not carried forward as if current.
        let freshLayout = spaceLayoutForWrite
        let bootChanged = freshLayout.map { fresh in
            profile.spaces.map { !$0.isTrusted(bootTime: fresh.bootTime) }
                ?? profile.placements.contains { $0.space != nil }
        } ?? false
        let updates = PlacementLearning.updates(
            from: readings,
            saved: profile.placements,
            pendingSessionIDs: pendingForLearning,
            manual: manual,
            movedWhileStable: movedWhileStable,
            keepStoredSpace: !bootChanged
        )
        if !manual {
            for update in updates where update.mode == .nativeFullScreen {
                guard let old = profile.placements.first(where: { $0.window.sessionID == update.window.sessionID }),
                      old.displayID != update.displayID else { continue }
                let id = update.window.sessionID
                self.trace(TraceEvent.fullscreenRelocation(
                    phase: takenAtLaunch.contains(id) ? "learnedDisplayAtLaunch"
                        : learnedAfterLateMatch.contains(id) ? "learnedDisplayAfterLateMatch"
                        : releasedByUser.contains(id) ? "learnedDisplayAfterUserChange"
                        : movedWithSpace.contains(id) ? "learnedDisplayFromSpaceMove" : "learnedDisplay",
                    bundleID: update.window.bundleID,
                    sessionID: update.window.sessionID, fromDisplayID: old.displayID,
                    toDisplayID: update.displayID, epoch: token, generation: gate.generation))
            }
        }
        profile.environment = environment
        profile.merge(updates)
        // A late-bound window is taken once, by the reading that learns it.
        lateBoundWindows[environment.key]?.subtract(learnedAfterLateMatch)
        if let freshLayout {
            if bootChanged {
                if let stored = profile.spaces {
                    let overlap = stored.uuidOverlap(with: freshLayout)
                    self.trace(TraceEvent.spaceEvidenceHistory(storedUUIDs: overlap.stored, stillPresent: overlap.stillPresent))
                }
                let refreshed = Set(updates.filter { $0.space != nil }.map(\.window.sessionID))
                for index in profile.placements.indices
                where profile.placements[index].space != nil && !refreshed.contains(profile.placements[index].window.sessionID) {
                    profile.placements[index].space = nil
                }
            }
            profile.spaces = profile.spaces.map { $0.updated(with: freshLayout) } ?? freshLayout
        }
        // Same admitted write as learning: outside transitions, cooldown and relocation.
        // Only this environment's rows, and only those nothing can bind to a window again.
        // A window read by this scan proves that its own process launch is running.
        let observedLaunches = live.compactMap { window in
            window.launchDate.map { ProcessLaunch(processID: window.pid, launchDate: $0) }
        }
        // An empty process list is treated as unavailable evidence, never as "everything ended".
        let listedLaunches = runningLaunches()
        let pruned = listedLaunches.isEmpty
            ? PlacementPruneResult(placements: profile.placements)
            : WindowMatcher.pruneUnrecoverablePlacements(
                profile.placements,
                aliveSessionIDs: registry.aliveSessionIDs().union(live.map(\.identity.sessionID)),
                runningLaunches: listedLaunches + observedLaunches, now: self.now())
        if !pruned.removedSessionIDs.isEmpty {
            profile.placements = pruned.placements
            failedWindows[environment.key]?.subtract(pruned.removedSessionIDs)
            undoProtectedWindows[environment.key]?.subtract(pruned.removedSessionIDs)
            // A removed row can no longer keep a restore pass pending for this setup.
            restoreGate.rebindSessionIDs(
                [:], validSavedSessionIDs: Set(pruned.placements.map(\.window.sessionID)),
                for: environment.key)
            self.trace(TraceEvent.placementsPruned(
                removed: pruned.removedSessionIDs.count, remaining: pruned.placements.count,
                epoch: token, generation: generation))
        }
        let confirmedSessionIDs = manual ? Set(updates.map(\.window.sessionID)) : []
        if !hasUnsavedRebind && profile.placements == currentBase.profiles[environment.key]?.placements
            && profile.spaces == currentBase.profiles[environment.key]?.spaces {
            if pendingDatabase == nil {
                // The file already holds this layout, so an earlier failed save has nothing left
                // to lose and no longer stops Quit.
                lastSaveErrorCode = nil
                if manual, let confirmation {
                    confirmSavedWindows(confirmedSessionIDs, for: environment.key, expectedEpoch: token,
                                        expectedConfirmation: confirmation)
                    status(confirmedSessionIDs.isEmpty
                        ? "No readable window positions to confirm" : "Current positions confirmed")
                }
            } else {
                skippedWhileSaving = true
                if manual, let confirmation {
                    quarantineConfirm = (saveSerial, environment.key, confirmedSessionIDs, token, confirmation)
                }
            }
            self.trace(TraceEvent.capture(
                outcome: .unchanged, reason: .unchanged, manual: manual, epoch: token,
                generation: generation, displays: displays, updates: updates.count,
                quarantined: failedWindows[environment.key]?.count ?? 0, profileHit: profileHit,
                observation: observation(for: environment, placements: profile.placements)))
            if !manual, undoProtectedWindows[environment.key]?.isEmpty == false {
                status("Undo positions held — saved layout preserved; Save to accept")
            } else if !manual, unresolvedRebindWindows[environment.key]?.isEmpty == false {
                status("Could not match \(unresolvedRebindWindows[environment.key]?.count ?? 0) windows to saved layouts — positions preserved")
            } else if !manual, failedWindows[environment.key]?.isEmpty != false {
                status("Monitoring · \(displays) displays")
            }
            return
        }
        savingRebind = savingRebind || hasUnsavedRebind
        hasUnsavedRebind = false
        var next = currentBase
        next.profiles[environment.key] = profile
        enqueueSave(next, manual: manual, confirmedSessionIDs: confirmedSessionIDs, confirmation: confirmation,
                    epoch: token, generation: generation,
                    key: environment.key, displayCount: displays,
                    updateCount: updates.count, profileHit: profileHit,
                    observation: observation(for: environment, placements: profile.placements))
    }

    private func restore(
        environment: Environment,
        token: Int,
        generation: Int,
        targetSessionIDs: Set<UUID>? = nil,
        preScannedLive: [LiveWindow]? = nil,
        preScannedSpaces: [UUID: TrackedWindowObservation]? = nil
    ) {
        cancelPendingVerification()
        let profileHit = database.profiles[environment.key] != nil
        let initialQuarantined = failedWindows[environment.key]?.count ?? 0
        let trace = observation(for: environment, placements: database.profiles[environment.key]?.placements ?? [])
        guard !loadFailed else {
            self.trace(TraceEvent.restoreSkipped(
                epoch: token, generation: generation, reason: .loadFailed,
                profileHit: profileHit, quarantined: initialQuarantined, observation: trace))
            status("No restorable profile for this setup"); return
        }
        guard self.accessibilityTrusted() else {
            self.trace(TraceEvent.restoreSkipped(
                epoch: token, generation: generation, reason: .untrusted,
                profileHit: profileHit, quarantined: initialQuarantined, observation: trace))
            status("No restorable profile for this setup"); return
        }
        guard let profile = database.profiles[environment.key] else {
            self.trace(TraceEvent.restoreSkipped(
                epoch: token, generation: generation, reason: .noProfile,
                profileHit: false, quarantined: initialQuarantined, observation: trace))
            status("No restorable profile for this setup"); return
        }
        guard epoch.current() == token else {
            self.trace(TraceEvent.restoreSkipped(
                epoch: token, generation: generation, reason: .staleEpoch,
                profileHit: true, quarantined: initialQuarantined, observation: trace))
            return
        }
        self.trace(TraceEvent.restoreAttempted(
            epoch: token, generation: generation, placements: profile.placements.count,
            profileHit: true, quarantined: initialQuarantined, observation: trace))
        let live: [LiveWindow]
        let tracked: [UUID: TrackedWindowObservation]?
        if let preScannedLive {
            live = preScannedLive
            tracked = nil
        } else {
            let scanned = scanWindows(observation: trace)
            live = scanned
            tracked = observeWindowSpaces(live: scanned, in: environment, token: token)
        }
        // What the same scan's Space read said about each window. Used only by the restore rule;
        // `tracked` itself stays as it was, so rebinding is unchanged.
        let spaceObservations = tracked ?? preScannedSpaces
        let replaced = tracked == nil ? [:] : successionsInLastScan
        let rebound = rebindSavedProfileIfNeeded(
            environment: environment,
            live: live,
            tracked: tracked, token: token
        )
        guard let activeProfile = database.profiles[environment.key] else { return }
        var effectiveTargetIDs = targetSessionIDs
        if var targets = effectiveTargetIDs {
            for (oldID, newID) in rebound.merging(replaced, uniquingKeysWith: { bound, _ in bound })
            where targets.remove(oldID) != nil {
                targets.insert(newID)
            }
            targets.formIntersection(Set(activeProfile.placements.map(\.window.sessionID)))
            effectiveTargetIDs = targets
        }
        let identities = live.map(\.identity)
        undoBuffer.clear()
        notifyUndoAvailability()
        let progress = RestoreProgress(epoch: token)
        restoreProgress = progress
        var appliedWindows: [(window: LiveWindow, target: Frame)] = []
        var preRestoreWindows: [PreRestoreWindowFrame] = []
        for placement in activeProfile.placements {
            guard epoch.current() == token else {
                _ = undoBuffer.record(
                    environmentKey: environment.key,
                    expectedEpoch: token,
                    currentEpoch: epoch.current(),
                    windows: preRestoreWindows
                )
                notifyUndoAvailability()
                self.trace(TraceEvent.restoreSkipped(
                    epoch: token, generation: generation, reason: .staleEpoch,
                    profileHit: true, quarantined: failedWindows[environment.key]?.count ?? 0,
                    observation: trace))
                return
            }
            if let effectiveTargetIDs, !effectiveTargetIDs.contains(placement.window.sessionID) {
                progress.skipped += 1
                continue
            }
            guard placement.mode == .floating || placement.mode == .maximized || placement.mode == .nativeFullScreen,
                  let display = environment.displays.first(where: { $0.id == placement.displayID }) else {
                restoreGate.markHandled(placement.window.sessionID, for: environment.key)
                progress.skipped += 1
                continue
            }
            guard let match = WindowMatcher.match(placement.window, among: identities),
                  let window = live.first(where: { $0.identity.sessionID == match.sessionID }) else {
                progress.skipped += 1
                continue
            }
            let minimized = fullscreenAX.isMinimized(window.element)
            let axFullScreen = fullscreenAX.isFullscreen(window.element)
            guard epoch.current() == token else { return }
            if minimized == true {
                restoreGate.markHandled(placement.window.sessionID, for: environment.key)
                progress.skipped += 1
                continue
            }
            guard minimized == false else {
                progress.skipped += 1
                continue
            }
            if axFullScreen == true {
                let currentFrame = fullscreenAX.frame(window.element)
                let currentDisplayID = currentFrame.flatMap { environment.display(for: $0)?.id }
                guard epoch.current() == token else { return }
                if FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: axFullScreen,
                    minimized: minimized, frame: currentFrame, target: display, environment: environment) {
                    restoreGate.markHandled(match.sessionID, for: environment.key)
                    failedWindows[environment.key]?.remove(match.sessionID)
                    undoProtectedWindows[environment.key]?.remove(match.sessionID)
                    unverifiedCommandElements.removeAll { CFEqual($0, window.element) }
                    progress.skipped += 1
                } else {
                    progress.attempted += 1
                    relocateFullscreenWindow(
                        window: window,
                        targetDisplay: display,
                        fromDisplayID: currentDisplayID,
                        environment: environment,
                        token: token,
                        progress: progress
                    )
                }
                continue
            }
            guard axFullScreen == false else {
                progress.skipped += 1
                continue
            }
            // Writing a frame on another display would pull a window off its hidden desktop.
            // Wait instead: the window is not marked handled, so it stays pending and a later
            // capture restores it once its desktop is shown.
            let facts = spaceObservations?[match.sessionID]?.restoreFacts
            guard SpaceRestorePolicy.mayRestoreNow(facts: facts, axFullScreen: axFullScreen,
                                                   savedDisplayID: placement.displayID) else {
                progress.deferred += 1
                self.trace(TraceEvent.restoreDeferred(
                    bundleID: placement.window.bundleID, sessionID: match.sessionID,
                    savedDisplayID: placement.displayID, spaceDisplayID: facts?.displayID ?? "",
                    epoch: token, generation: generation))
                continue
            }
            progress.attempted += 1
            if placement.mode == .nativeFullScreen {
                failedWindows[environment.key, default: []].insert(match.sessionID)
            }
            let initialFrame = fullscreenAX.frame(window.element)
            let target = (placement.mode == .nativeFullScreen)
                ? display.visibleFrame
                : placement.targetFrame(on: display)
            var success = initialFrame?.approximatelyEquals(target) == true
            var wroteFrame = false
            // Bounded write + immediate readback, followed by one delayed verification readback.
            for _ in 0..<2 where !success {
                guard epoch.current() == token else {
                    _ = undoBuffer.record(
                        environmentKey: environment.key,
                        expectedEpoch: token,
                        currentEpoch: epoch.current(),
                        windows: preRestoreWindows
                    )
                    notifyUndoAvailability()
                    self.trace(TraceEvent.restoreSkipped(
                        epoch: token, generation: generation, reason: .staleEpoch,
                        profileHit: true, quarantined: failedWindows[environment.key]?.count ?? 0,
                        observation: trace))
                    return
                }
                _ = fullscreenAX.setFrame(target, window.element)
                wroteFrame = true
                success = fullscreenAX.frame(window.element)?.approximatelyEquals(target) == true
            }
            if !success, placement.mode == .nativeFullScreen,
               let actual = fullscreenAX.frame(window.element),
               environment.display(for: actual)?.id == display.id {
                success = true
            }
            guard epoch.current() == token else { return }
            if wroteFrame, placement.mode != .nativeFullScreen, let initialFrame {
                preRestoreWindows.append(PreRestoreWindowFrame(window: window.identity, frame: initialFrame))
            }
            if success {
                if placement.mode == .nativeFullScreen {
                    completeFullscreenRestoreAfterMove(
                        window: window,
                        targetDisplay: display,
                        fromDisplayID: initialFrame.flatMap { environment.display(for: $0)?.id },
                        environment: environment,
                        token: token,
                        progress: progress
                    )
                } else {
                    progress.geometryApplied += 1
                    restoreGate.markHandled(match.sessionID, for: environment.key)
                    failedWindows[environment.key]?.remove(match.sessionID)
                    undoProtectedWindows[environment.key]?.remove(match.sessionID)
                    appliedWindows.append((window: window, target: target))
                }
            } else {
                progress.geometryFailed += 1
                restoreGate.markHandled(match.sessionID, for: environment.key)
                failedWindows[environment.key, default: []].insert(match.sessionID)
                self.trace(TraceEvent.windowKept(phase: "failedGeometry", bundleID: window.identity.bundleID,
                                                 sessionID: match.sessionID, epoch: token, generation: generation))
            }
        }
        _ = undoBuffer.record(
            environmentKey: environment.key,
            expectedEpoch: token,
            currentEpoch: epoch.current(),
            windows: preRestoreWindows
        )
        notifyUndoAvailability()
        publishRestoreProgress(progress, environment: environment, generation: generation)
        scheduleDelayedVerification(
            appliedWindows, environmentKey: environment.key, token: token,
            generation: generation, progress: progress)
    }

    private func publishRestoreProgress(_ progress: RestoreProgress, environment: Environment, generation: Int) {
        guard restoreProgress === progress, epoch.current() == progress.epoch else { return }
        trace(TraceEvent.restoreResult(
            epoch: progress.epoch, generation: generation, attempted: progress.attempted,
            applied: progress.applied, skipped: progress.skipped,
            quarantined: failedWindows[environment.key]?.count ?? 0,
            pending: progress.pending, verified: progress.verified, failed: progress.failed,
            deferred: progress.deferred,
            observation: observation(for: environment)))
        status(progress.message)
    }

    private func beginFullscreenRelocationGate(token: Int) -> FullscreenOperations.Operation? {
        // Not refused while paused: only Restore This Setup Now gets here then, and an explicit
        // command is carried out in full. Pausing itself cancels operations through the epoch.
        guard !isStopping, epoch.current() == token else { return nil }
        pendingCapture?.cancel()
        cancelPendingVerification()
        let operation = fullscreenOperations.begin(epoch: token, generation: gate.begin())
        // Store the epoch, not a bare flag: a concurrent freeze invalidates this immediately.
        relocatingLock.withLock { $0 = token }
        return operation
    }

    private func ownsFullscreenOperation(_ operation: FullscreenOperations.Operation) -> Bool {
        fullscreenOperations.contains(operation, currentEpoch: epoch.current())
    }

    /// Every delayed fullscreen step checks ownership before AX IPC or shared-state mutation.
    private func scheduleFullscreenStep(after delay: TimeInterval,
                                        operation: FullscreenOperations.Operation,
                                        work: @escaping (Engine) -> Void) {
        scheduleFullscreen(queue, delay) { [weak self] in
            guard let self, self.ownsFullscreenOperation(operation) else { return }
            work(self)
        }
    }

    private func endFullscreenRelocationGate(operation: FullscreenOperations.Operation, triggerCapture: Bool) {
        switch fullscreenOperations.finish(operation, currentEpoch: epoch.current()) {
        case .ignored, .pending:
            return
        case .finished(let generation):
            relocatingLock.withLock { if $0 == operation.epoch { $0 = nil } }
            _ = gate.finish(generation: generation, now: self.now())
        }
        let token = operation.epoch
        if triggerCapture, epoch.current() == token {
            scheduleLearningCapture(token: token, generation: gate.generation)
        }
    }

    private func makeRebindCandidates(
        live: [LiveWindow],
        tracked: [UUID: TrackedWindowObservation]?,
        in environment: Environment
    ) -> [WindowRebindCandidate] {
        let cohorts = registry.systemWindowCohorts()
        return live.compactMap { window in
            let obs = tracked?[window.identity.sessionID]
            let minimized = obs?.minimized ?? fullscreenAX.isMinimized(window.element)
            guard minimized == false else { return nil }
            let axFS = obs?.axFullScreen ?? fullscreenAX.isFullscreen(window.element)
            let frame = obs?.frame ?? fullscreenAX.frame(window.element)
            let display = frame.flatMap { environment.display(for: $0) }
            let norm = (frame != nil && display != nil)
                ? frame!.normalized(in: display!.visibleFrame)
                : nil
            return WindowRebindCandidate(
                window: window.identity,
                axFullScreen: axFS,
                normalizedFrame: norm,
                processLaunch: window.launchDate.map { ProcessLaunch(processID: window.pid, launchDate: $0) },
                systemWindowCohort: cohorts[window.identity.sessionID]
            )
        }
    }

    @discardableResult
    private func rebindSavedProfileIfNeeded(
        environment: Environment,
        live: [LiveWindow],
        tracked: [UUID: TrackedWindowObservation]?,
        token: Int
    ) -> [UUID: UUID] {
        guard epoch.current() == token else { return [:] }
        guard let existingProfile = database.profiles[environment.key] else {
            unresolvedRebindWindows.removeValue(forKey: environment.key)
            return [:]
        }
        let candidates = makeRebindCandidates(live: live, tracked: tracked, in: environment)
        guard epoch.current() == token else { return [:] }
        // Do not rewrite live IDs underneath an in-flight snapshot whose acknowledgement
        // will replace database. Defer unclaimed candidates until the ordinary next capture.
        if let pendingDatabase {
            let knownIDs = Set((pendingDatabase.profiles[environment.key]?.placements ?? [])
                .map(\.window.sessionID))
            unresolvedRebindWindows[environment.key] = Set(candidates.map(\.window.sessionID))
                .subtracting(knownIDs)
            return [:]
        }
        let aliveIDs = registry.aliveSessionIDs()
        let result = WindowMatcher.rebindPlacements(
            existingProfile.placements,
            to: candidates,
            aliveSessionIDs: aliveIDs,
            systemWindowIDs: registry.systemWindowIDs()
        )
        unresolvedRebindWindows[environment.key] = result.unresolvedCandidateIDs
        let unresolved = candidates.filter { result.unresolvedCandidateIDs.contains($0.window.sessionID) }
        trace(TraceEvent.windowMatching(candidates: candidates.count,
            lifetimeReferences: candidates.filter { $0.window.lifetime?.isValid == true }.count,
            rebound: result.reboundSessionIDs.count, interchangeable: result.interchangeableCount,
            grouped: candidates.filter { $0.systemWindowCohort != nil }.count,
            unresolved: unresolved.count,
            unresolvedWithoutReference: unresolved.filter { $0.window.lifetime?.isValid != true }.count,
            unresolvedWithoutIdentifier: unresolved.filter { !WindowMatcher.hasMeaningfulIdentifier($0.window) }.count))
        guard result.placements != existingProfile.placements || !result.reboundSessionIDs.isEmpty else {
            return [:]
        }
        database.profiles[environment.key]?.placements = result.placements
        hasUnsavedRebind = true
        rememberPlacementDisplayIDs(database)
        let restorableIDs = Set(
            result.placements
                .filter { $0.mode == .floating || $0.mode == .maximized || $0.mode == .nativeFullScreen }
                .map(\.window.sessionID)
        )
        let late = restoreGate.rebindSessionIDs(
            result.reboundSessionIDs,
            validSavedSessionIDs: restorableIDs,
            for: environment.key,
            at: self.now()
        )
        if !late.isEmpty {
            lateBoundWindows[environment.key, default: []].formUnion(late)
            for placement in result.placements where late.contains(placement.window.sessionID) {
                trace(TraceEvent.windowKept(phase: "keptAfterLateMatch", bundleID: placement.window.bundleID,
                                            sessionID: placement.window.sessionID, epoch: token,
                                            generation: gate.generation))
            }
        }
        if var quarantined = failedWindows[environment.key], !quarantined.isEmpty {
            for (oldID, newID) in result.reboundSessionIDs where quarantined.remove(oldID) != nil {
                quarantined.insert(newID)
            }
            failedWindows[environment.key] = quarantined
        }
        if var protected = undoProtectedWindows[environment.key] {
            for (oldID, newID) in result.reboundSessionIDs where protected.remove(oldID) != nil {
                protected.insert(newID)
            }
            undoProtectedWindows[environment.key] = protected
        }
        return result.reboundSessionIDs
    }

    /// Fullscreen workflow entry; called on `queue` with the epoch of the restore.
    func relocateFullscreenWindow(
        window: LiveWindow, targetDisplay: Display,
        fromDisplayID: String?, environment: Environment, token: Int,
        progress: RestoreProgress? = nil
    ) {
        guard let operation = startFullscreenRestore(window: window, environment: environment,
                                                    token: token, progress: progress) else { return }
        traceFullscreen(phase: "scheduled", window: window, target: targetDisplay,
                        from: fromDisplayID, operation: operation)
        status("Experimental fullscreen restore pending on \(targetDisplay.name)…")
        let exited = fullscreenAX.setFullscreen(false, window.element)
        guard ownsFullscreenOperation(operation) else { return }
        guard exited else {
            finishFullscreenRestore(window: window, target: targetDisplay, from: fromDisplayID,
                                    environment: environment, operation: operation, progress: progress,
                                    verified: false, phase: "failedExitRequest")
            return
        }
        pollFullscreenExitAndRelocate(window: window, target: targetDisplay, from: fromDisplayID,
                                      environment: environment, operation: operation,
                                      progress: progress, attempt: 1)
    }

    private func startFullscreenRestore(window: LiveWindow, environment: Environment, token: Int,
                                        progress: RestoreProgress?) -> FullscreenOperations.Operation? {
        guard let operation = beginFullscreenRelocationGate(token: token) else { return nil }
        let id = window.identity.sessionID
        // Preserve protection throughout exit/move/re-entry, including cancellation.
        failedWindows[environment.key, default: []].insert(id)
        progress?.schedule(id)
        return operation
    }

    private func traceFullscreen(phase: String, window: LiveWindow, target: Display, from: String?,
                                 operation: FullscreenOperations.Operation) {
        trace(TraceEvent.fullscreenRelocation(
            phase: phase, bundleID: window.identity.bundleID, sessionID: window.identity.sessionID,
            fromDisplayID: from, toDisplayID: target.id,
            epoch: operation.epoch, generation: operation.generation))
    }

    private func finishFullscreenRestore(window: LiveWindow, target: Display, from: String?,
                                         environment: Environment, operation: FullscreenOperations.Operation,
                                         progress: RestoreProgress?, verified: Bool, phase: String) {
        guard ownsFullscreenOperation(operation) else { return }
        let id = window.identity.sessionID
        if verified {
            failedWindows[environment.key]?.remove(id)
            undoProtectedWindows[environment.key]?.remove(id)
            unverifiedCommandElements.removeAll { CFEqual($0, window.element) }
        } else { failedWindows[environment.key, default: []].insert(id) }
        // A terminal failure is handled but remains quarantined, avoiding an automatic retry loop.
        restoreGate.markHandled(id, for: environment.key)
        progress?.finish(id, verified: verified)
        traceFullscreen(phase: phase, window: window, target: target, from: from, operation: operation)
        endFullscreenRelocationGate(operation: operation, triggerCapture: true)
        if let progress {
            publishRestoreProgress(progress, environment: environment, generation: operation.generation)
        } else {
            status(verified ? "Fullscreen state verified on \(target.name)"
                   : "Fullscreen restore unverified — saved layout protected")
        }
    }

    private func pollFullscreenExitAndRelocate(
        window: LiveWindow, target: Display, from: String?, environment: Environment,
        operation: FullscreenOperations.Operation,
        progress: RestoreProgress?, attempt: Int
    ) {
        scheduleFullscreenStep(after: 0.25, operation: operation) { engine in
            let fullscreen = engine.fullscreenAX.isFullscreen(window.element)
            guard engine.ownsFullscreenOperation(operation) else { return }
            if fullscreen != false {
                if attempt == 5 { _ = engine.fullscreenAX.pressFullscreenButton(window.element) }
                guard engine.ownsFullscreenOperation(operation) else { return }
                if attempt < 10 {
                    engine.pollFullscreenExitAndRelocate(window: window, target: target, from: from,
                        environment: environment, operation: operation,
                        progress: progress, attempt: attempt + 1)
                } else {
                    engine.finishFullscreenRestore(window: window, target: target, from: from,
                        environment: environment, operation: operation, progress: progress,
                        verified: false, phase: "failedExitTimeout")
                }
                return
            }
            var moved = engine.fullscreenAX.frame(window.element)?.approximatelyEquals(target.visibleFrame) == true
            for _ in 0..<2 where !moved {
                guard engine.ownsFullscreenOperation(operation) else { return }
                _ = engine.fullscreenAX.setFrame(target.visibleFrame, window.element)
                guard engine.ownsFullscreenOperation(operation) else { return }
                moved = engine.fullscreenAX.frame(window.element)?.approximatelyEquals(target.visibleFrame) == true
            }
            if !moved, let actual = engine.fullscreenAX.frame(window.element),
               actual.isValid, environment.display(for: actual)?.id == target.id { moved = true }
            guard engine.ownsFullscreenOperation(operation) else { return }
            guard moved else {
                engine.finishFullscreenRestore(window: window, target: target, from: from,
                    environment: environment, operation: operation, progress: progress,
                    verified: false, phase: "failedMove")
                return
            }
            engine.scheduleFullscreenDestination(window: window, target: target, from: from,
                environment: environment, operation: operation, progress: progress)
        }
    }

    /// Fullscreen workflow entry; called on `queue` after the geometry move.
    func completeFullscreenRestoreAfterMove(
        window: LiveWindow, targetDisplay: Display, fromDisplayID: String?,
        environment: Environment, token: Int,
        progress: RestoreProgress? = nil
    ) {
        guard let operation = startFullscreenRestore(window: window, environment: environment,
                                                    token: token, progress: progress) else { return }
        traceFullscreen(phase: "scheduled", window: window, target: targetDisplay,
                        from: fromDisplayID, operation: operation)
        scheduleFullscreenDestination(window: window, target: targetDisplay, from: fromDisplayID,
                                      environment: environment, operation: operation,
                                      progress: progress)
    }

    private func scheduleFullscreenDestination(
        window: LiveWindow, target: Display, from: String?, environment: Environment,
        operation: FullscreenOperations.Operation, progress: RestoreProgress?
    ) {
        scheduleFullscreenStep(after: 0.3, operation: operation) { engine in
            if let actual = engine.fullscreenAX.frame(window.element),
               environment.display(for: actual)?.id != target.id {
                guard engine.ownsFullscreenOperation(operation) else { return }
                _ = engine.fullscreenAX.setFrame(target.visibleFrame, window.element)
            }
            guard engine.ownsFullscreenOperation(operation) else { return }
            let accepted = engine.fullscreenAX.setFullscreen(true, window.element)
            guard engine.ownsFullscreenOperation(operation) else { return }
            guard accepted else {
                engine.finishFullscreenRestore(window: window, target: target, from: from,
                    environment: environment, operation: operation, progress: progress,
                    verified: false, phase: "failedReentryRequest")
                return
            }
            progress?.applied(window.identity.sessionID)
            engine.traceFullscreen(phase: "appliedFullscreenRequest", window: window, target: target,
                                   from: from, operation: operation)
            engine.verifyFullscreenDestination(window: window, target: target, from: from,
                environment: environment, operation: operation, progress: progress)
        }
    }

    /// Bounded readbacks on the existing AX queue, `FullscreenVerification.delay` apart. A window
    /// read as still windowed gets the entry request once more, after being put back on the
    /// target display if it left it: a request made while the exit transition is still running
    /// can be dropped by the system. Any other unverified reading ends the operation.
    private func verifyFullscreenDestination(
        window: LiveWindow, target: Display, from: String?, environment: Environment,
        operation: FullscreenOperations.Operation, progress: RestoreProgress?, readback: Int = 1
    ) {
        scheduleFullscreenStep(after: FullscreenVerification.delay, operation: operation) { engine in
            let state = engine.readWindowState(element: window.element, token: operation.epoch)
            guard engine.ownsFullscreenOperation(operation) else { return }
            let verified = state.map {
                FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: $0.fullscreen,
                                               minimized: $0.minimized, frame: $0.frame,
                                               target: target, environment: environment)
            } ?? false
            guard !verified, let state, let frame = state.frame,
                  FullscreenVerification.mayRepeatEntry(afterReadback: readback, fullscreen: state.fullscreen,
                                                        minimized: state.minimized, frame: frame) else {
                engine.finishFullscreenRestore(window: window, target: target, from: from,
                    environment: environment, operation: operation, progress: progress, verified: verified,
                    phase: verified ? "verifiedFullscreen" : "failedFinalState")
                return
            }
            if environment.display(for: frame)?.id != target.id {
                _ = engine.fullscreenAX.setFrame(target.visibleFrame, window.element)
                guard engine.ownsFullscreenOperation(operation) else { return }
            }
            let accepted = engine.fullscreenAX.setFullscreen(true, window.element)
            guard engine.ownsFullscreenOperation(operation) else { return }
            guard accepted else {
                engine.finishFullscreenRestore(window: window, target: target, from: from,
                    environment: environment, operation: operation, progress: progress,
                    verified: false, phase: "failedReentryRequest")
                return
            }
            engine.traceFullscreen(phase: "repeatedFullscreenRequest", window: window, target: target,
                                   from: from, operation: operation)
            engine.verifyFullscreenDestination(window: window, target: target, from: from,
                environment: environment, operation: operation, progress: progress, readback: readback + 1)
        }
    }

    /// One bounded readback on the existing AX queue; no second polling loop or corrective writes.
    /// Used by Maximize. Fullscreen entry has its own bounded series above.
    private func scheduleFinalStateReadback(element: AXUIElement, target: Display, environment: Environment,
                                            mode: WindowMode, operation: FullscreenOperations.Operation,
                                            completion: @escaping (Engine, Bool) -> Void) {
        scheduleFullscreenStep(after: FullscreenVerification.delay, operation: operation) { engine in
            let verified = engine.readFinalState(element: element, target: target,
                                                 environment: environment, mode: mode, token: operation.epoch)
            guard engine.ownsFullscreenOperation(operation) else { return }
            completion(engine, verified)
        }
    }

    private func readFinalState(element: AXUIElement, target: Display, environment: Environment,
                                mode: WindowMode, token: Int) -> Bool {
        guard let state = readWindowState(element: element, token: token) else { return false }
        return FullscreenVerification.accepts(mode: mode, fullscreen: state.fullscreen,
                                              minimized: state.minimized, frame: state.frame,
                                              target: target, environment: environment)
    }

    /// Nil when the epoch moved on or Accessibility trust is gone; never a partial reading.
    private func readWindowState(element: AXUIElement, token: Int)
        -> (minimized: Bool?, fullscreen: Bool?, frame: Frame?)? {
        guard epoch.current() == token, accessibilityTrusted() else { return nil }
        let minimized = fullscreenAX.isMinimized(element)
        guard epoch.current() == token else { return nil }
        let fullscreen = fullscreenAX.isFullscreen(element)
        guard epoch.current() == token else { return nil }
        let frame = fullscreenAX.frame(element)
        guard epoch.current() == token else { return nil }
        return (minimized, fullscreen, frame)
    }

    private func protectCommandElement(_ element: AXUIElement) {
        if !unverifiedCommandElements.contains(where: { CFEqual($0, element) }) {
            unverifiedCommandElements.append(element)
        }
    }

    private func finishMaximize(element: AXUIElement, target: Display,
                                operation: FullscreenOperations.Operation, verified: Bool) {
        guard ownsFullscreenOperation(operation) else { return }
        if verified { unverifiedCommandElements.removeAll { CFEqual($0, element) } }
        endFullscreenRelocationGate(operation: operation, triggerCapture: false)
        status(verified ? "Maximized window verified on \(target.name)" : "Maximize unverified — saved layout protected")
        if verified { requestCapture(manual: true, delay: 5.2) }
    }

    private func pollFrontmostFullscreenExitAndMaximize(
        element: AXUIElement, display: Display, environment: Environment,
        operation: FullscreenOperations.Operation, attempt: Int
    ) {
        scheduleFullscreenStep(after: 0.25, operation: operation) { engine in
            let fullscreen = engine.fullscreenAX.isFullscreen(element)
            guard engine.ownsFullscreenOperation(operation) else { return }
            if fullscreen != false {
                if attempt < 10 {
                    engine.pollFrontmostFullscreenExitAndMaximize(element: element, display: display,
                        environment: environment, operation: operation, attempt: attempt + 1)
                } else {
                    engine.finishMaximize(element: element, target: display,
                                          operation: operation, verified: false)
                }
                return
            }
            var success = engine.fullscreenAX.frame(element)?.approximatelyEquals(display.visibleFrame) == true
            for _ in 0..<2 where !success {
                guard engine.ownsFullscreenOperation(operation) else { return }
                _ = engine.fullscreenAX.setFrame(display.visibleFrame, element)
                guard engine.ownsFullscreenOperation(operation) else { return }
                success = engine.fullscreenAX.frame(element)?.approximatelyEquals(display.visibleFrame) == true
            }
            guard engine.ownsFullscreenOperation(operation) else { return }
            if !success {
                engine.finishMaximize(element: element, target: display,
                                      operation: operation, verified: false)
                return
            }
            engine.scheduleFinalStateReadback(element: element, target: display, environment: environment,
                mode: .maximized, operation: operation) { engine, verified in
                    engine.finishMaximize(element: element, target: display,
                                          operation: operation, verified: verified)
                }
        }
    }

    private func cancelPendingVerification() {
        pendingVerification?.cancel()
        pendingVerification = nil
        pendingVerificationWindows.removeAll()
    }

    private func scheduleDelayedVerification(_ windows: [(window: LiveWindow, target: Frame)],
                                             environmentKey: String, token: Int, generation: Int,
                                             progress: RestoreProgress) {
        guard !windows.isEmpty, !paused, epoch.current() == token else { return }
        pendingVerificationWindows = windows
        let work = DispatchWorkItem { [weak self] in
            self?.verifyRestoredWindows(
                environmentKey: environmentKey, token: token, generation: generation,
                progress: progress)
        }
        pendingVerification = work
        scheduleWork(queue, RestoreVerification.delay, work)
    }

    private func verifyRestoredWindows(environmentKey: String, token: Int, generation: Int,
                                       progress: RestoreProgress) {
        guard restoreProgress === progress, epoch.current() == token else { return }
        pendingVerification = nil
        let candidates = pendingVerificationWindows
        pendingVerificationWindows.removeAll()
        guard !paused, self.accessibilityTrusted(), environment?.key == environmentKey else { return }
        guard epoch.current() == token else { return }
        let activeApps = NSWorkspace.shared.runningApplications
        var checked = 0
        var newlyQuarantined: Set<UUID> = []
        for candidate in candidates {
            guard epoch.current() == token, !paused else { return }
            let window = candidate.window
            let processAlive = activeApps.contains {
                $0.processIdentifier == window.pid && $0.launchDate == window.launchDate
            }
            let minimized = processAlive ? AX.bool(window.element, kAXMinimizedAttribute) : nil
            let axFullScreen = processAlive ? AX.bool(window.element, "AXFullScreen") : nil
            guard RestoreVerification.shouldVerifyWindow(
                isLive: processAlive, minimized: minimized, axFullScreen: axFullScreen) else {
                continue
            }
            let actual = AX.frame(window.element)
            switch RestoreVerification.verify(
                expectedEpoch: token, currentEpoch: epoch.current(),
                target: candidate.target, actual: actual) {
            case .ignoreStaleEpoch:
                return
            case .accept:
                checked += 1
            case .quarantine:
                checked += 1
                newlyQuarantined.insert(window.identity.sessionID)
                self.trace(TraceEvent.windowKept(phase: "driftedAfterRestore", bundleID: window.identity.bundleID,
                                                 sessionID: window.identity.sessionID, epoch: token,
                                                 generation: generation))
            }
        }
        guard epoch.current() == token, !paused else { return }
        if !newlyQuarantined.isEmpty {
            failedWindows[environmentKey, default: []].formUnion(newlyQuarantined)
        }
        let drifted = newlyQuarantined.count
        let tracedEnvironment = database.profiles[environmentKey]?.environment ?? environment
        let tracedPlacements = database.profiles[environmentKey]?.placements
        self.trace(TraceEvent.restoreVerified(
            epoch: token, generation: generation, checked: checked, drifted: drifted,
            quarantined: failedWindows[environmentKey]?.count ?? 0,
            observation: observation(for: tracedEnvironment, placements: tracedPlacements ?? [])))
        if drifted > 0 {
            progress.geometryApplied = max(0, progress.geometryApplied - drifted)
            progress.geometryFailed += drifted
            if let environment { publishRestoreProgress(progress, environment: environment, generation: generation) }
        }
    }

    /// Display UUIDs for `environmentKey` plus placement display ids already stored for that key.
    /// Does not call AX, NSScreen, or the profile file.
    func observationTrace(displayUUIDs: [String], environmentKey: String, spaceEpoch: Int) -> TraceObservation {
        let stored = placementDisplayIDsByKey.withLock { $0[environmentKey] ?? [] }
        return TraceObservation(displayUUIDs: displayUUIDs, placementDisplayIDs: stored, spaceEpoch: spaceEpoch)
    }

    /// Window count only while a scan is already running. Does not start a scan.
    func scanningWindowCount() -> Int? {
        registry.scanningWindowCount()
    }

    /// What one Space read found. Readings are empty unless the snapshot is stable or partial.
    private struct SpaceSnapshot {
        var readings: [UUID: WindowSpaceReading]
        var counts: SpaceScanCounts
        var map: SpaceMap
        /// Display event counter just before the first map read and just after the second.
        var eventsBefore: UInt64
        var eventsAfter: UInt64
    }

    /// Calls per read: one per distinct window number, never more than this.
    private static let spaceCallCap = 256

    private var spaceReadsReady: Bool { spaceSource != nil && spaceAvailability?.state == .ready }

    private func currentSpaceMap(_ source: SpaceSource) -> SpaceMap? {
        guard let raw = source.managedDisplaySpaces(), case .map(let map, _) = SpaceMapParser.parse(raw) else { return nil }
        return map
    }

    private func elapsedMilliseconds(since start: UInt64) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000)
    }

    /// A map line for each display whose line changed, and a line for each Space that moved to
    /// another display. The first read prints every display. Also feeds `steadySpaceMoves`.
    private func traceSpaceMapChange(to map: SpaceMap, eventsBefore: UInt64, eventsAfter: UInt64) {
        let steady = Set(steadySpaceMoves.observe(map, eventsBefore: eventsBefore, eventsAfter: eventsAfter).map(\.spaceID))
        if let old = lastSpaceMap {
            let known = Set(old.displays.map { old.summaryLine(of: $0) })
            for display in map.displays where !known.contains(map.summaryLine(of: display)) {
                trace(TraceEvent.spaceMap(display, in: map))
            }
            for moved in SpaceMapDiff(from: old, to: map).moved {
                guard let entry = map.displays.lazy.flatMap(\.spaces).first(where: { $0.id == moved.spaceID }) else { continue }
                trace(TraceEvent.spaceMoved(entry, from: moved.fromDisplayID, to: moved.toDisplayID,
                                            steady: steady.contains(moved.spaceID)))
            }
        } else {
            for display in map.displays { trace(TraceEvent.spaceMap(display, in: map)) }
        }
        lastSpaceMap = map
    }

    private func publishOtherDesktops(_ count: Int?) {
        guard publishedOtherDesktops != .some(count) else { return }
        publishedOtherDesktops = .some(count)
        DispatchQueue.main.async { [weak self] in self?.onWindowsOnOtherDesktops?(count) }
    }

    /// The map alone, at settle, for the trace. Changes no decision.
    private func readSpaceMapForTrace(environment: Environment) {
        guard spaceReadsReady, let source = spaceSource else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let eventsBefore = displayEvents
        let map = currentSpaceMap(source)
        let eventsAfter = displayEvents
        let milliseconds = elapsedMilliseconds(since: start)
        guard let map else {
            spaceSummary = nil
            publishOtherDesktops(nil)
            return
        }
        spaceSummary = SpaceTraceSummary(map: map, state: .mapOnly)
        traceSpaceMapChange(to: map, eventsBefore: eventsBefore, eventsAfter: eventsAfter)
        trace(TraceEvent.spaceMapRead(readMs: milliseconds, observation: observation(for: environment)))
    }

    /// One bracketed read: the map, one call per window number, the map again. Runs on Engine.queue
    /// inside a scan that already happened. A failure answers nil and changes nothing else.
    private func readSpaces(live: [LiveWindow]) -> SpaceSnapshot? {
        guard spaceReadsReady, let source = spaceSource else { return nil }
        let start = DispatchTime.now().uptimeNanoseconds
        let eventsBefore = displayEvents
        guard let before = currentSpaceMap(source) else { return nil }
        let numbers = registry.windowNumbers()
        let cohorts = registry.systemWindowCohorts()
        let link = registry.windowLinkSummary()
        var lists: [UInt32: [UInt64]?] = [:]
        var calls = 0
        var incomplete = false
        func lookup(_ number: UInt32) -> [UInt64]? {
            if let known = lists[number] { return known }
            guard calls < Self.spaceCallCap else { incomplete = true; return nil }
            calls += 1
            let answer = source.spaces(ofWindow: number)
            lists[number] = .some(answer)
            if answer == nil { incomplete = true }
            return answer
        }
        enum Lookup { case single([UInt64]?), group([[UInt64]]?), none }
        var perWindow: [UUID: Lookup] = [:]
        for window in live {
            let id = window.identity.sessionID
            if let number = numbers[id] {
                perWindow[id] = .single(lookup(number))
            } else if let group = cohorts[id], !group.isEmpty {
                let answers = group.sorted().map { lookup($0) }
                perWindow[id] = .group(answers.contains { $0 == nil } ? nil : answers.compactMap { $0 })
            } else {
                perWindow[id] = Lookup.none
            }
        }
        var unregistered: [[UInt64]?] = []
        for number in link.unlinkedListed { unregistered.append(lookup(number)) }
        guard let after = currentSpaceMap(source) else { return nil }
        let eventsAfter = displayEvents

        var counts = SpaceScanCounts()
        counts.mismatched = link.mismatched
        counts.discovered = live.filter { $0.origin.isDiscovered }.count
        let wasIncomplete = incomplete
        if before != after {
            counts.state = .unstable
        } else if wasIncomplete {
            counts.state = .partial
        }
        var readings: [UUID: WindowSpaceReading] = [:]
        for window in live {
            let id = window.identity.sessionID
            let reading: WindowSpaceReading
            switch perWindow[id] ?? .none {
            case .single(let ids?): reading = WindowSpaceResolution.reading(spaceIDs: ids, in: after)
            case .group(let groups?): reading = WindowSpaceResolution.groupReading(groups, in: after)
            default: reading = .unknown
            }
            if numbers[id] != nil { counts.linked += 1 } else { counts.unlinked += 1 }
            switch reading.visibility {
            case .shown: counts.shown += 1
            case .hidden: counts.hidden += 1
            case .unknown: counts.unknown += 1
            }
            readings[id] = reading
        }
        for answer in unregistered {
            if let ids = answer, WindowSpaceResolution.reading(spaceIDs: ids, in: after).visibility == .hidden {
                counts.unregisteredHidden += 1
            }
        }
        counts.readMs = elapsedMilliseconds(since: start)
        // An unstable snapshot is traced and used for nothing else.
        return SpaceSnapshot(readings: counts.state == .unstable ? [:] : readings, counts: counts, map: after,
                             eventsBefore: eventsBefore, eventsAfter: eventsAfter)
    }

    @discardableResult
    private func observeWindowSpaces(
        live: [LiveWindow],
        in environment: Environment,
        token: Int
    ) -> [UUID: TrackedWindowObservation]? {
        struct Reads {
            var window: LiveWindow
            var minimized: Bool?
            var axFullScreen: Bool?
            var frame: Frame?
            var displayID: String?
        }
        var reads: [Reads] = []
        reads.reserveCapacity(live.count)
        for window in live {
            guard epoch.current() == token else { return nil }
            let minimized = fullscreenAX.isMinimized(window.element)
            let axFullScreen = fullscreenAX.isFullscreen(window.element)
            let frame = (minimized == true) ? nil : fullscreenAX.frame(window.element)
            let displayID = frame.flatMap { environment.display(for: $0)?.id }
            reads.append(Reads(window: window, minimized: minimized, axFullScreen: axFullScreen,
                               frame: frame, displayID: displayID))
        }
        guard epoch.current() == token else { return nil }
        // The Space read is part of this scan, on this queue, after the Accessibility reads.
        let snapshot = readSpaces(live: live)
        guard epoch.current() == token else { return nil }
        // Desktops for the learning write of this capture: only from a read whose bracket held.
        if let snapshot, snapshot.counts.state != .unstable, let boot = bootTime() {
            spaceLayoutForWrite = SpaceLayout(map: snapshot.map, bootTime: boot)
        } else {
            spaceLayoutForWrite = nil
        }
        if spaceReadsReady {
            if let snapshot {
                spaceSummary = SpaceTraceSummary(map: snapshot.map, state: snapshot.counts.state)
                traceSpaceMapChange(to: snapshot.map, eventsBefore: snapshot.eventsBefore,
                                    eventsAfter: snapshot.eventsAfter)
                trace(TraceEvent.spaceRead(snapshot.counts, observation: observation(for: environment)))
                if snapshot.counts.state != .unstable { publishOtherDesktops(snapshot.counts.onOtherDesktops) }
            } else {
                spaceSummary = nil
                publishOtherDesktops(nil)
            }
        }
        var observations: [TrackedWindowObservation] = []
        observations.reserveCapacity(reads.count)
        var bySession: [UUID: TrackedWindowObservation] = [:]
        bySession.reserveCapacity(reads.count)
        for read in reads {
            let reading = snapshot?.readings[read.window.identity.sessionID] ?? .unknown
            var facts: SpaceRestoreFacts?
            if let snapshot, snapshot.counts.state == .stable, reading.visibility != .unknown {
                facts = SpaceRestoreFacts(stable: true, mode: snapshot.map.mode, visibility: reading.visibility,
                                          kind: reading.kind, displayID: reading.displayID)
            }
            let obs = TrackedWindowObservation(
                window: read.window.identity,
                displayID: read.displayID,
                frame: read.frame,
                minimized: read.minimized,
                axFullScreen: read.axFullScreen,
                spaceVisibility: reading.visibility,
                space: reading.place,
                restoreFacts: facts,
                spaceEvidence: reading.evidence
            )
            observations.append(obs)
            bySession[read.window.identity.sessionID] = obs
        }
        let transitions = spaceTracker.observe(
            scan: observations,
            aliveSessionIDs: registry.aliveSessionIDs(),
            spaceEpoch: SpaceSession.current
        )
        for transition in transitions {
            self.trace(TraceEvent.windowTransition(transition))
        }
        var windowsByBundle = Dictionary(grouping: spaceTracker.windows.values, by: \.bundleID)
            .mapValues { Set($0.map(\.sessionID)) }
        // The tracker learns a window only once it is readable, so one minimized since before it was
        // first seen is missing there. It exists all the same and is never a replacement.
        for read in reads where read.minimized == true {
            windowsByBundle[read.window.identity.bundleID, default: []].insert(read.window.identity.sessionID)
        }
        let numbers = registry.windowNumbers().merging(
            live.compactMap { window in window.identity.lifetime.map { (window.identity.sessionID, $0.windowID) } },
            uniquingKeysWith: { linked, _ in linked })
        for (old, new) in windowSuccession.observe(transitions, windowsByBundle: windowsByBundle, numbers: numbers,
                                                   listed: registry.systemWindowIDs(), at: now()) {
            if let identity = live.first(where: { $0.identity.sessionID == new })?.identity {
                pendingSuccessions[old] = identity
            }
        }
        successionsInLastScan = applyWindowSuccessions(in: environment)
        return bySession
    }

    /// Gives the saved rows of a replaced window, in every display setup, to the window that
    /// replaced it. Where the new window already has a row of its own, that row stays and
    /// the old one goes. Nothing is moved here: a later restore pass uses the renamed rows.
    @discardableResult
    private func applyWindowSuccessions(in environment: Environment) -> [UUID: UUID] {
        guard !pendingSuccessions.isEmpty, pendingDatabase == nil else { return [:] }
        // The same system window under a new ID is rebinding's work: it carries the same lifetime
        // reference, and rebinding binds it with the checks that belong to that case.
        for (old, identity) in pendingSuccessions {
            guard let reference = identity.lifetime, reference.isValid else { continue }
            let sameWindow = database.profiles.values.contains { profile in
                profile.placements.contains { $0.window.sessionID == old && $0.window.lifetime == reference }
            }
            if sameWindow { pendingSuccessions[old] = nil }
        }
        guard !pendingSuccessions.isEmpty else { return [:] }
        var rows: [UUID: Int] = [:]
        var anyChanged = false
        for key in database.profiles.keys {
            guard var profile = database.profiles[key] else { continue }
            var changed = false
            for (old, identity) in pendingSuccessions {
                guard let index = profile.placements.firstIndex(where: { $0.window.sessionID == old }) else { continue }
                if profile.placements.contains(where: { $0.window.sessionID == identity.sessionID }) {
                    profile.placements.remove(at: index)
                } else {
                    profile.placements[index].window = identity
                    rows[old, default: 0] += 1
                }
                changed = true
            }
            if changed { database.profiles[key] = profile; anyChanged = true }
        }
        let mapping = pendingSuccessions.mapValues(\.sessionID)
        restoreGate.rebindSessionIDs(mapping, for: environment.key, at: now())
        // The new window carries the old one's per-window state, as a rebind does: a failed
        // restore, an Undo hold or a late binding must not end because the window got a new ID.
        func renamed(_ ids: Set<UUID>) -> Set<UUID> {
            Set(ids.map { mapping[$0] ?? $0 })
        }
        failedWindows = failedWindows.mapValues(renamed)
        undoProtectedWindows = undoProtectedWindows.mapValues(renamed)
        lateBoundWindows = lateBoundWindows.mapValues(renamed)
        for (old, identity) in pendingSuccessions {
            trace(TraceEvent.windowReplaced(bundleID: identity.bundleID, oldSessionID: old,
                                            newSessionID: identity.sessionID, rows: rows[old] ?? 0))
        }
        if anyChanged {
            hasUnsavedRebind = true
            rememberPlacementDisplayIDs(database)
        }
        pendingSuccessions.removeAll()
        return mapping
    }

    private func rememberPlacementDisplayIDs(_ database: ProfileDatabase) {
        let map = database.profiles.mapValues { profile in profile.placements.map(\.displayID) }
        placementDisplayIDsByKey.withLock { $0 = map }
    }

    /// Called on the accessibility queue. Placement ids are the ones already stored,
    /// unless the caller passes the profile rows for this summary.
    private func observation(for environment: Environment?, placements: [Placement]? = nil) -> TraceObservation {
        let stored: [String]
        if let placements {
            stored = placements.map(\.displayID)
        } else if let key = environment?.key {
            stored = learnedDatabase.profiles[key]?.placements.map(\.displayID) ?? []
        } else {
            stored = []
        }
        return TraceObservation(
            displayUUIDs: environment?.displays.map(\.id) ?? [],
            placementDisplayIDs: stored,
            spaceEpoch: SpaceSession.current,
            spaces: spaceSummary)
    }

    /// Called on the accessibility queue. File IO has already finished on `ProfileWork.queue`.
    private func markProfileReady() {
        profileReady = true
        guard !isStopping else { return }
        let waiting = waitingForProfile
        waitingForProfile.removeAll()
        let deferred = deferredCapture
        deferredCapture = nil
        for work in waiting { work() }
        if let deferred { capture(manual: deferred.manual, token: deferred.token, confirmation: deferred.confirmation) }
    }

    /// Called on the accessibility queue. Does not read the profile file.
    private func runWhenProfileReady(_ work: @escaping () -> Void) {
        guard !isStopping else { return }
        if profileReady { work() } else { waitingForProfile.append(work) }
    }

    /// Queues `work` on the accessibility queue after profile saves already in flight.
    /// The file work stays on `ProfileWork.queue`; this queue does not wait on it.
    private func afterProfileSaves(_ work: @escaping () -> Void) {
        self.profileQueue.async { [weak self] in
            self?.queue.async { [weak self] in
                guard let self, !self.isStopping else { return }
                work()
            }
        }
    }

    /// Snapshot is saved on the profile queue. `database` changes only after `save` returns.
    private func enqueueSave(_ snapshot: ProfileDatabase, manual: Bool, confirmedSessionIDs: Set<UUID>, confirmation: Int?,
                             epoch: Int, generation: Int,
                             key: String, displayCount: Int, updateCount: Int, profileHit: Bool,
                             observation: TraceObservation) {
        guard !loadFailed, !isStopping else { return }
        saveSerial += 1
        let serial = saveSerial
        pendingDatabase = snapshot
        trace(TraceEvent.capture(
            outcome: .queued, manual: manual, epoch: epoch, generation: generation,
            displays: displayCount, updates: updateCount,
            quarantined: failedWindows[key]?.count ?? 0, profileHit: profileHit,
            observation: observation))
        let store = self.store
        self.profileQueue.async { [weak self] in
            let savedErrorCode: Int?
            do {
                try store.save(snapshot)
                savedErrorCode = nil
            } catch {
                savedErrorCode = (error as NSError).code
            }
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                self.lastSaveErrorCode = savedErrorCode
                if let savedErrorCode {
                    self.noteSaveFailure(serial, manual: manual, epoch: epoch, generation: generation,
                                         key: key, displayCount: displayCount, updateCount: updateCount,
                                         profileHit: profileHit, errorCode: savedErrorCode,
                                         observation: observation)
                } else {
                    self.applySavedProfile(snapshot, serial: serial, manual: manual,
                                           confirmedSessionIDs: confirmedSessionIDs, confirmation: confirmation, epoch: epoch,
                                           generation: generation, key: key,
                                           displayCount: displayCount, updateCount: updateCount,
                                           profileHit: profileHit, observation: observation)
                }
            }
        }
    }

    private func applySavedProfile(_ snapshot: ProfileDatabase, serial: Int, manual: Bool,
                                   confirmedSessionIDs: Set<UUID>, confirmation: Int?, epoch: Int, generation: Int, key: String,
                                   displayCount: Int, updateCount: Int, profileHit: Bool,
                                   observation: TraceObservation) {
        guard serial > appliedSaveSerial else { return }
        appliedSaveSerial = serial
        database = snapshot
        savingRebind = false
        rememberPlacementDisplayIDs(snapshot)
        notifySavedSetups()
        if serial == saveSerial {
            pendingDatabase = nil
            skippedWhileSaving = false
        }
        if manual, let confirmation {
            confirmSavedWindows(confirmedSessionIDs, for: key, expectedEpoch: epoch, expectedConfirmation: confirmation)
        }
        if let confirm = quarantineConfirm, confirm.serial <= serial {
            confirmSavedWindows(confirm.sessionIDs, for: confirm.key, expectedEpoch: confirm.epoch,
                                expectedConfirmation: confirm.confirmation)
            quarantineConfirm = nil
        }
        self.trace(TraceEvent.capture(
            outcome: .saved, manual: manual, epoch: epoch, generation: generation,
            displays: displayCount, updates: updateCount,
            quarantined: failedWindows[key]?.count ?? 0, profileHit: profileHit,
            observation: observation))
        status("Monitoring · \(displayCount) displays")
    }

    /// Confirm only windows actually read by the manual capture, after successful persistence.
    /// Unreadable/unseen windows keep their pending and quarantine protection.
    private func confirmSavedWindows(_ sessionIDs: Set<UUID>, for key: String, expectedEpoch: Int,
                                     expectedConfirmation: Int) {
        guard epoch.current() == expectedEpoch, confirmationEpoch.current() == expectedConfirmation,
              environment?.key == key else { return }
        failedWindows[key]?.subtract(sessionIDs)
        undoProtectedWindows[key]?.subtract(sessionIDs)
        for id in sessionIDs { restoreGate.markHandled(id, for: key) }
    }

    private func noteSaveFailure(_ serial: Int, manual: Bool, epoch: Int, generation: Int,
                                 key: String, displayCount: Int, updateCount: Int,
                                 profileHit: Bool, errorCode: Int, observation: TraceObservation) {
        let latest = serial == saveSerial
        var retryManual = false
        if var confirm = quarantineConfirm, confirm.serial == serial {
            if latest {
                retryManual = confirm.epoch == self.epoch.current() && environment?.key == confirm.key &&
                    confirm.confirmation == confirmationEpoch.current()
                quarantineConfirm = nil
            } else {
                confirm.serial = saveSerial
                quarantineConfirm = confirm
            }
        }
        let retry = latest && skippedWhileSaving
        if latest {
            pendingDatabase = nil
            skippedWhileSaving = false
            hasUnsavedRebind = hasUnsavedRebind || savingRebind
            savingRebind = false
        }
        self.trace(TraceEvent.capture(
            outcome: .saveFailed, reason: .saveFailed, manual: manual, epoch: epoch,
            generation: generation, displays: displayCount, updates: updateCount,
            quarantined: failedWindows[key]?.count ?? 0, profileHit: profileHit, errorCode: errorCode,
            observation: observation))
        // Failure leaves `database` and `loadFailed` alone, and does not write another file.
        status("Could not save profile — previous data retained")
        if retry, pendingCapture == nil || pendingCapture?.isCancelled == true {
            requestCapture(manual: retryManual)
        }
    }
}
