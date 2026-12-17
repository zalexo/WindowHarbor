import Darwin
import Foundation

public enum ProfileWriterLeaseError: Error, Equatable, LocalizedError {
    case profileInUse
    case invalidLockFile
    case profileMismatch
    case systemError(Int32)

    public var errorDescription: String? {
        switch self {
        case .profileInUse: return "WindowHarbor is already using this profile. Quit the running copy before starting another."
        case .invalidLockFile: return "The profile lock is not a regular file. Startup cancelled."
        case .profileMismatch: return "The writer lease belongs to another profile."
        case .systemError(let code): return "Could not lock the profile (system error \(code)). Startup cancelled."
        }
    }
}

/// One cooperating writer for a profile's entire load/modify/save session.
/// Acquire on the profile IO queue, before loading a snapshot or starting AX work.
/// Never unlink the companion file: doing so would allow locks on different inodes.
public final class ProfileWriterLease {
    public let profileURL: URL
    private let descriptor: Int32

    private init(profileURL: URL, descriptor: Int32) {
        self.profileURL = profileURL
        self.descriptor = descriptor
    }

    public static func acquire(for profileURL: URL) throws -> ProfileWriterLease {
        guard profileURL.isFileURL else { throw ProfileWriterLeaseError.profileMismatch }
        let folder = profileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        // Resolve directory aliases, while keeping the profile filename stable across atomic saves.
        let canonical = folder.resolvingSymlinksInPath().appendingPathComponent(profileURL.lastPathComponent)
        let lockURL = canonical.appendingPathExtension("lock")
        let fd = lockURL.path.withCString {
            Darwin.open($0, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        }
        guard fd >= 0 else { throw ProfileWriterLeaseError.systemError(errno) }
        var acquired = false
        defer { if !acquired { Darwin.close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ProfileWriterLeaseError.systemError(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ProfileWriterLeaseError.invalidLockFile }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            if code == EWOULDBLOCK { throw ProfileWriterLeaseError.profileInUse }
            throw ProfileWriterLeaseError.systemError(code)
        }
        guard fchmod(fd, mode_t(0o600)) == 0 else { throw ProfileWriterLeaseError.systemError(errno) }
        acquired = true
        return ProfileWriterLease(profileURL: canonical, descriptor: fd)
    }

    deinit { Darwin.close(descriptor) } // Kernel releases the lock on the final close, including process exit.
}
