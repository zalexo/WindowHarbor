import ApplicationServices
import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

/// The search for windows on desktops never shown, in the registry. A fake probe makes elements out of invented process
/// ids; no real remote token, window or Accessibility call is made.
private final class FakeWorld {
    /// element id -> window number, per process. Everything else answers "no element".
    var windows: [Int32: [UInt64: UInt32]] = [:]
    var made: [(pid: Int32, id: UInt64)] = []
    var clockNow: UInt64 = 1_000
    var stepPerMake: UInt64 = 1
    /// Distinct fake elements: each (pid, id) maps to its own invented application element.
    private var serial: Int32 = -2000
    private var cache: [String: AXUIElement] = [:]
    var numbersOfElements: [String: UInt32] = [:]
    var roles: [UInt64: String] = [:]

    func probe() -> HiddenWindowProbe {
        HiddenWindowProbe(
            element: { [unowned self] pid, id in
                made.append((pid, id))
                clockNow += stepPerMake
                guard let number = windows[pid]?[id] else { return nil }
                let name = "\(pid)/\(id)"
                if let known = cache[name] { return known }
                serial -= 1
                let element = AXUIElementCreateApplication(serial)
                cache[name] = element
                numbersOfElements[Self.key(element)] = number
                return element
            },
            role: { _ in "AXWindow" },
            subrole: { _ in "AXStandardWindow" },
            number: { [unowned self] in numbersOfElements[Self.key($0)] },
            clock: { [unowned self] in clockNow })
    }

    static func key(_ element: AXUIElement) -> String { "\(CFHash(element))" }
    func number(of element: AXUIElement) -> UInt32? { numbersOfElements[Self.key(element)] }
}

private let launch = Date(timeIntervalSince1970: 500)

private func makeRegistry(_ world: FakeWorld, limits: HiddenDiscoveryLimits = .standard, probe: Bool = true,
                          processes: [Int32] = [501, 502]) -> AccessibilityRegistry {
    let registry = AccessibilityRegistry(directWindowNumber: { world.number(of: $0) },
                                         hiddenProbe: probe ? world.probe() : nil,
                                         discoveryLimits: limits, launchDateOf: { _ in launch })
    registry.latestProcesses = Dictionary(uniqueKeysWithValues: processes.map { ($0, (launch, "example.app\($0)")) })
    registry.enableWindowNumbers()
    _ = registry.enableHiddenDiscovery()
    return registry
}

struct HiddenWindowRegistryTests {
    @Test func aMissingSymbolOrASwitchedOffRegistryMakesNoElement() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let noProbe = makeRegistry(world, probe: false)
        #expect(noProbe.enableHiddenDiscovery() == false)
        #expect(noProbe.discoverHiddenWindows(wanted: [501: [700]], force: true).summary == nil)
        let off = AccessibilityRegistry(hiddenProbe: world.probe(), launchDateOf: { _ in launch })
        off.latestProcesses = [501: (launch, "example.app")]
        // Never enabled: the Engine does not enable it when the hidden switch is set.
        #expect(off.discoverHiddenWindows(wanted: [501: [700]], force: true).added.isEmpty)
        #expect(world.made.isEmpty)
    }

    @Test func onlyTheWantedProcessIsSearchedAndFoundWindowsJoinTheRegistry() {
        let world = FakeWorld(); world.windows = [501: [3: 700, 9: 701], 502: [4: 800]]
        let registry = makeRegistry(world)
        let outcome = registry.discoverHiddenWindows(wanted: [501: [700, 701]], force: false)
        #expect(Set(outcome.added.compactMap(\.windowNumber)) == [700, 701])
        #expect(outcome.added.allSatisfy { $0.origin.isDiscovered && $0.pid == 501 && $0.launchDate == launch })
        #expect(outcome.added.allSatisfy { $0.identity.bundleID == "example.app501" })
        #expect(Set(outcome.added.map(\.identity.sessionID)).count == 2)
        #expect(world.made.allSatisfy { $0.pid == 501 })
        let summary = outcome.summary
        #expect(summary?.processes == 1 && summary?.wanted == 2 && summary?.found == 2)
        // It stopped right after the last wanted id, and nothing is left to look for.
        #expect(summary?.scannedIDs == 10 && summary?.budgetHit == false && summary?.unfinished == 0)
        #expect(registry.registeredWindows.count == 2)
        #expect(registry.windowNumbers().values.sorted() == [700, 701])
    }

    @Test func aProcessIsSearchedAgainOnlyForNewNumbersOrAfterSettle() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let top = Int(HiddenDiscoveryLimits.standard.maxElementID)
        // 701 does not exist: the search runs to the last id and finds only 700.
        let first = registry.discoverHiddenWindows(wanted: [501: [700, 701]], force: false)
        #expect(world.made.count == top)
        #expect(first.summary?.unfinished == 0)
        // Same wanted set: nothing.
        #expect(registry.discoverHiddenWindows(wanted: [501: [701]], force: false).summary == nil)
        #expect(world.made.count == top)
        // A new number: a search again, from zero.
        world.windows[501]?[5] = 702
        let again = registry.discoverHiddenWindows(wanted: [501: [701, 702]], force: false)
        #expect(again.summary?.found == 1 && again.added.first?.windowNumber == 702)
        // After settle: once more for numbers tried before.
        let forced = world.made.count
        _ = registry.discoverHiddenWindows(wanted: [501: [701]], force: true)
        #expect(world.made.count == forced + top)
    }

    @Test func aRelaunchedProcessOrAnExitForgetsTheCursor() {
        let world = FakeWorld(); world.windows = [:]
        let registry = makeRegistry(world)
        let top = Int(HiddenDiscoveryLimits.standard.maxElementID)
        _ = registry.discoverHiddenWindows(wanted: [501: [700]], force: false)
        #expect(world.made.count == top)
        // The process exits: it leaves the process list.
        registry.latestProcesses = [502: (launch, "example.app502")]
        _ = registry.discoverHiddenWindows(wanted: [502: [800]], force: false)
        // The same pid comes back with another launch date and the same window number.
        registry.latestProcesses = [501: (Date(timeIntervalSince1970: 900), "example.app501")]
        let before = world.made.count
        _ = registry.discoverHiddenWindows(wanted: [501: [700]], force: false)
        #expect(world.made.count - before == top)
    }

    // MARK: slices

    /// A small world where one slice reaches only a few ids: each element made costs 10 ns of the clock.
    private func sliced(maxID: UInt64 = 40, perProcess: UInt64 = 100, total: UInt64 = 150)
        -> (FakeWorld, HiddenDiscoveryLimits) {
        let world = FakeWorld()
        world.stepPerMake = 10
        return (world, HiddenDiscoveryLimits(maxElementID: maxID, perProcessNanoseconds: perProcess,
                                             totalNanoseconds: total))
    }

    @Test func aSearchResumesInTheNextScanAndNeverTriesAnIdTwice() {
        let (world, limits) = sliced()
        world.windows = [501: [25: 700]]
        let registry = makeRegistry(world, limits: limits)
        var added: [LiveWindow] = []
        var slices = 0
        while added.isEmpty, slices < 20 {
            let outcome = registry.discoverHiddenWindows(wanted: [501: [700]], force: false)
            let summary = try! #require(outcome.summary)
            #expect(summary.milliseconds >= 0)
            if added.isEmpty && outcome.added.isEmpty { #expect(summary.budgetHit && summary.unfinished == 1) }
            added += outcome.added
            slices += 1
        }
        #expect(added.first?.windowNumber == 700)
        #expect(slices > 1)
        // Ids 0 to 25 once each, in order.
        #expect(world.made.map(\.id) == Array(0...25))
    }

    @Test func eachScanStaysInsideTheSliceBudget() {
        let (world, limits) = sliced(maxID: 4000, perProcess: 100, total: 150)
        world.windows = [:]
        let registry = makeRegistry(world, limits: limits, processes: [501, 502, 503])
        for _ in 0..<5 {
            let before = world.made.count
            let started = world.clockNow
            let outcome = registry.discoverHiddenWindows(wanted: [501: [1], 502: [2], 503: [3]], force: false)
            let spent = world.clockNow - started
            // One element costs 10 ns; the scan budget is 150 ns, and one id may overrun it.
            #expect(spent <= 150 + 10)
            #expect(world.made.count - before <= 16)
            #expect(outcome.summary?.budgetHit == true)
            #expect(outcome.summary?.unfinished == 3)
            #expect(outcome.summary?.wanted == 3)
        }
    }

    @Test func aProcessCutOffByTheScanBudgetWaitsForTheNextScanNotForSettle() {
        let (world, limits) = sliced()
        world.windows = [:]
        let registry = makeRegistry(world, limits: limits, processes: [501, 502, 503])
        let wanted: [Int32: Set<UInt32>] = [501: [1], 502: [2], 503: [3]]
        _ = registry.discoverHiddenWindows(wanted: wanted, force: false)
        let first = Set(world.made.map(\.pid))
        #expect(first.count < 3)
        // The processes with the least progress go first, so the one left out is served next.
        world.made.removeAll()
        _ = registry.discoverHiddenWindows(wanted: wanted, force: false)
        #expect(!Set(world.made.map(\.pid)).isDisjoint(with: Set([501, 502, 503]).subtracting(first)))
    }

    @Test func theSearchEndsWhenEveryWantedNumberIsFoundAndLaterScansDoNothing() {
        let (world, limits) = sliced()
        world.windows = [501: [2: 700, 20: 701]]
        let registry = makeRegistry(world, limits: limits)
        var found = Set<UInt32>()
        var last: HiddenDiscoverySummary?
        for _ in 0..<10 where found.count < 2 {
            let outcome = registry.discoverHiddenWindows(wanted: [501: Set<UInt32>([700, 701]).subtracting(found)], force: false)
            found.formUnion(outcome.added.compactMap(\.windowNumber))
            last = outcome.summary
        }
        #expect(found == [700, 701])
        #expect(last?.unfinished == 0)
        let made = world.made.count
        // Nothing wanted any more: no summary, no element.
        #expect(registry.discoverHiddenWindows(wanted: [:], force: false).summary == nil)
        #expect(world.made.count == made)
    }

    @Test func aNewWantedNumberRestartsTheProcessFromZero() {
        let (world, limits) = sliced()
        world.windows = [501: [30: 700, 1: 701]]
        let registry = makeRegistry(world, limits: limits)
        _ = registry.discoverHiddenWindows(wanted: [501: [700]], force: false)
        let reached = world.made.map(\.id).max() ?? 0
        #expect(reached > 1 && reached < 30)
        world.made.removeAll()
        let outcome = registry.discoverHiddenWindows(wanted: [501: [700, 701]], force: false)
        #expect(world.made.first?.id == 0)
        #expect(outcome.added.compactMap(\.windowNumber) == [701])
    }

    @Test func aFinishedSearchRestsAndSettleStartsItAgain() {
        let (world, limits) = sliced(maxID: 12)
        world.windows = [:]
        let registry = makeRegistry(world, limits: limits)
        var scans = 0
        while scans < 10, registry.discoverHiddenWindows(wanted: [501: [700]], force: false).summary != nil { scans += 1 }
        #expect(scans >= 2 && scans < 10)
        let tried = world.made.count
        #expect(tried == 12)
        #expect(registry.discoverHiddenWindows(wanted: [501: [700]], force: false).summary == nil)
        let forced = registry.discoverHiddenWindows(wanted: [501: [700]], force: true)
        #expect(forced.summary != nil && world.made.count > tried)
    }

    @Test func theWantedCountIncludesProcessesTheScanDidNotReach() {
        let (world, limits) = sliced()
        world.windows = [:]
        let registry = makeRegistry(world, limits: limits, processes: [501, 502, 503])
        let outcome = registry.discoverHiddenWindows(wanted: [501: [1, 4], 502: [2], 503: [3]], force: false)
        #expect(outcome.summary?.wanted == 4)
        #expect((outcome.summary?.processes ?? 3) < 3)
    }

    // MARK: no second identity

    @Test func aLaterPublicElementForTheSameWindowBindsToTheSameIdentity() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let found = registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added
        let held = try! #require(found.first)
        // Public Accessibility answers with another element for the same window number.
        let publicElement = AXUIElementCreateApplication(-3999)
        world.numbersOfElements[FakeWorld.key(publicElement)] = 700
        let bound = registry.registerPublic(publicElement, pid: 501, launchDate: launch, bundleID: "example.app501")
        #expect(bound.identity.sessionID == held.identity.sessionID)
        #expect(!bound.origin.isDiscovered)
        #expect(CFEqual(bound.element, publicElement))
        #expect(registry.registeredWindows.count == 1)
        #expect(registry.registeredWindows.first?.origin == .listed)
    }

    @Test func anEqualPublicElementKeepsTheIdentityAndEndsTheDiscoveredMark() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let held = try! #require(registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added.first)
        let bound = registry.registerPublic(held.element, pid: 501, launchDate: launch, bundleID: "example.app501")
        #expect(bound.identity.sessionID == held.identity.sessionID && bound.origin == .listed)
        #expect(registry.registeredWindows.count == 1)
    }

    @Test func aPublicElementOfAnotherWindowGetsItsOwnIdentity() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let held = try! #require(registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added.first)
        let other = AXUIElementCreateApplication(-3998)
        world.numbersOfElements[FakeWorld.key(other)] = 701
        let bound = registry.registerPublic(other, pid: 501, launchDate: launch, bundleID: "example.app501")
        #expect(bound.identity.sessionID != held.identity.sessionID)
        #expect(registry.registeredWindows.count == 2)
    }

    @Test func adoptingTheSameWindowNumberTwiceRegistersOnce() {
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let first = registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added
        let duplicate = AXUIElementCreateApplication(-3997)
        let again = registry.adoptDiscovered([(duplicate, 700)], processID: 501, launchDate: launch, bundleID: "example.app501")
        #expect(first.count == 1 && again.isEmpty && registry.registeredWindows.count == 1)
    }

    @Test func aDiscoveredWindowCarriesAnExactLifetimeReferenceFromItsNumber() {
        // So the saved row of the window is matched at the first save after launch.
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        registry.latestRecords = [SystemWindowRecord(processID: 501, windowID: 700, frame: Frame(x: 0, y: 0, width: 800, height: 600))]
        let added = registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added
        let lifetime = added.first?.identity.lifetime
        if SystemWindowMetadata.bootSessionID() != nil {
            #expect(lifetime?.windowID == 700 && lifetime?.processID == 501 && lifetime?.processLaunchDate == launch)
            #expect(lifetime?.isValid == true)
        } else {
            #expect(lifetime == nil)
        }
    }

    @Test func aDiscoveredTwinGetsNoLifetimeReference() {
        // Two system windows of one process at one frame: either number may come back next launch.
        let world = FakeWorld(); world.windows = [501: [3: 700]]
        let registry = makeRegistry(world)
        let frame = Frame(x: 0, y: 0, width: 800, height: 600)
        registry.latestRecords = [SystemWindowRecord(processID: 501, windowID: 700, frame: frame),
                                  SystemWindowRecord(processID: 501, windowID: 702, frame: frame)]
        let added = registry.discoverHiddenWindows(wanted: [501: [700]], force: false).added
        #expect(added.count == 1 && added.first?.identity.lifetime == nil)
    }

    // MARK: forgetting

    @Test func aDiscoveredWindowThatLeftTheListingIsForgotten() {
        let world = FakeWorld(); world.windows = [501: [3: 700, 4: 701]]
        let registry = makeRegistry(world)
        _ = registry.discoverHiddenWindows(wanted: [501: [700, 701]], force: false)
        registry.forgetVanishedDiscovered(owners: nil)             // no listing: nothing is decided
        #expect(registry.registeredWindows.count == 2)
        registry.forgetVanishedDiscovered(owners: [700: 501, 701: 999])  // 701 now belongs to another process
        #expect(registry.registeredWindows.compactMap(\.origin.discoveredNumber) == [700])
        registry.forgetVanishedDiscovered(owners: [:])
        #expect(registry.registeredWindows.isEmpty)
    }

    @Test func aListedWindowIsNeverForgottenByThatRule() {
        let registry = AccessibilityRegistry(hiddenProbe: nil)
        registry.latestProcesses = [501: (launch, "example.app")]
        let element = AXUIElementCreateApplication(-3996)
        _ = registry.registerPublic(element, pid: 501, launchDate: launch, bundleID: "example.app")
        registry.forgetVanishedDiscovered(owners: [:])
        #expect(registry.registeredWindows.count == 1)
    }

    /// Quit stops observing. If it then fails, the application goes on, and the windows it already
    /// knows must report moves again, not only windows opened later.
    @Test func windowsAlreadyKnownAreObservedAgainAfterObservingStopped() {
        var added: [String] = []
        let registry = AccessibilityRegistry(hiddenProbe: nil, launchDateOf: { _ in launch },
                                             addNotification: { _, _, name, _ in added.append(name) })
        let pid = ProcessInfo.processInfo.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        registry.startObserving(pid: pid, launchDate: launch, root: root)
        _ = registry.adoptDiscovered([(element: AXUIElementCreateApplication(-2999), number: 7)], processID: pid,
                                     launchDate: launch, bundleID: "example.app")
        let first = added.filter { $0 == kAXWindowMovedNotification }.count
        #expect(first == 1)
        registry.stopObserving()
        registry.startObserving(pid: pid, launchDate: launch, root: root)
        #expect(added.filter { $0 == kAXWindowMovedNotification }.count == 2)
        // Another launch of the process is another set of windows.
        registry.stopObserving()
        registry.startObserving(pid: pid, launchDate: launch.addingTimeInterval(60), root: root)
        #expect(added.filter { $0 == kAXWindowMovedNotification }.count == 2)
    }
}
