import Foundation
import Testing
@testable import HarborCore

struct LayoutSafetyTests {
    private let unit = Frame(x: 0, y: 0, width: 1, height: 1)

    private func saved(id: UUID = UUID(), axID: String? = "document-one",
                       display: String = "A", mode: WindowMode = .nativeFullScreen,
                       date: Double = 100) -> Placement {
        Placement(window: WindowIdentity(sessionID: id, bundleID: "example.app", accessibilityID: axID),
                  displayID: display, normalizedFrame: unit, mode: mode,
                  updatedAt: Date(timeIntervalSince1970: date))
    }

    private func live(axID: String? = "document-one", fullscreen: Bool? = true,
                      frame: Frame? = nil) -> WindowRebindCandidate {
        WindowRebindCandidate(window: WindowIdentity(sessionID: UUID(), bundleID: "example.app",
                                                     accessibilityID: axID),
                              axFullScreen: fullscreen, normalizedFrame: frame ?? unit)
    }

    @Test func distinctOverlappingWindowsSurviveLoadDedupRebindAndPersistence() throws {
        let original = [saved(axID: "one"), saved(axID: "two")]
        let deduped = WindowMatcher.deduplicatePlacements(original)
        #expect(deduped == original)
        let candidate = live(axID: nil)
        let result = WindowMatcher.rebindPlacements(deduped, to: [candidate], aliveSessionIDs: [])
        #expect(result.placements == original)
        #expect(result.reboundSessionIDs.isEmpty)
        // Neither saved row can ever become this candidate: it is new, not unresolved.
        #expect(result.unresolvedCandidateIDs.isEmpty)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let area = Frame(x: 0, y: 0, width: 1440, height: 900)
        let env = Environment(displays: [Display(id: "A", name: "Synthetic", frame: area, visibleFrame: area)])
        var db = ProfileDatabase()
        db.profiles[env.key] = Profile(environment: env, placements: result.placements)
        try store.save(db)
        #expect(try store.load().profiles[env.key]?.placements == original)
    }

    @Test func onlyRepeatedSameRegistryIdentityIsDeduplicated() {
        let first = saved()
        var repeated = first
        repeated.displayID = "B"
        repeated.updatedAt = Date(timeIntervalSince1970: 200)
        let other = saved(axID: first.window.accessibilityID)
        #expect(WindowMatcher.deduplicatePlacements([first, other, repeated]) == [repeated, other])
    }

    @Test func identicalWindowsAreNotPrunedAsShadowDuplicatesOfALiveWindow() {
        let first = saved()
        let second = saved()
        let candidate = WindowRebindCandidate(window: first.window, axFullScreen: true, normalizedFrame: unit)
        let result = WindowMatcher.rebindPlacements([first, second], to: [candidate],
                                                   aliveSessionIDs: [first.window.sessionID])
        #expect(result.placements == [first, second])
        #expect(result.reboundSessionIDs.isEmpty)
    }

    @Test func recencyAndInputOrderDoNotResolveAmbiguousSameAppWindows() {
        let rows = [saved(axID: nil, display: "A", date: 100),
                    saved(axID: nil, display: "B", date: 999)]
        let candidate = live(axID: nil)
        for order in [rows, Array(rows.reversed())] {
            let result = WindowMatcher.rebindPlacements(order, to: [candidate], aliveSessionIDs: [])
            #expect(result.placements == order)
            #expect(result.reboundSessionIDs.isEmpty)
            #expect(result.unresolvedCandidateIDs.isEmpty)
        }
    }

    @Test func uniqueIdentifierDoesNotOverrideFullscreenMode() {
        let row = saved()
        for fullscreen: Bool? in [false, nil] {
            let candidate = live(fullscreen: fullscreen)
            let result = WindowMatcher.rebindPlacements([row], to: [candidate], aliveSessionIDs: [])
            #expect(result.placements == [row])
            #expect(result.reboundSessionIDs.isEmpty)
        }
        let rowWindowed = saved(mode: .floating)
        #expect(WindowMatcher.rebindPlacements([rowWindowed], to: [live()], aliveSessionIDs: [])
            .reboundSessionIDs.isEmpty)
    }

    @Test func genericEmptyAndUnknownIdentifiersDoNotRebindEvenWithPerfectGeometry() {
        for identifier: String? in [nil, "", "  ", "NSWindow", "main-window", "finderwindow"] {
            let row = saved(axID: identifier)
            let result = WindowMatcher.rebindPlacements([row], to: [live(axID: identifier)], aliveSessionIDs: [])
            #expect(result.reboundSessionIDs.isEmpty)
            #expect(result.placements == [row])
        }
        #expect(WindowMatcher.rebindPlacements([saved(mode: .unknown)], to: [live()], aliveSessionIDs: [])
            .reboundSessionIDs.isEmpty)
    }

    @Test func identifierRequiresGeometryCorroboration() {
        let row = saved()
        let wrongFrame = Frame(x: 0.2, y: 0.1, width: 0.5, height: 0.6)
        let missingFrame = WindowRebindCandidate(window: live().window, axFullScreen: true)
        for candidate in [live(frame: wrongFrame), missingFrame] {
            #expect(WindowMatcher.rebindPlacements([row], to: [candidate], aliveSessionIDs: [])
                .reboundSessionIDs.isEmpty)
        }
        let confirmed = live()
        let result = WindowMatcher.rebindPlacements([row], to: [confirmed], aliveSessionIDs: [])
        #expect(result.reboundSessionIDs == [row.window.sessionID: confirmed.window.sessionID])
        #expect(result.unresolvedCandidateIDs.isEmpty)
    }

    @Test func duplicateIdentifiersIncludingClaimedWindowsAreAmbiguous() {
        let first = saved()
        let second = saved(display: "B")
        let fresh = live()
        #expect(WindowMatcher.rebindPlacements([first, second], to: [fresh], aliveSessionIDs: [])
            .reboundSessionIDs.isEmpty)
        let claimed = WindowRebindCandidate(window: first.window, axFullScreen: true, normalizedFrame: unit)
        #expect(WindowMatcher.rebindPlacements([first, second], to: [claimed, fresh],
                                              aliveSessionIDs: [first.window.sessionID]).reboundSessionIDs.isEmpty)
        #expect(WindowMatcher.rebindPlacements([first], to: [fresh, live()], aliveSessionIDs: [])
            .reboundSessionIDs.isEmpty)
    }

    /// A candidate whose frame could not be read: the identifier path may still bind it.
    private func unread(fullscreen: Bool? = true) -> WindowRebindCandidate {
        WindowRebindCandidate(window: WindowIdentity(sessionID: UUID(), bundleID: "example.app",
                                                     accessibilityID: "document-one"),
                              axFullScreen: fullscreen, normalizedFrame: nil)
    }

    @Test func automaticLearningDoesNotAddUnresolvedReplacementWindows() {
        // The saved row may still be this window: same unique identifier, frame not read yet.
        let row = saved()
        let candidate = unread()
        let result = WindowMatcher.rebindPlacements([row], to: [candidate], aliveSessionIDs: [])
        #expect(result.reboundSessionIDs.isEmpty)
        #expect(result.unresolvedCandidateIDs == [candidate.window.sessionID])
        let area = Frame(x: 0, y: 0, width: 1440, height: 900)
        let reading = PlacementReading(window: candidate.window, axFullScreen: true,
                                       displayID: "B", frame: area, visibleFrame: area)
        let updates = PlacementLearning.updates(from: [reading], saved: result.placements,
                                               pendingSessionIDs: result.unresolvedCandidateIDs)
        #expect(updates.isEmpty)
        #expect(result.placements == [row])
    }

    @Test func aWindowTheIdentifierPathCannotBindIsLearnedInsteadOfHeld() {
        // Seen on 12 December 2026: WhatsApp's window carried the identifier of an old saved row
        // but stood elsewhere, so it was held for days: never learned, never restored.
        let row = saved(mode: .floating)
        let moved = live(fullscreen: false, frame: Frame(x: 0.2, y: 0.1, width: 0.5, height: 0.6))
        let result = WindowMatcher.rebindPlacements([row], to: [moved], aliveSessionIDs: [])
        #expect(result.reboundSessionIDs.isEmpty)
        #expect(result.unresolvedCandidateIDs.isEmpty)
        let area = Frame(x: 0, y: 0, width: 1000, height: 800)
        let reading = PlacementReading(window: moved.window, axFullScreen: false, displayID: "B",
                                       frame: Frame(x: 200, y: 80, width: 500, height: 480), visibleFrame: area)
        let updates = PlacementLearning.updates(from: [reading], saved: result.placements,
                                               pendingSessionIDs: result.unresolvedCandidateIDs)
        #expect(updates.map(\.window.sessionID) == [moved.window.sessionID])

        // Another mode cannot be bound either; an unread mode or frame may still agree.
        let otherMode = live(fullscreen: true)
        #expect(WindowMatcher.rebindPlacements([row], to: [otherMode], aliveSessionIDs: [])
            .unresolvedCandidateIDs.isEmpty)
        for waiting in [unread(fullscreen: false), unread(fullscreen: nil)] {
            #expect(WindowMatcher.rebindPlacements([row], to: [waiting], aliveSessionIDs: [])
                .unresolvedCandidateIDs == [waiting.window.sessionID])
        }
        // A frame within the tolerance binds, as before.
        let close = live(fullscreen: false, frame: Frame(x: 0.01, y: 0, width: 0.99, height: 1))
        #expect(WindowMatcher.rebindPlacements([row], to: [close], aliveSessionIDs: []).reboundSessionIDs
            == [row.window.sessionID: close.window.sessionID])
    }

    @Test func aRowKeptOnlyForItsIdentifierGoesOnceALiveRowCarriesIt() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        var old = saved(axID: "main-chat"); old.updatedAt = now
        var current = saved(axID: "main-chat", display: "B"); current.updatedAt = now
        var otherIdentifier = saved(axID: "settings"); otherIdentifier.updatedAt = now
        var otherApp = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "other.app", accessibilityID: "main-chat"),
                                 displayID: "A", normalizedFrame: unit, mode: .floating)
        otherApp.updatedAt = now
        let rows = [old, current, otherIdentifier, otherApp]
        let result = WindowMatcher.pruneUnrecoverablePlacements(
            rows, aliveSessionIDs: [current.window.sessionID], runningLaunches: [], now: now)
        #expect(result.placements == [current, otherIdentifier, otherApp])
        #expect(result.removedSessionIDs == [old.window.sessionID])
        // Two rows of closed windows stay: no live row carries the identifier.
        #expect(WindowMatcher.pruneUnrecoverablePlacements(
            [old, current], aliveSessionIDs: [], runningLaunches: [], now: now).placements == [old, current])
    }

    @Test func newWindowWithoutUnresolvedSavedBundleRemainsLearnable() {
        let candidate = live(axID: nil)
        let result = WindowMatcher.rebindPlacements([], to: [candidate], aliveSessionIDs: [])
        #expect(result.unresolvedCandidateIDs.isEmpty)
        let other = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "other.app"),
                              displayID: "A", normalizedFrame: unit, mode: .nativeFullScreen)
        #expect(WindowMatcher.rebindPlacements([other], to: [candidate], aliveSessionIDs: [])
            .unresolvedCandidateIDs.isEmpty)
    }

    private func reference(_ window: UInt32, pid: Int32 = 123, launch: Double = 100) -> WindowLifetimeReference {
        WindowLifetimeReference(bootSessionID: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!,
                                processID: pid, processLaunchDate: Date(timeIntervalSince1970: launch),
                                windowID: window)
    }

    private func referenced(_ reference: WindowLifetimeReference?, axID: String? = nil) -> Placement {
        var row = saved(axID: axID)
        row.window.lifetime = reference
        return row
    }

    private func candidate(_ reference: WindowLifetimeReference?, axID: String? = nil,
                           launch: ProcessLaunch? = nil) -> WindowRebindCandidate {
        var result = live(axID: axID)
        result.window.lifetime = reference
        result.processLaunch = launch
        return result
    }

    @Test func rowThatCanNeverBecomeTheCandidateDoesNotWithholdIt() {
        let fresh = candidate(reference(20))
        // Legacy row; closed window of the same launch; earlier launch; earlier boot.
        var earlierBoot = reference(20); earlierBoot.bootSessionID = UUID()
        for row in [referenced(nil), referenced(reference(10)), referenced(reference(10, launch: 50)),
                    referenced(earlierBoot)] {
            let result = WindowMatcher.rebindPlacements([row], to: [fresh], aliveSessionIDs: [])
            #expect(result.reboundSessionIDs.isEmpty)
            #expect(result.placements == [row])
            #expect(result.unresolvedCandidateIDs.isEmpty)
        }
        // Different meaningful identifiers are different windows for the identifier path too.
        #expect(WindowMatcher.rebindPlacements([saved(axID: "one")], to: [live(axID: "two")], aliveSessionIDs: [])
            .unresolvedCandidateIDs.isEmpty)
    }

    @Test func candidateWithoutReferenceIsWithheldOnlyWhileTheSavedWindowMayBeItself() {
        let row = referenced(reference(10))
        let sameLaunch = ProcessLaunch(processID: 123, launchDate: Date(timeIntervalSince1970: 100))
        func withheld(_ live: WindowRebindCandidate, system: Set<UInt32>?) -> Bool {
            !WindowMatcher.rebindPlacements([row], to: [live], aliveSessionIDs: [], systemWindowIDs: system)
                .unresolvedCandidateIDs.isEmpty
        }
        // Unknown process or unknown system listing: stay conservative.
        #expect(withheld(candidate(nil), system: nil))
        #expect(withheld(candidate(nil, launch: sameLaunch), system: nil))
        // The saved window still exists somewhere in the system: it may be this element.
        #expect(withheld(candidate(nil, launch: sameLaunch), system: [10, 11]))
        // The saved window is gone from the listing, or the candidate belongs to another launch.
        #expect(!withheld(candidate(nil, launch: sameLaunch), system: [11]))
        #expect(!withheld(candidate(nil, launch: ProcessLaunch(processID: 123,
                          launchDate: Date(timeIntervalSince1970: 500))), system: [10]))
        #expect(!withheld(candidate(nil, launch: ProcessLaunch(processID: 124,
                          launchDate: sameLaunch.launchDate)), system: [10]))
    }

    @Test func equalAmbiguousReferencesAndUniqueIdentifiersRemainWithheld() {
        let shared = reference(10)
        let duplicateRows = [referenced(shared), referenced(shared)]
        let live = candidate(shared)
        let ambiguous = WindowMatcher.rebindPlacements(duplicateRows, to: [live], aliveSessionIDs: [])
        #expect(ambiguous.reboundSessionIDs.isEmpty)
        #expect(ambiguous.unresolvedCandidateIDs == [live.window.sessionID])

        // An identifier shared by several saved rows can never be bound by the identifier path.
        let waiting = unread()
        #expect(WindowMatcher.rebindPlacements([saved()], to: [waiting], aliveSessionIDs: [])
            .unresolvedCandidateIDs == [waiting.window.sessionID])
        #expect(WindowMatcher.rebindPlacements([saved(), saved(display: "B")], to: [waiting], aliveSessionIDs: [])
            .unresolvedCandidateIDs.isEmpty)
    }

    @Test func pruningKeepsEverythingThatCanStillBeRecognised() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let running = [ProcessLaunch(processID: 123, launchDate: Date(timeIntervalSince1970: 100.4))]
        let alive = referenced(nil)
        let unseenOfRunningLaunch = referenced(reference(10))
        var recentIdentifier = saved(axID: "document-one")
        recentIdentifier.updatedAt = now.addingTimeInterval(-WindowMatcher.identifierRetention)
        let rows = [alive, unseenOfRunningLaunch, recentIdentifier]
        let result = WindowMatcher.pruneUnrecoverablePlacements(
            rows, aliveSessionIDs: [alive.window.sessionID], runningLaunches: running, now: now)
        #expect(result.placements == rows)
        #expect(result.removedSessionIDs.isEmpty)
    }

    @Test func pruningRemovesOnlyRowsNothingCanBindAgain() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let running = [ProcessLaunch(processID: 123, launchDate: Date(timeIntervalSince1970: 100))]
        let kept = referenced(reference(10))
        let legacy = referenced(nil)
        let endedLaunch = referenced(reference(11, launch: 50))
        let otherProcess = referenced(reference(12, pid: 124))
        var invalid = reference(13); invalid.windowID = 0
        var expiredIdentifier = saved(axID: "document-one")
        expiredIdentifier.updatedAt = now.addingTimeInterval(-WindowMatcher.identifierRetention - 1)
        var genericIdentifier = saved(axID: "NSWindow")
        genericIdentifier.updatedAt = now
        let removable = [legacy, endedLaunch, otherProcess, referenced(invalid), expiredIdentifier, genericIdentifier]
        let result = WindowMatcher.pruneUnrecoverablePlacements(
            [kept] + removable, aliveSessionIDs: [], runningLaunches: running, now: now)
        #expect(result.placements == [kept])
        #expect(result.removedSessionIDs == Set(removable.map(\.window.sessionID)))
        // The pure rule trusts the list it is given; Engine never calls it with an empty one.
        #expect(WindowMatcher.pruneUnrecoverablePlacements([kept], aliveSessionIDs: [], runningLaunches: [],
                                                         now: now).placements.isEmpty)
    }

    @Test func manualSaveDuringTransitionAndCooldownCannotAdmitProfileWrites() {
        var gate = LearningGate()
        let start = Date(timeIntervalSince1970: 100)
        let generation = gate.begin()
        #expect(gate.capturePermission(at: start, manual: true, hasPendingRestore: true,
                                      isRelocating: false) == .blocked)
        gate.finish(generation: generation, now: start)
        #expect(gate.capturePermission(at: start.addingTimeInterval(4.9), manual: true,
                                      hasPendingRestore: true, isRelocating: false) == .blocked)
        #expect(gate.capturePermission(at: start.addingTimeInterval(5), manual: true,
                                      hasPendingRestore: true, isRelocating: false) == .learn)
    }

    @Test func pendingAutomaticRestoreCanObserveCooldownWithoutLearning() {
        var gate = LearningGate()
        let now = Date(timeIntervalSince1970: 100)
        let generation = gate.begin()
        gate.finish(generation: generation, now: now)
        #expect(gate.capturePermission(at: now, manual: false, hasPendingRestore: true,
                                      isRelocating: false) == .restorePending)
        #expect(gate.capturePermission(at: now, manual: false, hasPendingRestore: false,
                                      isRelocating: false) == .blocked)
    }

    @Test func selfGeneratedRelocationBlocksManualAndAutomaticCaptureEvenWithOpenGate() {
        let gate = LearningGate()
        for manual in [false, true] {
            #expect(gate.capturePermission(at: Date(), manual: manual, hasPendingRestore: true,
                                          isRelocating: true) == .blocked)
        }
    }

    @Test func oldTransitionCompletionCannotAdmitManualSaveInNewGeneration() {
        var gate = LearningGate()
        let old = gate.begin()
        gate.begin()
        let finished = gate.finish(generation: old, now: Date(timeIntervalSince1970: 100))
        #expect(!finished)
        #expect(gate.capturePermission(at: Date(timeIntervalSince1970: 1000), manual: true,
                                      hasPendingRestore: true, isRelocating: false) == .blocked)
    }
}

/// A number no `Int` can hold must read as a damaged file, not end the app while loading.
struct DamagedDisplayGeometryTests {
    @Test func anImpossibleDisplaySizeIsAReadErrorAndTheBackupStillRecovers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("profiles.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        func database(width: Double) -> ProfileDatabase {
            let frame = Frame(x: 0, y: 0, width: width, height: 800)
            let environment = Environment(displays: [Display(id: "a", name: "A", frame: frame, visibleFrame: frame)])
            var result = ProfileDatabase()
            result.profiles[environment.key] = Profile(environment: environment)
            return result
        }
        let store = ProfileStore(url: url)
        try store.save(database(width: 1000))
        try store.save(database(width: 1e30))
        #expect(throws: CocoaError.self) { try store.load() }
        #expect(try store.restoreFromBackup().profiles.count == 1)
        #expect(try store.load().profiles.count == 1)
    }

    @Test func ordinaryGeometryKeepsItsStoredKey() {
        let frame = Frame(x: -566.4, y: -1440, width: 2560.5, height: 1440)
        let environment = Environment(displays: [Display(id: "a", name: "A", frame: frame, visibleFrame: frame)])
        #expect(environment.key == "a:-566,-1440,2561,1440")
        #expect(environment.isUsable)
    }
}
