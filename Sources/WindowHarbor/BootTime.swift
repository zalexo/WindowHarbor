import Foundation

/// When this Mac started, from `kern.boottime`. A read of one number; no window, no permission.
/// Stored with the desktops of a profile so that their UUIDs are trusted only until the next restart.
enum SystemBootTime {
    static func current() -> Date? {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0, value.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(value.tv_sec))
    }
}
