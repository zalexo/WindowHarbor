import AppKit
import ApplicationServices
import os
import HarborCore

enum AX {
    static let timeout: Float = 0.25

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }
    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        value(element, attribute) as? Bool
    }
    static func frame(_ element: AXUIElement) -> Frame? {
        guard let position = value(element, kAXPositionAttribute),
              let size = value(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        let frame = Frame(x: point.x, y: point.y, width: dimensions.width, height: dimensions.height)
        return frame.isValid ? frame : nil
    }
    static func setFrame(_ frame: Frame, on element: AXUIElement) -> Bool {
        guard frame.isValid else { return false }
        var moveable: DarwinBoolean = false
        var resizeable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &moveable) == .success,
              AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &resizeable) == .success,
              moveable.boolValue, resizeable.boolValue else { return false }
        var point = CGPoint(x: frame.x, y: frame.y)
        var size = CGSize(width: frame.width, height: frame.height)
        guard let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size) else { return false }
        // Some apps constrain position using the old size. Reapply size after moving.
        let first = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, s)
        let second = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, p)
        let third = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, s)
        return first == .success && second == .success && third == .success
    }
    static func pressFullScreenButton(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFullScreenButtonAttribute as CFString, &value) == .success,
              let rawButton = value,
              CFGetTypeID(rawButton) == AXUIElementGetTypeID() else { return false }
        let button = unsafeBitCast(rawButton, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(button, timeout)
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
    static func setFullScreen(_ fullScreen: Bool, on element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, timeout)
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, "AXFullScreen" as CFString, &settable) == .success,
           settable.boolValue {
            let cfBool: CFBoolean = fullScreen ? kCFBooleanTrue : kCFBooleanFalse
            if AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, cfBool) == .success {
                return true
            }
        }
        return pressFullScreenButton(element)
    }
    static func focusedWindowOfFrontmostApp(preferredPID: pid_t? = nil) -> AXUIElement? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let candidates: [pid_t] = [
            preferredPID,
            NSWorkspace.shared.frontmostApplication?.processIdentifier,
            NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
        ]
        .compactMap { $0 }
        .filter { $0 != selfPID }

        for pid in candidates {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, timeout)
            for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                if let raw = value(root, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    let window = unsafeBitCast(raw, to: AXUIElement.self)
                    AXUIElementSetMessagingTimeout(window, timeout)
                    return window
                }
            }
            if let windows = value(root, kAXWindowsAttribute) as? [AXUIElement],
               let first = windows.first(where: {
                   AXUIElementSetMessagingTimeout($0, timeout)
                   return string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole
               }) ?? windows.first {
                AXUIElementSetMessagingTimeout(first, timeout)
                return first
            }
        }
        return nil
    }
}

/// How the registry got an element. Discovered elements come from the remote-token route
/// and carry the window number they were found for.
enum WindowOrigin: Equatable {
    case listed
    case discovered(UInt32)

    var discoveredNumber: UInt32? {
        if case .discovered(let number) = self { return number }
        return nil
    }
    var isDiscovered: Bool { discoveredNumber != nil }
}

struct LiveWindow {
    let element: AXUIElement
    var identity: WindowIdentity
    let pid: pid_t
    let launchDate: Date?
    /// System window number, cached beside the element. Memory only; checked on every scan
    /// against the listing and dropped with the element. Nil means "not linked".
    var windowNumber: UInt32? = nil
    var origin: WindowOrigin = .listed
}

/// `_AXUIElementGetWindow`, looked up at run time. A missing symbol means "unlinked".
enum AXWindowNumberCall {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError

    /// Nil when the symbol is missing. Reads one number; never sets anything.
    static let system: ((AXUIElement) -> UInt32?)? = {
        guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        let call = unsafeBitCast(symbol, to: GetWindow.self)
        return { element in
            var number: UInt32 = 0
            guard call(element, &number) == .success, number > 0 else { return nil }
            return number
        }
    }()
}

/// What the latest scan knew about links between elements and window numbers.
struct WindowLinkSummary: Equatable {
    /// Direct and correlated numbers that disagreed in the latest scan.
    var mismatched = 0
    /// Layer-zero windows of regular applications in the listing that no live element is linked to.
    var unlinkedListed: [UInt32] = []
    /// The owner process of each number in `unlinkedListed`.
    var unlinkedOwners: [UInt32: Int32] = [:]
}

/// What one discovery run found: a summary for the trace and the windows it added to the registry.
struct HiddenDiscoveryOutcome {
    var summary: HiddenDiscoverySummary?
    var added: [LiveWindow] = []
}

/// Engine's observation boundary. Implementations are used only on the serial AX queue,
/// except the lock-backed scan count; callbacks enqueue work onto that queue.
protocol WindowRegistry: AnyObject {
    var onChange: ((AXUIElement, String) -> Void)? { get set }
    func configureMessagingTimeout()
    func stopObserving()
    func scan(observation: TraceObservation) -> [LiveWindow]
    func forget(_ element: AXUIElement)
    func aliveSessionIDs() -> Set<UUID>
    func scanningWindowCount() -> Int?
    /// Every system window number listed around the latest scan, or nil when unknown.
    /// Only absence is meaningful: it shows that a saved lifetime reference names a closed window.
    func systemWindowIDs() -> Set<UInt32>?
    /// For windows that share their frame with other windows of the same process in the
    /// latest scan: the system window numbers of that group, by registry identity.
    func systemWindowCohorts() -> [UUID: Set<UInt32>]
    /// Window numbers linked to live windows, by registry identity. Empty until linking is switched on.
    func windowNumbers() -> [UUID: UInt32]
    func windowLinkSummary() -> WindowLinkSummary
    /// Turns the window-number link on. Called once, when Space reads are ready.
    func enableWindowNumbers()
    /// Whether the direct call exists on this macOS; nil when this registry has no such call.
    var directWindowNumberAvailable: Bool? { get }
    /// Turns discovery of windows on desktops never shown on. Returns false when the private call is missing.
    func enableHiddenDiscovery() -> Bool
    /// Looks for the wanted window numbers (by process id) among elements public Accessibility did not
    /// return, and registers what it finds. One call spends one small slice of time; each process resumes
    /// where its last slice stopped. Runs on the serial queue, inside a scan that already happened.
    func discoverHiddenWindows(wanted: [Int32: Set<UInt32>], force: Bool) -> HiddenDiscoveryOutcome
}

extension WindowRegistry {
    func windowNumbers() -> [UUID: UInt32] { [:] }
    func windowLinkSummary() -> WindowLinkSummary { WindowLinkSummary() }
    func enableHiddenDiscovery() -> Bool { false }
    func discoverHiddenWindows(wanted: [Int32: Set<UInt32>], force: Bool) -> HiddenDiscoveryOutcome {
        HiddenDiscoveryOutcome()
    }
    func enableWindowNumbers() {}
    var directWindowNumberAvailable: Bool? { nil }
    func stopObserving() {}
    func systemWindowIDs() -> Set<UInt32>? { nil }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { [:] }
}

/// Access only on Engine.queue, except `scanningWindowCount`, which reads a lock.
/// No titles, document URLs or window contents are read.
final class AccessibilityRegistry: WindowRegistry {
    private struct ScanActivity: Sendable {
        var inProgress = false
        var windows = 0
    }

    var onChange: ((AXUIElement, String) -> Void)?
    private var windows: [LiveWindow] = []
    /// Bounded identity history, without dead AX handles. Enables continuity when
    /// an AX destroy/recreate accompanies a Space/display transition of the same CG window.
    private var retiredIdentities: [WindowIdentity] = []
    private var observers: [pid_t: (Date?, AXObserver)] = [:]
    private let scanActivity = OSAllocatedUnfairLock(initialState: ScanActivity())
    private lazy var bootSessionID = SystemWindowMetadata.bootSessionID()
    /// Union of the two listings bracketing the latest scan; nil if either was unavailable.
    private var latestSystemWindowIDs: Set<UInt32>?
    /// Same-frame groups of the latest scan; empty when either listing was unavailable.
    private var latestCohorts: [UUID: Set<UInt32>] = [:]
    private let directWindowNumber: ((AXUIElement) -> UInt32?)?
    private var windowNumbersEnabled = false
    private var latestWindowNumbers: [UUID: UInt32] = [:]
    /// Ordinary windows of the latest scan's listing; nil when it was unavailable. Set by tests.
    var latestRecords: [SystemWindowRecord]?
    private var latestLinkSummary = WindowLinkSummary()
    private let hiddenProbe: HiddenWindowProbe?
    private let discoveryLimits: HiddenDiscoveryLimits
    private let launchDateOf: (Int32) -> Date?
    private let addNotification: (AXObserver, AXUIElement, String, UnsafeMutableRawPointer) -> Void
    private var hiddenDiscoveryEnabled = false
    private var targeting = HiddenWindowTargeting()
    /// Regular applications of the latest scan, by process id.
    var latestProcesses: [Int32: (launchDate: Date?, bundleID: String)] = [:]

    init(directWindowNumber: ((AXUIElement) -> UInt32?)? = AXWindowNumberCall.system,
         hiddenProbe: HiddenWindowProbe? = HiddenWindowProbe.system,
         discoveryLimits: HiddenDiscoveryLimits = .standard,
         launchDateOf: @escaping (Int32) -> Date? = { NSRunningApplication(processIdentifier: $0)?.launchDate },
         addNotification: @escaping (AXObserver, AXUIElement, String, UnsafeMutableRawPointer) -> Void = {
             AXObserverAddNotification($0, $1, $2 as CFString, $3)
         }) {
        self.directWindowNumber = directWindowNumber
        self.hiddenProbe = hiddenProbe
        self.discoveryLimits = discoveryLimits
        self.launchDateOf = launchDateOf
        self.addNotification = addNotification
    }

    /// Windows in the registry, for tests.
    var registeredWindows: [LiveWindow] { windows }

    func enableHiddenDiscovery() -> Bool {
        hiddenDiscoveryEnabled = hiddenProbe != nil
        return hiddenDiscoveryEnabled
    }

    /// Adds windows found through the remote-token route. Each gets a new identity, the same
    /// observers and the same lifetime as a window from `kAXWindowsAttribute`. A window number
    /// the registry already holds is skipped, so nothing is registered twice.
    func adoptDiscovered(_ items: [(element: AXUIElement, number: UInt32)], processID pid: Int32,
                         launchDate: Date?, bundleID: String) -> [LiveWindow] {
        var added: [LiveWindow] = []
        for item in items {
            let held = windows.contains {
                $0.pid == pid && $0.launchDate == launchDate
                    && ($0.windowNumber == item.number || $0.origin.discoveredNumber == item.number
                        || CFEqual($0.element, item.element))
            }
            guard !held else { continue }
            AXUIElementSetMessagingTimeout(item.element, 0.25)
            var identity = WindowIdentity(sessionID: UUID(), bundleID: bundleID,
                                          accessibilityID: AX.string(item.element, kAXIdentifierAttribute))
            // The number is exact, so the saved row of this window is matched at the first save.
            // Not for a twin: its number may differ from one launch to the next.
            if let records = latestRecords, SystemWindowRecord.isSingle(item.number, in: records) {
                identity.lifetime = WindowLifetimeReference.direct(
                    bootSessionID: bootSessionID, processID: pid, processLaunchDate: launchDate, windowID: item.number)
            }
            let window = LiveWindow(
                element: item.element, identity: identity,
                pid: pid, launchDate: launchDate, windowNumber: item.number, origin: .discovered(item.number))
            windows.append(window)
            added.append(window)
            addWindowNotifications(pid: pid, element: item.element)
            latestWindowNumbers[window.identity.sessionID] = item.number
            latestLinkSummary.unlinkedListed.removeAll { $0 == item.number }
            latestLinkSummary.unlinkedOwners.removeValue(forKey: item.number)
        }
        return added
    }

    /// Called by the scan after the listing: a discovered window whose number left the listing, or now
    /// belongs to another process, is forgotten.
    func forgetVanishedDiscovered(owners: [UInt32: Int32]?) {
        guard let owners else { return }
        windows.removeAll { window in
            guard let number = window.origin.discoveredNumber else { return false }
            return !WindowNumberLink.stillValid(number, processID: window.pid, owners: owners)
        }
    }

    /// For a public element: the discovered window it duplicates, by window number. Used when
    /// `CFEqual` between the two kinds of element does not hold.
    func discoveredIndex(for element: AXUIElement, pid: pid_t, launchDate: Date?) -> Int? {
        guard windowNumbersEnabled, let direct = directWindowNumber,
              windows.contains(where: { $0.origin.isDiscovered && $0.pid == pid && $0.launchDate == launchDate }),
              let number = direct(element) else { return nil }
        return windows.firstIndex { $0.origin.discoveredNumber == number && $0.pid == pid && $0.launchDate == launchDate }
    }

    func discoverHiddenWindows(wanted: [Int32: Set<UInt32>], force: Bool) -> HiddenDiscoveryOutcome {
        guard hiddenDiscoveryEnabled, let probe = hiddenProbe else { return HiddenDiscoveryOutcome() }
        var keyed: [ProcessLaunchKey: Set<UInt32>] = [:]
        var bundles: [ProcessLaunchKey: String] = [:]
        for (pid, numbers) in wanted {
            guard let process = latestProcesses[pid] else { continue }
            let key = ProcessLaunchKey(processID: pid, launchDate: process.launchDate)
            keyed[key] = numbers
            bundles[key] = process.bundleID
        }
        let running = Set(latestProcesses.map { ProcessLaunchKey(processID: $0.key, launchDate: $0.value.launchDate) })
        targeting.prune(running: running, wanted: keyed)
        let selected = targeting.targets(wanted: keyed, force: force, maxElementID: discoveryLimits.maxElementID)
        guard !selected.isEmpty else { return HiddenDiscoveryOutcome() }
        let started = probe.clock()
        let deadline = started &+ discoveryLimits.totalNanoseconds
        var summary = HiddenDiscoverySummary()
        summary.wanted = keyed.values.reduce(0) { $0 + $1.count }
        var added: [LiveWindow] = []
        var remaining = keyed
        for target in selected {
            guard probe.clock() < deadline else { summary.budgetHit = true; break }
            let key = target.key
            let result = HiddenWindowSearch.run(
                wanted: target.numbers, startID: target.startID, limits: discoveryLimits, deadline: deadline,
                clock: probe.clock, element: { probe.element(key.processID, $0) }, role: probe.role,
                subrole: probe.subrole, number: probe.number)
            targeting.record(key, numbers: target.numbers, nextID: result.nextID)
            summary.processes += 1
            summary.found += result.found.count
            summary.scannedIDs += result.scanned
            if result.budgetHit { summary.budgetHit = true }
            remaining[key]?.subtract(result.found.map(\.number))
            added += adoptDiscovered(result.found.map { ($0.element, $0.number) }, processID: key.processID,
                                     launchDate: key.launchDate, bundleID: bundles[key] ?? "")
        }
        summary.unfinished = targeting.unfinishedCount(wanted: remaining, maxElementID: discoveryLimits.maxElementID)
        summary.milliseconds = Int((probe.clock() &- started) / 1_000_000)
        return HiddenDiscoveryOutcome(summary: summary, added: added)
    }

    /// Registers an element public Accessibility returned. It is the same window, with the same identity,
    /// when the registry already holds an equal element, or a discovered one with the same window number.
    func registerPublic(_ element: AXUIElement, pid: pid_t, launchDate: Date?, bundleID: String) -> LiveWindow {
        if let index = windows.firstIndex(where: {
            $0.pid == pid && $0.launchDate == launchDate && CFEqual($0.element, element)
        }) {
            // Public Accessibility now answers for a window found earlier by discovery.
            if windows[index].origin.isDiscovered { windows[index].origin = .listed }
            return windows[index]
        }
        if let index = discoveredIndex(for: element, pid: pid, launchDate: launchDate) {
            // The two elements are not equal, but the window number is: same window, same identity.
            let held = windows[index]
            let window = LiveWindow(element: element, identity: held.identity, pid: pid,
                                    launchDate: launchDate, windowNumber: held.windowNumber, origin: .listed)
            windows[index] = window
            addWindowNotifications(pid: pid, element: element)
            return window
        }
        let window = LiveWindow(element: element,
            identity: WindowIdentity(sessionID: UUID(), bundleID: bundleID,
                                     accessibilityID: AX.string(element, kAXIdentifierAttribute)),
            pid: pid, launchDate: launchDate)
        windows.append(window)
        addWindowNotifications(pid: pid, element: element)
        return window
    }

    /// Subscribes to one application and to its windows already in the registry. There are such
    /// windows when observing stopped for a Quit that then failed, or could not start at first.
    func startObserving(pid: pid_t, launchDate: Date?, root: AXUIElement) {
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            let registry = Unmanaged<AccessibilityRegistry>.fromOpaque(context).takeUnretainedValue()
            registry.onChange?(element, notification as String)
        }, &created) == .success, let observer = created else { return }
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
            addNotification(observer, root, name, Unmanaged.passUnretained(self).toOpaque())
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = (launchDate, observer)
        for window in windows where window.pid == pid && window.launchDate == launchDate {
            addWindowNotifications(pid: pid, element: window.element)
        }
    }

    private func addWindowNotifications(pid: pid_t, element: AXUIElement) {
        guard let observer = observers[pid]?.1 else { return }
        for name in [kAXMovedNotification, kAXResizedNotification,
                     kAXWindowMovedNotification, kAXWindowResizedNotification,
                     kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification,
                     kAXWindowDeminiaturizedNotification] {
            addNotification(observer, element, name, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    func windowNumbers() -> [UUID: UInt32] { windowNumbersEnabled ? latestWindowNumbers : [:] }
    func windowLinkSummary() -> WindowLinkSummary { latestLinkSummary }
    func enableWindowNumbers() { windowNumbersEnabled = true }
    var directWindowNumberAvailable: Bool? { directWindowNumber != nil }

    func systemWindowIDs() -> Set<UInt32>? { latestSystemWindowIDs }
    func systemWindowCohorts() -> [UUID: Set<UInt32>] { latestCohorts }

    func configureMessagingTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), AX.timeout)
    }

    func stopObserving() {
        for (_, observer) in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
    }

    /// Windows seen by the scan already running on the accessibility queue.
    /// Nil when no scan is in progress. Does not start one.
    func scanningWindowCount() -> Int? {
        scanActivity.withLock { activity in
            activity.inProgress ? activity.windows : nil
        }
    }

    func scan(observation: TraceObservation) -> [LiveWindow] {
        scanActivity.withLock { activity in
            activity.inProgress = true
            activity.windows = 0
        }
        defer { scanActivity.withLock { $0.inProgress = false } }
        let listedBefore = SystemWindowMetadata.snapshot()
        let systemBefore = listedBefore?.records
        latestSystemWindowIDs = nil
        latestCohorts = [:]
        latestWindowNumbers = [:]
        latestLinkSummary = WindowLinkSummary()
        forgetVanishedDiscovered(owners: listedBefore?.owners)
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        retiredIdentities.removeAll { identity in
            guard let reference = identity.lifetime else { return true }
            return !apps.contains { $0.processIdentifier == reference.processID && $0.launchDate == reference.processLaunchDate }
        }
        let previousIdentities = windows.map(\.identity) + retiredIdentities
        latestProcesses = Dictionary(apps.compactMap { app in
            app.bundleIdentifier.map { (app.processIdentifier, (app.launchDate, $0)) }
        }, uniquingKeysWith: { first, _ in first })
        let activePIDs = Set(apps.map(\.processIdentifier))
        for pid in Array(observers.keys) where !activePIDs.contains(pid) {
            if let entry = observers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.1), .commonModes)
            }
        }
        // Preserve elements through a transient AX failure; remove only terminated processes.
        windows.removeAll { window in !apps.contains { $0.processIdentifier == window.pid && $0.launchDate == window.launchDate } }
        var found: [LiveWindow] = []
        var attributeErrors = 0
        var lastErrorCode: Int?
        for app in apps {
            guard let bundleID = app.bundleIdentifier else { continue }
            let pid = app.processIdentifier
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.25)
            if let previous = observers[pid], previous.0 != app.launchDate {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(previous.1), .commonModes)
                observers.removeValue(forKey: pid)
            }
            if observers[pid] == nil { startObserving(pid: pid, launchDate: app.launchDate, root: root) }
            var copied: CFTypeRef?
            let windowsStatus = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &copied)
            guard windowsStatus == .success, let elements = copied as? [AXUIElement] else {
                if windowsStatus != .success {
                    attributeErrors += 1
                    lastErrorCode = Int(windowsStatus.rawValue)
                }
                continue
            }
            for element in elements {
                AXUIElementSetMessagingTimeout(element, 0.25)
                guard AX.string(element, kAXSubroleAttribute) == kAXStandardWindowSubrole else { continue }
                let window = registerPublic(element, pid: pid, launchDate: app.launchDate, bundleID: bundleID)
                found.append(window)
                let count = found.count
                scanActivity.withLock { $0.windows = count }
            }
        }
        // Include already-registered live windows on other Spaces whose AXUIElement handle is still valid.
        let foundIDs = Set(found.map(\.identity.sessionID))
        for cached in windows where !foundIDs.contains(cached.identity.sessionID) {
            AXUIElementSetMessagingTimeout(cached.element, 0.25)
            guard AX.string(cached.element, kAXSubroleAttribute) == kAXStandardWindowSubrole,
                  AX.frame(cached.element) != nil || AX.bool(cached.element, kAXMinimizedAttribute) != nil else {
                continue
            }
            found.append(cached)
            let count = found.count
            scanActivity.withLock { $0.windows = count }
        }
        let samples = found.map {
            WindowElementSample(sessionID: $0.identity.sessionID, processID: $0.pid,
                                processLaunchDate: $0.launchDate, frame: AX.frame($0.element))
        }
        let listedAfter = SystemWindowMetadata.snapshot()
        let systemAfter = listedAfter?.records
        latestRecords = systemAfter ?? systemBefore
        if let listedBefore, let listedAfter {
            latestSystemWindowIDs = listedBefore.windowIDs.union(listedAfter.windowIDs)
        }
        let references = WindowLifetimeCorrelation.references(samples: samples,
            before: systemBefore ?? [], after: systemAfter ?? [], bootSessionID: bootSessionID)
        if bootSessionID != nil, let systemBefore, let systemAfter {
            latestCohorts = WindowLifetimeCorrelation.cohorts(samples: samples, before: systemBefore,
                                                              after: systemAfter)
        }
        for index in windows.indices {
            let id = windows[index].identity.sessionID
            if let reference = references[id] {
                windows[index].identity.lifetime = reference
            }
        }
        if windowNumbersEnabled {
            let owners = listedAfter?.owners ?? listedBefore?.owners
            var mismatched = 0
            var linkedNumbers = Set<UInt32>()
            for index in windows.indices {
                let window = windows[index]
                var cached = window.windowNumber
                if let number = cached, !WindowNumberLink.stillValid(number, processID: window.pid, owners: owners) {
                    cached = nil
                }
                let direct = cached ?? window.origin.discoveredNumber
                    ?? (owners == nil ? nil : directWindowNumber?(window.element))
                let link = WindowNumberLink.resolve(direct: direct, correlated: references[window.identity.sessionID]?.windowID,
                                                    processID: window.pid, owners: owners)
                switch link {
                case .linked(let number, _):
                    windows[index].windowNumber = number
                    linkedNumbers.insert(number)
                    // Frame correlation found no reference: the linked number gives an exact one,
                    // unless another window of the process shares its frame.
                    if windows[index].identity.lifetime?.isValid != true,
                       let records = systemAfter, SystemWindowRecord.isSingle(number, in: records),
                       let reference = WindowLifetimeReference.direct(
                           bootSessionID: bootSessionID, processID: window.pid,
                           processLaunchDate: window.launchDate, windowID: number) {
                        windows[index].identity.lifetime = reference
                    }
                case .mismatch:
                    windows[index].windowNumber = nil
                    mismatched += 1
                case .none:
                    windows[index].windowNumber = nil
                }
            }
            let regularPIDs = Set(apps.map(\.processIdentifier))
            let cohortNumbers = latestCohorts.values.reduce(into: Set<UInt32>()) { $0.formUnion($1) }
            let unlinkedRecords = (listedAfter?.records ?? [])
                .filter { regularPIDs.contains($0.processID) && !linkedNumbers.contains($0.windowID) && !cohortNumbers.contains($0.windowID) }
            let unlinked = unlinkedRecords.map(\.windowID).sorted()
            latestLinkSummary = WindowLinkSummary(
                mismatched: mismatched, unlinkedListed: unlinked,
                unlinkedOwners: Dictionary(unlinkedRecords.map { ($0.windowID, $0.processID) }, uniquingKeysWith: { first, _ in first }))
        } else {
            for index in windows.indices { windows[index].windowNumber = nil }
        }
        let identities = Dictionary(windows.map { ($0.identity.sessionID, $0.identity) }, uniquingKeysWith: { first, _ in first })
        found = found.map { window in
            var updated = window
            updated.identity = identities[window.identity.sessionID] ?? window.identity
            return updated
        }
        let recovered = WindowLifetimeCorrelation.recoveredSessionIDs(previous: previousIdentities,
                                                                       observed: found.map(\.identity))
        for (newID, oldID) in recovered {
            guard var replacement = windows.first(where: { $0.identity.sessionID == newID }) else { continue }
            replacement.identity.sessionID = oldID
            windows.removeAll { $0.identity.sessionID == newID || $0.identity.sessionID == oldID }
            windows.append(replacement)
            retiredIdentities.removeAll { $0.sessionID == oldID }
        }
        found = found.map { window in
            var updated = window
            if let oldID = recovered[window.identity.sessionID] { updated.identity.sessionID = oldID }
            return updated
        }
        if windowNumbersEnabled {
            let numbers = Dictionary(windows.compactMap { window in
                window.windowNumber.map { (window.identity.sessionID, $0) }
            }, uniquingKeysWith: { first, _ in first })
            found = found.map { window in
                var updated = window
                updated.windowNumber = numbers[window.identity.sessionID]
                return updated
            }
            for window in found { if let number = window.windowNumber { latestWindowNumbers[window.identity.sessionID] = number } }
        }
        // Fire-and-forget on the profile queue. This scan does not wait for the log line.
        TraceLog.write(TraceEvent.accessibilityScan(apps: apps.count, windows: found.count,
                                                     attributeErrors: attributeErrors, errorCode: lastErrorCode,
                                                     observation: observation))
        return found
    }

    func forget(_ element: AXUIElement) {
        if let identity = windows.first(where: { CFEqual($0.element, element) })?.identity,
           identity.lifetime?.isValid == true {
            retiredIdentities.append(identity)
            if retiredIdentities.count > 256 { retiredIdentities.removeFirst(retiredIdentities.count - 256) }
        }
        windows.removeAll { CFEqual($0.element, element) }
    }

    /// Session IDs of registered windows whose process is still running and whose element has not been destroyed.
    func aliveSessionIDs() -> Set<UUID> {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        windows.removeAll { window in
            !apps.contains { $0.processIdentifier == window.pid && $0.launchDate == window.launchDate }
        }
        return Set(windows.map(\.identity.sessionID))
    }
}
