import Foundation
import HarborCore
import os
import Testing
@testable import WindowHarbor

// Fake C entry points for the lookup. They return invented values and touch no real window.
private let fakeMain: @convention(c) () -> Int32 = { 7 }
private let fakeMainZero: @convention(c) () -> Int32 = { 0 }
private let fakeDisplaySpaces: @convention(c) (Int32) -> Unmanaged<CFArray>? = { _ in
    let spaces: [[String: Any]] = [["ManagedSpaceID": 5, "uuid": "", "type": 0]]
    let display: [String: Any] = ["Display Identifier": "Main", "Current Space": ["ManagedSpaceID": 5], "Spaces": spaces]
    return Unmanaged.passRetained([display] as CFArray)
}
private let fakeSpacesForWindows: @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>? = { _, _, windows in
    // Echoes the number of windows asked for, so the test can prove one window per call.
    Unmanaged.passRetained([NSNumber(value: CFArrayGetCount(windows))] as CFArray)
}

private func pointer<T>(_ function: T) -> UnsafeMutableRawPointer { unsafeBitCast(function, to: UnsafeMutableRawPointer.self) }

struct SkyLightSpaceSourceTests {
    private func lookup(without hidden: Set<String> = [], main: UnsafeMutableRawPointer = pointer(fakeMain),
                        names: OSAllocatedUnfairLock<[String]>? = nil) -> SkyLightSpaceSource.Lookup {
        { name in
            names?.withLock { $0.append(name) }
            guard !hidden.contains(name) else { return nil }
            switch name {
            case "SLSMainConnectionID", "CGSMainConnectionID": return main
            case "SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces": return pointer(fakeDisplaySpaces)
            case "SLSCopySpacesForWindows", "CGSCopySpacesForWindows": return pointer(fakeSpacesForWindows)
            default: return nil
            }
        }
    }

    @Test func allSymbolsFoundGivesTheUntypedArray() throws {
        let source = SkyLightSpaceSource(lookup: lookup())
        #expect(source.missingSymbols.isEmpty)
        let raw = try #require(source.managedDisplaySpaces())
        guard case .map(let map, _) = SpaceMapParser.parse(raw) else { Issue.record("not parsed"); return }
        #expect(map.mode == .shared)
    }

    @Test func missingSymbolIsNamedAndNothingIsCalled() {
        let source = SkyLightSpaceSource(lookup: lookup(without: ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"]))
        #expect(source.missingSymbols == ["SLSCopySpacesForWindows"])
        #expect(source.managedDisplaySpaces() == nil)
        #expect(source.spaces(ofWindow: 1) == nil)
    }

    @Test func olderCGSNameIsTheSecondTry() {
        let source = SkyLightSpaceSource(lookup: lookup(without: ["SLSMainConnectionID"]))
        #expect(source.missingSymbols.isEmpty)
    }

    @Test func lookupIsDeferredUntilFirstUseAndResolvedOnce() {
        let names = OSAllocatedUnfairLock<[String]>(initialState: [])
        let source = SkyLightSpaceSource(lookup: lookup(names: names))
        #expect(names.withLock { $0.isEmpty })
        _ = source.missingSymbols
        let count = names.withLock { $0.count }
        _ = source.managedDisplaySpaces()
        _ = source.missingSymbols
        #expect(names.withLock { $0.count } == count)
    }

    @Test func zeroConnectionAnswersNil() {
        let source = SkyLightSpaceSource(lookup: lookup(main: pointer(fakeMainZero)))
        #expect(source.managedDisplaySpaces() == nil)
        #expect(source.spaces(ofWindow: 1) == nil)
    }

    @Test func eachWindowIsAskedAboutAloneInOneCall() {
        let source = SkyLightSpaceSource(lookup: lookup())
        #expect(source.spaces(ofWindow: 41) == [1])
    }
}

private final class FakeSource: SpaceSource, @unchecked Sendable {
    var missing: [String] = []
    var array: [Any]?
    private let log: OSAllocatedUnfairLock<[String]>
    init(array: [Any]?, log: OSAllocatedUnfairLock<[String]>) { self.array = array; self.log = log }
    var missingSymbols: [String] { log.withLock { $0.append("symbols") }; return missing }
    func managedDisplaySpaces() -> [Any]? { log.withLock { $0.append("read") }; return array }
    func spaces(ofWindow number: UInt32) -> [UInt64]? { log.withLock { $0.append("window") }; return nil }
}

private final class FakeMarkerStore: SpaceReadMarkerStore, @unchecked Sendable {
    var text: String?
    var failWrite = false
    private let log: OSAllocatedUnfairLock<[String]>
    init(text: String? = nil, log: OSAllocatedUnfairLock<[String]>) { self.text = text; self.log = log }
    func read() -> String? { log.withLock { $0.append("markerRead") }; return text }
    func write(_ text: String) -> Bool {
        log.withLock { $0.append("markerWrite") }
        guard !failWrite else { return false }
        self.text = text; return true
    }
    func clear() { log.withLock { $0.append("markerClear") }; text = nil }
}

private let goodArray: [Any] = [[
    "Display Identifier": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
    "Current Space": ["ManagedSpaceID": 5],
    "Spaces": [["ManagedSpaceID": 5, "uuid": "", "type": 0], ["ManagedSpaceID": 6, "uuid": "22222222-2222-2222-2222-222222222222", "type": 4]],
] as [String: Any]]

struct SpaceReadCheckTests {
    private let stamp = "build=1 os=test"

    private func run(source: FakeSource, marker: FakeMarkerStore, disabled: Bool = false,
                     log: OSAllocatedUnfairLock<[String]>) async -> (SpaceAvailability, Bool) {
        let io = DispatchQueue(label: "test.io")
        let reads = DispatchQueue(label: "test.reads")
        let check = SpaceReadCheck(source: source, marker: marker, ioQueue: io, disabled: disabled, stamp: stamp)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<(SpaceAvailability, Bool), Never>) in
            check.run(readQueue: reads) { availability in
                continuation.resume(returning: (availability, Thread.isMainThread))
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in io.async { c.resume() } }
        return result
    }

    @Test(.timeLimit(.minutes(1))) func readyReadsOnceAfterTheMarkerIsWrittenAndClearsIt() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (availability, onMain) = await run(source: FakeSource(array: goodArray, log: log),
                                               marker: FakeMarkerStore(log: log), log: log)
        #expect(availability.state == .ready)
        #expect(availability.map?.displays.first?.spaces.map(\.id) == [5, 6])
        #expect(availability.menuNotice == nil)
        #expect(!onMain)
        let events = log.withLock { $0 }
        #expect(events == ["symbols", "markerRead", "markerWrite", "read", "markerClear"])
    }

    @Test(.timeLimit(.minutes(1))) func leftoverMarkerOfThisBuildTurnsReadsOff() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (availability, _) = await run(source: FakeSource(array: goodArray, log: log),
                                          marker: FakeMarkerStore(text: stamp, log: log), log: log)
        #expect(availability.state == .guardTripped)
        #expect(availability.menuNotice == "Reading desktops does not work correctly on this macOS version. WindowHarbor needs an update.")
        #expect(!log.withLock { $0 }.contains("read"))
        #expect(!log.withLock { $0 }.contains("markerClear"))
    }

    @Test(.timeLimit(.minutes(1))) func markerOfAnotherBuildIsStaleAndReadsAreTriedAgain() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (availability, _) = await run(source: FakeSource(array: goodArray, log: log),
                                          marker: FakeMarkerStore(text: "build=0 os=test", log: log), log: log)
        #expect(availability.state == .ready)
    }

    @Test(.timeLimit(.minutes(1))) func failedMarkerWriteMeansNoRead() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let marker = FakeMarkerStore(log: log)
        marker.failWrite = true
        let (availability, _) = await run(source: FakeSource(array: goodArray, log: log), marker: marker, log: log)
        #expect(availability.state == .guardTripped)
        #expect(!log.withLock { $0 }.contains("read"))
    }

    @Test(.timeLimit(.minutes(1))) func disabledSwitchCallsNothing() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (availability, _) = await run(source: FakeSource(array: goodArray, log: log),
                                          marker: FakeMarkerStore(log: log), disabled: true, log: log)
        #expect(availability.state == .disabled)
        #expect(availability.menuNotice == "Desktop reading is turned off.")
        #expect(log.withLock { $0 }.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func missingSymbolsReadNothingAndWriteNoMarker() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let source = FakeSource(array: goodArray, log: log)
        source.missing = ["SLSCopySpacesForWindows"]
        let (availability, _) = await run(source: source, marker: FakeMarkerStore(log: log), log: log)
        #expect(availability.state == .missingSymbols)
        #expect(availability.missingSymbols == ["SLSCopySpacesForWindows"])
        #expect(availability.menuNotice == "Desktops are unavailable on this macOS.")
        #expect(log.withLock { $0 } == ["symbols"])
    }

    @Test(.timeLimit(.minutes(1))) func unexpectedShapeIsReportedAndTheMarkerIsStillCleared() async {
        let log = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (availability, _) = await run(source: FakeSource(array: ["nonsense"], log: log),
                                          marker: FakeMarkerStore(log: log), log: log)
        #expect(availability.state == .unexpectedShape)
        #expect(availability.menuNotice?.contains("needs an update") == true)
        #expect(log.withLock { $0 }.last == "markerClear")
    }

    @Test func diagnosisLinesShowStateAndMapWithoutTitles() {
        let map = SpaceMap(mode: .perDisplay, displays: [DisplaySpaces(
            displayID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", currentSpaceID: 5,
            spaces: [SpaceEntry(id: 5, uuid: nil, kind: .desktop), SpaceEntry(id: 6, uuid: "22222222-2222-2222-2222-222222222222", kind: .fullscreen)])])
        let lines = SpaceDiagnosis.render(SpaceAvailability(state: .ready, map: map))
        #expect(lines == ["Space source: ready mode=perDisplay skipped=0",
                          "Space map: display=AAAAAAAA current=5 spaces=5/desktop/-,6/fullscreen/22222222"])
        #expect(SpaceDiagnosis.render(SpaceAvailability(state: .guardTripped)) == ["Space source: guardTripped"])
    }

    @Test func fileMarkerStoreRoundTrips() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("space-marker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileSpaceReadMarkerStore(url: folder.appendingPathComponent("nested/space-read.marker"))
        #expect(store.read() == nil)
        #expect(store.write("build=1"))
        #expect(store.read() == "build=1")
        store.clear()
        #expect(store.read() == nil)
    }
}
