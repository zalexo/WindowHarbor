import Foundation

/// Keeps `trace.log` from filling with the lines every window scan writes while nothing changes.
///
/// Each scan writes the same few lines: the accessibility scan, the Space read, window matching,
/// and a capture that was unchanged or skipped. With three displays they took 96% of the file on
/// 28 November 2026, so two 2 MiB generations held about ten hours. This filter writes such a line
/// only when it differs from the last written line of its kind (ignoring the measured duration),
/// or when an hour has passed since that line. The written line then ends with `repeated=N`: the
/// number of identical lines of its kind left out since the previous one.
///
/// Every other line passes unchanged. The filter applies to the file only; the unified log keeps
/// every line. It holds no window data, only the last line of each kind, and is not thread-safe:
/// call it on `ProfileWork.queue`, where file lines are written in order.
public struct TraceRepeatFilter: Sendable {
    public static let defaultHeartbeat: TimeInterval = 3600

    /// Lines every window scan writes. Only these may be left out.
    static let periodicKinds: [(category: String, prefix: String)] = [
        ("accessibility", "phase=scan "),
        ("space", "phase=read "),
        ("engine", "phase=windowMatching "),
        ("engine", "outcome=unchanged "),
        ("engine", "outcome=skipped "),
    ]

    private struct Last: Sendable {
        var signature: String
        var writtenAt: Date
        var left: Int
    }

    public let heartbeat: TimeInterval
    private var last: [String: Last] = [:]

    public init(heartbeat: TimeInterval = TraceRepeatFilter.defaultHeartbeat) {
        self.heartbeat = heartbeat
    }

    /// The event to write, or nil when it repeats the last written line of its kind.
    public mutating func admit(_ event: TraceEvent, at date: Date) -> TraceEvent? {
        guard let kind = Self.kind(of: event) else { return event }
        let signature = Self.signature(of: event.message)
        if var previous = last[kind], previous.signature == signature {
            let age = date.timeIntervalSince(previous.writtenAt)
            if age >= 0, age < heartbeat {
                previous.left += 1
                last[kind] = previous
                return nil
            }
        }
        let left = last[kind]?.left ?? 0
        last[kind] = Last(signature: signature, writtenAt: date, left: 0)
        guard left > 0 else { return event }
        return TraceEvent(category: event.category, message: event.message + " repeated=\(left)")
    }

    static func kind(of event: TraceEvent) -> String? {
        for kind in periodicKinds where event.category == kind.category && event.message.hasPrefix(kind.prefix) {
            return kind.category + " " + kind.prefix
        }
        return nil
    }

    /// The line without its measured duration, which changes on every read.
    static func signature(of message: String) -> String {
        message.split(separator: " ").filter { !$0.hasPrefix("spaceReadMs=") }.joined(separator: " ")
    }
}
