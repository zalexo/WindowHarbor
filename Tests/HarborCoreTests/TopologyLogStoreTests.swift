import Foundation
import Testing
@testable import HarborCore

struct TopologyLogStoreTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    private func event(_ sequence: UInt64) -> TopologyEvent {
        TopologyEvent(monotonicTime: 12, sequence: sequence, epoch: 1)
    }
    private func events(_ url: URL) throws -> [TopologyEvent] {
        try Data(contentsOf: url).split(separator: 0x0A).map {
            try JSONDecoder().decode(TopologyEvent.self, from: Data($0))
        }
    }
    private func mode(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func rotationKeepsTwoCompleteOrderedGenerationsAtTheExactLimit() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let rowBytes = try JSONEncoder().encode(event(1)).count + 1
        let store = TopologyLogStore(directoryURL: root, maxBytes: rowBytes * 2)
        for number in 1...5 { try store.append(event(UInt64(number))) }
        #expect(try events(store.rotatedLogURL).map(\.sequence) == [3, 4])
        #expect(try events(store.logURL).map(\.sequence) == [5])
        #expect(try Data(contentsOf: store.rotatedLogURL).count == store.maxBytes)
        #expect(try Data(contentsOf: store.logURL).count <= store.maxBytes)
        #expect(try mode(root) == 0o700)
        #expect(try mode(store.logURL) == 0o600)
        #expect(try mode(store.rotatedLogURL) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() ==
                ["topology-log.jsonl", "topology-log.jsonl.1"])
    }

    @Test func oldUnboundedJournalsAreReducedToWholeTrailingRows() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let rowBytes = try JSONEncoder().encode(event(1)).count + 1
        let store = TopologyLogStore(directoryURL: root, maxBytes: rowBytes * 3 + 7)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var old = Data()
        for number in 1...9 {
            old.append(try JSONEncoder().encode(event(UInt64(number))))
            old.append(0x0A)
        }
        for url in [store.logURL, store.rotatedLogURL] { try old.write(to: url) }
        let profile = root.appendingPathComponent("profiles.json")
        try Data("untouched profile".utf8).write(to: profile)
        try store.prepare()
        for url in [store.logURL, store.rotatedLogURL] {
            #expect(try Data(contentsOf: url).count <= store.maxBytes)
            #expect(try events(url).map(\.sequence) == [7, 8, 9])
            #expect(try mode(url) == 0o600)
        }
        #expect(try String(contentsOf: profile, encoding: .utf8) == "untouched profile")
    }

    @Test func oversizedEventIsRejectedWithoutRotatingOrChangingHistory() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TopologyLogStore(directoryURL: root, maxBytes: 128)
        try store.append(event(1))
        let before = try Data(contentsOf: store.logURL)
        var huge = event(2)
        huge.workspaceNotification = String(repeating: "x", count: 129)
        #expect(throws: TopologyLogError.self) { try store.append(huge) }
        #expect(try Data(contentsOf: store.logURL) == before)
        #expect(!FileManager.default.fileExists(atPath: store.rotatedLogURL.path))
    }

    @Test func nonRegularLogFailsWithoutReplacingIt() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TopologyLogStore(directoryURL: root)
        try FileManager.default.createDirectory(at: store.logURL, withIntermediateDirectories: true)
        #expect(throws: TopologyLogError.self) { try store.append(event(1)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.logURL.path).isEmpty)
    }
    @Test func danglingSymlinkIsRejectedWithoutCreatingItsTarget() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TopologyLogStore(directoryURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("must-not-exist")
        try FileManager.default.createSymbolicLink(at: store.logURL, withDestinationURL: target)
        #expect(throws: TopologyLogError.self) { try store.append(event(1)) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: store.logURL.path) == target.path)
    }

}
