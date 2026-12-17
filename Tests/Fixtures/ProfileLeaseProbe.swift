import Darwin
import Foundation

// Compiled by ProfileWriterLeaseTests with the production Core sources. No AppKit or AX.
@main
enum ProfileLeaseProbe {
    static func main() {
        guard CommandLine.arguments.count == 3 else { exit(64) }
        do {
            let lease = try ProfileWriterLease.acquire(for: URL(fileURLWithPath: CommandLine.arguments[2]))
            let store = ProfileStore(url: lease.profileURL, writerLease: lease)
            let snapshot = try store.load()
            if CommandLine.arguments[1] == "hold" {
                print("ready")
                fflush(stdout)
                var byte: UInt8 = 0
                _ = Darwin.read(STDIN_FILENO, &byte, 1)
                withExtendedLifetime(store) {}
            } else {
                try store.save(snapshot)
                print("saved")
            }
        } catch ProfileWriterLeaseError.profileInUse {
            print("in-use")
            exit(75)
        } catch {
            fputs("\(error)\n", stderr)
            exit(1)
        }
    }
}
