import Foundation
import os
import HarborCore

/// Counts `activeSpaceDidChange` notifications in this process.
/// This is not an Apple Space id and is never written into the profile.
enum SpaceSession {
    private static let epoch = OSAllocatedUnfairLock(initialState: 0)

    static var current: Int { epoch.withLock { $0 } }

    @discardableResult
    static func noteChange() -> Int {
        epoch.withLock { value in
            value += 1
            return value
        }
    }
}

/// Local unified log for Console and `log show`. No network sink and no AX calls.
/// `write` enqueues onto `ProfileWork.queue` and returns; the caller does not log.
enum TraceLog {
    static let subsystem = "info.mind-tech.mac.windowharbor"

    private static let launchLog = Logger(subsystem: subsystem, category: "launch")
    private static let engineLog = Logger(subsystem: subsystem, category: "engine")
    private static let displaysLog = Logger(subsystem: subsystem, category: "displays")
    private static let accessibilityLog = Logger(subsystem: subsystem, category: "accessibility")
    private static let profileLog = Logger(subsystem: subsystem, category: "profile")
    private static let spaceLog = Logger(subsystem: subsystem, category: "space")
    private static let windowLog = Logger(subsystem: subsystem, category: "window")
    /// Compared only. Display arrangement strings stay in memory and are never logged.
    private static let displaySignature = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static let fileStore: DiagnosticLogStore = {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowHarbor", isDirectory: true)
        return DiagnosticLogStore(directoryURL: directory)
    }()
    /// Used only inside `ProfileWork.queue` blocks; the lock satisfies Sendable, not ordering.
    private static let fileRepeats = OSAllocatedUnfairLock(initialState: TraceRepeatFilter())

    static func write(_ event: TraceEvent) {
        let line = event.message
        let log = logger(for: event.category)
        let timestamp = Date()
        let writeFile = !CommandLine.arguments.contains("--diagnose")
        ProfileWork.queue.async {
            log.notice("\(line, privacy: .public)")
            guard writeFile,
                  let admitted = fileRepeats.withLock({ $0.admit(event, at: timestamp) }) else { return }
            try? fileStore.append(admitted, at: timestamp)
        }
    }

    static func displaySnapshotIfChanged(count: Int, usable: Bool, ids: [String], signature: String) {
        let changed = displaySignature.withLock { last in
            let changed = last != signature
            if changed { last = signature }
            return changed
        }
        guard changed else { return }
        write(TraceEvent.displaySnapshot(count: count, usable: usable, ids: ids))
    }

    private static func logger(for category: String) -> Logger {
        switch category {
        case "launch": return launchLog
        case "engine": return engineLog
        case "displays": return displaysLog
        case "accessibility": return accessibilityLog
        case "profile": return profileLog
        case "space": return spaceLog
        case "window": return windowLog
        default: return engineLog
        }
    }
}
