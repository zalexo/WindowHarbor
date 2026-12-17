import Foundation
import os
import HarborCore

/// Used only on Engine.queue (and once by `--diagnose` on its own queue). A nil result means
/// "unavailable now"; it never throws and never retries.
protocol SpaceSource: AnyObject {
    /// Resolved once, at first use. Names of missing symbols, or none.
    var missingSymbols: [String] { get }
    /// The array from SLSCopyManagedDisplaySpaces, untouched.
    func managedDisplaySpaces() -> [Any]?
    /// Space ids of one window; an empty array is a valid answer. Exactly one window per call:
    /// a call with several numbers returns one merged list with no way to tell which is which.
    func spaces(ofWindow number: UInt32) -> [UInt64]?
}

/// Thin adapter over the private SkyLight read calls. No logic, no notification registration,
/// no call that changes a window or a Space. Everything it returns is untyped.
final class SkyLightSpaceSource: SpaceSource, @unchecked Sendable {
    typealias Lookup = (String) -> UnsafeMutableRawPointer?

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    /// Mask for "every kind of Space" as the probe used it.
    private static let allSpacesMask: Int32 = 0x7

    private struct Resolved {
        var main: MainConnection?
        var displaySpaces: CopyDisplaySpaces?
        var spacesForWindows: CopySpacesForWindows?
        var missing: [String]
    }

    /// Each entry: the name reported when missing, then the names tried in order.
    private static let wanted: [(report: String, names: [String])] = [
        ("SLSMainConnectionID", ["SLSMainConnectionID", "CGSMainConnectionID"]),
        ("SLSCopyManagedDisplaySpaces", ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"]),
        ("SLSCopySpacesForWindows", ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"]),
    ]

    static let shared = SkyLightSpaceSource()

    private let lookup: Lookup
    private let state = OSAllocatedUnfairLock<Resolved?>(initialState: nil)

    init(lookup: @escaping Lookup = SkyLightSpaceSource.systemLookup) {
        self.lookup = lookup
    }

    /// Opens SkyLight once, on first use. Never called while reads are off.
    static let systemLookup: Lookup = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        let handle = LibraryHandle.open(path)
        return { name in handle.flatMap { dlsym($0, name) } }
    }()

    private func resolved() -> Resolved {
        state.withLock { current in
            if let current { return current }
            var found: [UnsafeMutableRawPointer?] = []
            var missing: [String] = []
            for item in Self.wanted {
                let pointer = item.names.lazy.compactMap { self.lookup($0) }.first
                found.append(pointer)
                if pointer == nil { missing.append(item.report) }
            }
            let result = Resolved(
                main: found[0].map { unsafeBitCast($0, to: MainConnection.self) },
                displaySpaces: found[1].map { unsafeBitCast($0, to: CopyDisplaySpaces.self) },
                spacesForWindows: found[2].map { unsafeBitCast($0, to: CopySpacesForWindows.self) },
                missing: missing)
            current = result
            return result
        }
    }

    var missingSymbols: [String] { resolved().missing }

    func managedDisplaySpaces() -> [Any]? {
        let calls = resolved()
        guard calls.missing.isEmpty, let main = calls.main, let copy = calls.displaySpaces else { return nil }
        let connection = main()
        guard connection != 0 else { return nil }
        return copy(connection)?.takeRetainedValue() as [AnyObject]?
    }

    func spaces(ofWindow number: UInt32) -> [UInt64]? {
        let calls = resolved()
        guard calls.missing.isEmpty, let main = calls.main, let copy = calls.spacesForWindows else { return nil }
        let connection = main()
        guard connection != 0 else { return nil }
        guard let list = copy(connection, Self.allSpacesMask, [NSNumber(value: number)] as CFArray)?
            .takeRetainedValue() as? [NSNumber] else { return nil }
        return list.map { $0.uint64Value }
    }
}

/// Keeps the dlopen handle out of the closure's captures as a plain pointer.
private enum LibraryHandle {
    static func open(_ path: String) -> UnsafeMutableRawPointer? { dlopen(path, RTLD_LAZY) }
}

/// Where the crash guard keeps its marker. Every call runs on `ProfileWork.queue`.
protocol SpaceReadMarkerStore: AnyObject {
    /// The text of the marker, or nil when there is none.
    func read() -> String?
    /// True when the marker is on disk after the call.
    func write(_ text: String) -> Bool
    func clear()
}

final class FileSpaceReadMarkerStore: SpaceReadMarkerStore, @unchecked Sendable {
    let url: URL

    init(url: URL) { self.url = url }

    static var standard: FileSpaceReadMarkerStore {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowHarbor", isDirectory: true)
        return FileSpaceReadMarkerStore(url: folder.appendingPathComponent("space-read.marker"))
    }

    func read() -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    func write(_ text: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    func clear() { try? FileManager.default.removeItem(at: url) }
}

/// The outcome of the launch check.
struct SpaceAvailability: Equatable, Sendable {
    var state: SpaceSourceState
    var missingSymbols: [String] = []
    /// Present only when `state == .ready`.
    var map: SpaceMap?
    var skippedEntries = 0

    /// The plain sentence for the status menu, or nil when nothing needs saying.
    var menuNotice: String? {
        switch state {
        case .ready: return nil
        case .guardTripped, .unexpectedShape:
            return "Reading desktops does not work correctly on this macOS version. WindowHarbor needs an update."
        case .missingSymbols: return "Desktops are unavailable on this macOS."
        case .disabled: return "Desktop reading is turned off."
        }
    }
}

/// The launch check and the crash guard. One map read, after the marker is on disk.
/// Marker IO runs on `ioQueue` (the profile queue), the read on `readQueue` (Engine's serial
/// queue); neither is the main thread, and neither waits for the other.
final class SpaceReadCheck: @unchecked Sendable {
    /// Defaults key for the hidden off switch: `defaults write <app id> SpaceReadsDisabled -bool YES`.
    static let disabledDefaultsKey = "SpaceReadsDisabled"
    /// Second hidden switch, for the discovery of windows on desktops never shown:
    /// `defaults write <app id> HiddenWindowDiscoveryDisabled -bool YES`. Read on launch.
    static let hiddenDiscoveryDisabledDefaultsKey = "HiddenWindowDiscoveryDisabled"

    private let source: SpaceSource
    private let marker: SpaceReadMarkerStore
    private let ioQueue: DispatchQueue
    private let disabled: Bool
    private let stamp: String

    /// `stamp` names this build and macOS. A marker left by another stamp is stale: the
    /// feature is tried again after an update of WindowHarbor or of macOS.
    init(source: SpaceSource, marker: SpaceReadMarkerStore, ioQueue: DispatchQueue,
         disabled: Bool, stamp: String = SpaceReadCheck.currentStamp()) {
        self.source = source
        self.marker = marker
        self.ioQueue = ioQueue
        self.disabled = disabled
        self.stamp = stamp
    }

    static func currentStamp() -> String {
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "dev"
        return "build=\(build) os=\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Runs the check once. `completion` is called on `readQueue`.
    func run(readQueue: DispatchQueue, completion: @escaping (SpaceAvailability) -> Void) {
        if disabled {
            readQueue.async { completion(SpaceAvailability(state: .disabled)) }
            return
        }
        let source = self.source, marker = self.marker, stamp = self.stamp, ioQueue = self.ioQueue
        // The symbol lookup is the first private call; keep it off the main thread.
        readQueue.async {
            let missing = source.missingSymbols
            guard missing.isEmpty else {
                completion(SpaceAvailability(state: .missingSymbols, missingSymbols: missing))
                return
            }
            ioQueue.async {
                if let found = marker.read(), found == stamp {
                    readQueue.async { completion(SpaceAvailability(state: .guardTripped)) }
                    return
                }
                guard marker.write(stamp) else {
                    // Without the marker the guard cannot work, so nothing is read.
                    readQueue.async { completion(SpaceAvailability(state: .guardTripped)) }
                    return
                }
                // The marker is on disk; only now does the first read start.
                readQueue.async {
                    let raw = source.managedDisplaySpaces()
                    let result: SpaceAvailability
                    switch raw.map(SpaceMapParser.parse) {
                    case .map(let map, let skipped)?:
                        result = SpaceAvailability(state: .ready, map: map, skippedEntries: skipped)
                    case .unexpectedShape?:
                        result = SpaceAvailability(state: .unexpectedShape)
                    case nil:
                        // The call answered nothing; today's behaviour, without blaming the macOS version.
                        result = SpaceAvailability(state: .missingSymbols)
                    }
                    // The read has finished without a crash.
                    ioQueue.async { marker.clear() }
                    completion(result)
                }
            }
        }
    }
}

/// `--diagnose`: the same launch check as the app, on its own queue, printed as text.
/// Prints the source state and the parsed map: display id prefixes, Space ids, kinds, current
/// Space. No titles.
enum SpaceDiagnosis {
    static func lines(source: SpaceSource = SkyLightSpaceSource.shared,
                      marker: SpaceReadMarkerStore = FileSpaceReadMarkerStore.standard,
                      disabled: Bool = UserDefaults.standard.bool(forKey: SpaceReadCheck.disabledDefaultsKey),
                      timeout: TimeInterval = 10) -> [String] {
        let readQueue = DispatchQueue(label: "app.windowharbor.diagnose-spaces", qos: .utility)
        let done = DispatchSemaphore(value: 0)
        let box = OSAllocatedUnfairLock<SpaceAvailability?>(initialState: nil)
        SpaceReadCheck(source: source, marker: marker, ioQueue: ProfileWork.queue, disabled: disabled)
            .run(readQueue: readQueue) { availability in
                box.withLock { $0 = availability }
                done.signal()
            }
        guard done.wait(timeout: .now() + timeout) == .success, let availability = box.withLock({ $0 }) else {
            return ["Space source: no answer within \(Int(timeout)) seconds"]
        }
        return render(availability)
    }

    static func render(_ availability: SpaceAvailability) -> [String] {
        var header = "Space source: \(availability.state.rawValue)"
        if !availability.missingSymbols.isEmpty { header += " missing=\(availability.missingSymbols.joined(separator: ","))" }
        guard let map = availability.map else { return [header] }
        var lines = [header + " mode=\(map.mode == .shared ? "shared" : "perDisplay") skipped=\(availability.skippedEntries)"]
        lines += map.summaryLines.map { "Space map: " + $0 }
        return lines
    }
}
