import Testing
import Foundation
@testable import HarborCore

struct LayoutTests {
    private func display(_ id: String, x: Double = 0, y: Double = 0, width: Double = 1440) -> Display {
        let frame = Frame(x: x, y: y, width: width, height: 900)
        return Display(id: id, name: id, frame: frame,
                       visibleFrame: Frame(x: x, y: y + 25, width: width, height: 850))
    }

    @Test func testNegativeCoordinatesRoundTrip() {
        let area = Frame(x: -1920, y: -1080, width: 1920, height: 1050)
        let original = Frame(x: -1810, y: -1000, width: 1000, height: 800)
        #expect(original.normalized(in: area).restored(in: area).approximatelyEquals(original, tolerance: 0.0001))
    }

    @Test func testOutOfBoundsFrameIsClampedToVisibleDesktop() {
        let area = Frame(x: 100, y: 25, width: 800, height: 600)
        let result = Frame(x: -2, y: 3, width: 2, height: 0.5).restored(in: area)
        #expect(result == Frame(x: 100, y: 325, width: 800, height: 300))
    }

    @Test func testMonitorWithLargestIntersectionOwnsWindow() {
        let environment = Environment(displays: [display("left", x: -1440), display("right")])
        #expect(environment.display(for: Frame(x: -300, y: 100, width: 1000, height: 500))?.id == "right")
        #expect(environment.display(for: Frame(x: 4000, y: 0, width: 100, height: 100)) == nil)
    }

    @Test func testEnvironmentIgnoresEnumerationOrderButSeparatesArrangements() {
        let left = display("A", x: -1440)
        let right = display("B")
        #expect(Environment(displays: [left, right]).key == Environment(displays: [right, left]).key)
        #expect(Environment(displays: [left, right]).key != Environment(displays: [display("A", x: 1440), right]).key)
        #expect(Environment(displays: [right]).key != Environment(displays: [display("B", width: 1920)]).key)
    }

    @Test func testInvalidOrDuplicateMonitorsSuspendEnvironment() {
        #expect(!(Environment(displays: []).isUsable))
        #expect(!(Environment(displays: [display("A"), display("A", x: -1440)]).isUsable))
        #expect(!(Frame(x: .nan, y: 0, width: 100, height: 100).isValid))
    }

    @Test func testMaximizedRestoresToCurrentUsableArea() {
        let placement = Placement(window: WindowIdentity(sessionID: UUID(), bundleID: "test"),
            displayID: "A", normalizedFrame: Frame(x: 0.1, y: 0.2, width: 0.5, height: 0.5), mode: .maximized)
        let target = display("A", x: -1440)
        #expect(placement.targetFrame(on: target) == target.visibleFrame)
    }

    @Test func testGenericAccessibilityIdentifierNeverMatchesDifferentWindow() {
        let saved = WindowIdentity(sessionID: UUID(), bundleID: "browser", accessibilityID: "main-window")
        let other = WindowIdentity(sessionID: UUID(), bundleID: "browser", accessibilityID: "main-window")
        #expect(WindowMatcher.match(saved, among: [other]) == nil)
        #expect(WindowMatcher.match(saved, among: [saved, other]) == saved)
        #expect(WindowMatcher.match(saved, among: [saved, saved]) == nil)
    }

    @Test func testMergeDoesNotEraseInvisibleWindows() {
        let identity = WindowIdentity(sessionID: UUID(), bundleID: "test")
        let first = Placement(window: identity, displayID: "A",
                              normalizedFrame: Frame(x: 0, y: 0, width: 0.5, height: 0.5), mode: .floating)
        var profile = Profile(environment: Environment(displays: [display("A")]), placements: [first])
        profile.merge([])
        #expect(profile.placements == [first])
        var updated = first; updated.mode = .maximized
        profile.merge([updated])
        #expect(profile.placements == [updated])
    }

    @Test func testStaleRestoreCannotReenableLearningAfterAnotherHotplug() {
        let now = Date(timeIntervalSince1970: 1000)
        var gate = LearningGate()
        let first = gate.begin()
        #expect(!(gate.canLearn(at: now)))
        let second = gate.begin()
        let staleFinished = gate.finish(generation: first, now: now)
        #expect(!staleFinished)
        #expect(gate.isTransitioning)
        let currentFinished = gate.finish(generation: second, now: now)
        #expect(currentFinished)
        #expect(!(gate.canLearn(at: now.addingTimeInterval(4.9))))
        #expect(gate.canLearn(at: now.addingTimeInterval(5)))
    }

    @Test func testPersistenceRoundTripAndBackup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let environment = Environment(displays: [display("A")])
        var database = ProfileDatabase()
        database.profiles[environment.key] = Profile(environment: environment)
        try store.save(database)
        #expect(try store.load().profiles[environment.key]?.environment == environment)
        try store.save(database)
        #expect(FileManager.default.fileExists(atPath: store.url.appendingPathExtension("backup").path))
    }

    @Test func testCorruptDatabaseIsRejectedWithoutChangingFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("profiles.json")
        let contents = Data("{\"schemaVersion\":99,\"profiles\":{}}".utf8)
        try contents.write(to: url)
        #expect(throws: CocoaError.self) { try ProfileStore(url: url).load() }
        #expect(try Data(contentsOf: url) == contents)
    }

    @Test func testUnchangedGeometryDoesNotCreateRepeatedWrites() {
        let identity = WindowIdentity(sessionID: UUID(), bundleID: "test")
        let original = Placement(window: identity, displayID: "A",
                                 normalizedFrame: Frame(x: 0, y: 0, width: 0.5, height: 0.5),
                                 mode: .floating, updatedAt: Date(timeIntervalSince1970: 100))
        var profile = Profile(environment: Environment(displays: [display("A")]), placements: [original])
        var later = original
        later.updatedAt = Date(timeIntervalSince1970: 200)
        profile.merge([later])
        #expect(profile.placements == [original])
    }

    @Test func testFullscreenReadingDoesNotReplaceSavedPlacement() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let saved = Placement(window: window, displayID: "A",
                              normalizedFrame: Frame(x: 0.2, y: 0.2, width: 0.4, height: 0.4),
                              mode: .floating, updatedAt: Date(timeIntervalSince1970: 10))
        let visibleA = Frame(x: 0, y: 25, width: 1440, height: 850)
        let visibleB = Frame(x: 1440, y: 25, width: 1440, height: 850)
        var profile = Profile(environment: Environment(displays: [display("A"), display("B", x: 1440)]),
                              placements: [saved])
        // Automatic capture on a different display ("B") does not overwrite saved display "A".
        let crossDisplayUpdates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: true, displayID: "B",
                             frame: Frame(x: 1440, y: 0, width: 1440, height: 900), visibleFrame: visibleB)
        ], saved: profile.placements)
        profile.merge(crossDisplayUpdates)
        #expect(crossDisplayUpdates.isEmpty)
        #expect(profile.placements == [saved])

        // Entering fullscreen on the same display ("A") records .nativeFullScreen while preserving normalizedFrame.
        let sameDisplayUpdates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: true, displayID: "A",
                             frame: Frame(x: 0, y: 0, width: 1440, height: 900), visibleFrame: visibleA)
        ], saved: profile.placements)
        profile.merge(sameDisplayUpdates)
        #expect(sameDisplayUpdates.count == 1)
        #expect(profile.placements.first?.displayID == "A")
        #expect(profile.placements.first?.mode == .nativeFullScreen)
        #expect(profile.placements.first?.normalizedFrame == saved.normalizedFrame)
    }

    @Test func testFullscreenWindowLearnedOnExternalDisplayIsProtectedFromLaptopCollapse() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "com.jetbrains.intellij")
        let visibleLaptopA = Frame(x: 0, y: 25, width: 1440, height: 850)
        let visibleExternalB = Frame(x: 1440, y: 25, width: 2560, height: 1415)
        var profile = Profile(
            environment: Environment(displays: [display("A"), display("B", x: 1440, width: 2560)]),
            placements: []
        )

        // 1. Newly seen fullscreen window on external display B is learned as .nativeFullScreen on B.
        let initialUpdates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: true, displayID: "B",
                             frame: Frame(x: 1440, y: 0, width: 2560, height: 1440), visibleFrame: visibleExternalB)
        ], saved: profile.placements)
        profile.merge(initialUpdates)
        #expect(initialUpdates.count == 1)
        #expect(profile.placements.first?.displayID == "B")
        #expect(profile.placements.first?.mode == .nativeFullScreen)
        #expect(profile.placements.first?.normalizedFrame == Frame(x: 0, y: 0, width: 1, height: 1))

        // 2. After cable replug, macOS collapses the fullscreen Space onto laptop display A.
        // Automatic capture (!manual) refuses to overwrite displayID "B" with "A".
        let collapsedUpdates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: true, displayID: "A",
                             frame: Frame(x: 0, y: 0, width: 1440, height: 900), visibleFrame: visibleLaptopA)
        ], saved: profile.placements, manual: false)
        profile.merge(collapsedUpdates)
        #expect(collapsedUpdates.isEmpty)
        #expect(profile.placements.first?.displayID == "B")
        #expect(profile.placements.first?.mode == .nativeFullScreen)

        // 3. Explicit manual save (manual: true) updates the fullscreen display if the user intentionally moved it.
        let manualUpdates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: true, displayID: "A",
                             frame: Frame(x: 0, y: 0, width: 1440, height: 900), visibleFrame: visibleLaptopA)
        ], saved: profile.placements, manual: true)
        profile.merge(manualUpdates)
        #expect(manualUpdates.count == 1)
        #expect(profile.placements.first?.displayID == "A")
        #expect(profile.placements.first?.mode == .nativeFullScreen)
    }

    @Test func testMissingFullscreenReadingDoesNotDowngradeOrMeanFalse() {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let saved = Placement(window: window, displayID: "A",
                              normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                              mode: .maximized, updatedAt: Date(timeIntervalSince1970: 50))
        let visible = Frame(x: 1440, y: 25, width: 1440, height: 850)
        var profile = Profile(environment: Environment(displays: [display("A"), display("B", x: 1440)]),
                              placements: [saved])
        profile.merge(PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: nil, displayID: "B", frame: visible, visibleFrame: visible)
        ], saved: profile.placements))
        #expect(profile.placements == [saved])

        let fresh = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let inserted = PlacementLearning.updates(from: [
            PlacementReading(window: fresh, axFullScreen: nil, displayID: "A", frame: visible, visibleFrame: visible)
        ], saved: [])
        #expect(inserted.count == 1)
        #expect(inserted[0].mode == .unknown)
        #expect(inserted[0].displayID == "A")
        #expect(inserted[0].normalizedFrame == Frame(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func testMissingDisplayReadingKeepsStoredDisplayID() throws {
        let window = WindowIdentity(sessionID: UUID(), bundleID: "notes")
        let saved = Placement(window: window, displayID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
                              normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.4, height: 0.4),
                              mode: .floating, updatedAt: Date(timeIntervalSince1970: 10))
        let visible = Frame(x: 0, y: 25, width: 1440, height: 850)
        var profile = Profile(environment: Environment(displays: [display("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")]),
                              placements: [saved])
        let updates = PlacementLearning.updates(from: [
            PlacementReading(window: window, axFullScreen: false, displayID: "",
                             frame: Frame(x: 40, y: 80, width: 200, height: 200), visibleFrame: visible)
        ], saved: profile.placements)
        profile.merge(updates)
        #expect(updates.isEmpty)
        #expect(profile.placements == [saved])
        let encoded = try #require(String(data: JSONEncoder().encode(saved), encoding: .utf8))
        #expect(!encoded.contains("spaceId"))
        #expect(!encoded.contains("spaceEpoch"))
        let fresh = WindowIdentity(sessionID: UUID(), bundleID: "notes")
        let inserted = PlacementLearning.updates(from: [
            PlacementReading(window: fresh, axFullScreen: false, displayID: "",
                             frame: Frame(x: 40, y: 80, width: 200, height: 200), visibleFrame: visible)
        ], saved: [])
        #expect(inserted.isEmpty)
    }

    @Test func testWindowedReadingLearnsFloatingOrMaximized() {
        let visible = Frame(x: 0, y: 25, width: 800, height: 600)
        let floating = WindowIdentity(sessionID: UUID(), bundleID: "notes")
        let maximized = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        let previouslyFullscreen = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let savedFullscreen = Placement(window: previouslyFullscreen, displayID: "B",
                                        normalizedFrame: Frame(x: 0, y: 0, width: 1, height: 1),
                                        mode: .nativeFullScreen)
        let updates = PlacementLearning.updates(from: [
            PlacementReading(window: floating, axFullScreen: false, displayID: "A",
                             frame: Frame(x: 40, y: 80, width: 200, height: 200), visibleFrame: visible),
            PlacementReading(window: maximized, axFullScreen: false, displayID: "A",
                             frame: visible, visibleFrame: visible),
            PlacementReading(window: previouslyFullscreen, axFullScreen: false, displayID: "A",
                             frame: Frame(x: 80, y: 100, width: 300, height: 240), visibleFrame: visible)
        ], saved: [savedFullscreen])
        #expect(updates.map(\.mode) == [.floating, .maximized, .floating])
        #expect(updates.map(\.displayID) == ["A", "A", "A"])
    }

    @Test func testOmittingFullscreenWindowDoesNotDeleteItFromTheProfile() {
        let fullscreenWindow = WindowIdentity(sessionID: UUID(), bundleID: "editor")
        let other = WindowIdentity(sessionID: UUID(), bundleID: "browser")
        let savedFullscreen = Placement(window: fullscreenWindow, displayID: "A",
                                        normalizedFrame: Frame(x: 0.2, y: 0.2, width: 0.4, height: 0.4),
                                        mode: .floating, updatedAt: Date(timeIntervalSince1970: 10))
        let savedOther = Placement(window: other, displayID: "A",
                                   normalizedFrame: Frame(x: 0, y: 0, width: 0.5, height: 0.5),
                                   mode: .floating, updatedAt: Date(timeIntervalSince1970: 10))
        let visible = Frame(x: 1440, y: 25, width: 1440, height: 850)
        var profile = Profile(environment: Environment(displays: [display("A"), display("B", x: 1440)]),
                              placements: [savedFullscreen, savedOther])
        let updates = PlacementLearning.updates(from: [
            PlacementReading(window: fullscreenWindow, axFullScreen: true, displayID: "B",
                             frame: Frame(x: 1440, y: 0, width: 1440, height: 900), visibleFrame: visible),
            PlacementReading(window: other, axFullScreen: false, displayID: "B",
                             frame: Frame(x: 1500, y: 80, width: 400, height: 300), visibleFrame: visible)
        ], saved: profile.placements)
        profile.merge(updates)
        #expect(profile.placements.first { $0.window.sessionID == fullscreenWindow.sessionID } == savedFullscreen)
        #expect(profile.placements.first { $0.window.sessionID == other.sessionID }?.displayID == "B")
        #expect(profile.placements.first { $0.window.sessionID == other.sessionID }?.mode == .floating)
        #expect(updates.allSatisfy { $0.mode != .nativeFullScreen })
    }

    @Test func testOncePerKeyRestoreSkipsRepeatSettleUntilEnvironmentKeyChanges() {
        let threeDisplays = Environment(displays: [
            display("A", x: -1440), display("B", x: 0), display("C", x: 1440)
        ]).key
        let twoDisplays = Environment(displays: [
            display("A", x: -1440), display("B", x: 0)
        ]).key

        var restoreGate = OncePerKeyRestore()
        #expect(restoreGate.key == nil)

        // First settle on 3-display key restores.
        let firstThree = restoreGate.shouldRestore(threeDisplays)
        #expect(firstThree)
        #expect(restoreGate.key == threeDisplays)

        // Space switch, wake, or transient flap settling back on the same 3-display key must skip restore.
        let repeatThreeA = restoreGate.shouldRestore(threeDisplays)
        let repeatThreeB = restoreGate.shouldRestore(threeDisplays)
        #expect(!repeatThreeA)
        #expect(!repeatThreeB)
        #expect(restoreGate.key == threeDisplays)

        // Switching to a different stable environment key restores once, then skips repeats.
        let firstTwo = restoreGate.shouldRestore(twoDisplays)
        let repeatTwo = restoreGate.shouldRestore(twoDisplays)
        #expect(firstTwo)
        #expect(restoreGate.key == twoDisplays)
        #expect(!repeatTwo)

        // Returning to the 3-display key after a different stable key restores again.
        let returnedThree = restoreGate.shouldRestore(threeDisplays)
        let repeatReturnedThree = restoreGate.shouldRestore(threeDisplays)
        #expect(returnedThree)
        #expect(!repeatReturnedThree)
    }

    @Test func testManualMarkRestoredAndLearningAfterSkippedRepeatRestore() {
        let now = Date(timeIntervalSince1970: 2000)
        var restoreGate = OncePerKeyRestore()
        var learningGate = LearningGate()

        // Explicit/manual restore records the key so a subsequent automatic settle on the same key is skipped.
        restoreGate.markRestored("setup-A")
        #expect(restoreGate.key == "setup-A")
        let afterManual = restoreGate.shouldRestore("setup-A")
        #expect(!afterManual)

        // Even when repeat automatic restore is skipped, the learning gate still finishes and allows capture.
        let generation = learningGate.begin()
        let repeatSettle = restoreGate.shouldRestore("setup-A")
        let finished = learningGate.finish(generation: generation, now: now)
        #expect(!repeatSettle)
        #expect(finished)
        #expect(learningGate.canLearn(at: now.addingTimeInterval(5)))
    }

    @Test func testPerWindowRestoreAcrossSpacesAndTopologyBreak() {
        let threeDisplays = Environment(displays: [
            display("A", x: -1440), display("B", x: 0), display("C", x: 1440)
        ]).key
        let oneDisplay = Environment(displays: [display("B", x: 0)]).key

        let allWindows = (0..<19).map { _ in UUID() }
        let savedSet = Set(allWindows)
        let firstBatch = Set(allWindows.prefix(4))
        let secondBatch = Set(allWindows.dropFirst(4))

        var restoreGate = OncePerKeyRestore()

        // 1. First settle on 3-display key: all 19 saved windows are pending.
        let initialPending = restoreGate.beginSettle(for: threeDisplays, savedSessionIDs: savedSet)
        #expect(restoreGate.activeKey == threeDisplays)
        #expect(initialPending == savedSet)
        #expect(initialPending.count == 19)

        // Only 4 windows are visible in the live AX scan on the first settle; 15 are on other Spaces.
        for id in firstBatch {
            restoreGate.markHandled(id, for: threeDisplays)
        }
        #expect(restoreGate.restoredSessionIDs == firstBatch)
        #expect(restoreGate.pendingSessionIDs == secondBatch)
        #expect(restoreGate.pending(for: threeDisplays).count == 15)
        for id in firstBatch {
            #expect(!restoreGate.isPending(id, for: threeDisplays))
        }
        for id in secondBatch {
            #expect(restoreGate.isPending(id, for: threeDisplays))
        }

        // 2. Second settle on the same 3-display key (e.g., Space switch):
        // returns only the 15 still-pending windows and never re-targets the 4 already-restored windows.
        let newlyCreatedWindow = UUID()
        let secondPending = restoreGate.beginSettle(
            for: threeDisplays,
            savedSessionIDs: savedSet.union([newlyCreatedWindow])
        )
        #expect(secondPending == secondBatch)
        #expect(secondPending.isDisjoint(with: firstBatch))
        #expect(!secondPending.contains(newlyCreatedWindow))

        for id in secondBatch {
            restoreGate.markHandled(id, for: threeDisplays)
        }
        #expect(restoreGate.pendingSessionIDs.isEmpty)
        #expect(restoreGate.restoredSessionIDs == savedSet)

        // 3. Third settle on the same 3-display key after all 19 windows are handled:
        // returns an empty pending set so Engine skips the restore scan (.skippedSameKey).
        let thirdPending = restoreGate.beginSettle(for: threeDisplays, savedSessionIDs: savedSet)
        let shouldRestoreThird = restoreGate.shouldRestore(threeDisplays)
        #expect(thirdPending.isEmpty)
        #expect(!shouldRestoreThird)

        // 4. Fast cable unplug/replug triggers noteTopologyBreak(), resetting the active key
        // so all 19 windows become pending again when 3 displays settle.
        restoreGate.noteTopologyBreak()
        #expect(restoreGate.activeKey == nil)
        #expect(restoreGate.restoredSessionIDs.isEmpty)
        #expect(restoreGate.pendingSessionIDs.isEmpty)

        let afterBreakPending = restoreGate.beginSettle(for: threeDisplays, savedSessionIDs: savedSet)
        #expect(afterBreakPending == savedSet)
        #expect(afterBreakPending.count == 19)

        // 5. Passing through a transient 1-display settle (profileHit == false) also resets 3-display state.
        for id in firstBatch {
            restoreGate.markHandled(id, for: threeDisplays)
        }
        restoreGate.markAllRestored(for: oneDisplay)
        #expect(restoreGate.activeKey == oneDisplay)
        #expect(restoreGate.pending(for: threeDisplays).isEmpty)

        let afterOneDisplayPending = restoreGate.beginSettle(for: threeDisplays, savedSessionIDs: savedSet)
        #expect(afterOneDisplayPending == savedSet)
    }

    @Test func testAutomaticCaptureDoesNotOverwritePendingUnrestoredWindows() {
        let env = Environment(displays: [display("A", x: -1440), display("B", x: 0)])
        let restoredWindow = WindowIdentity(sessionID: UUID(), bundleID: "app.restored")
        let pendingWindow = WindowIdentity(sessionID: UUID(), bundleID: "app.pending")

        let savedRestored = Placement(
            window: restoredWindow,
            displayID: "A",
            normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
            mode: .floating,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let savedPending = Placement(
            window: pendingWindow,
            displayID: "A",
            normalizedFrame: Frame(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
            mode: .floating,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        var profile = Profile(environment: env, placements: [savedRestored, savedPending])

        var restoreGate = OncePerKeyRestore()
        _ = restoreGate.beginSettle(
            for: env.key,
            savedSessionIDs: [restoredWindow.sessionID, pendingWindow.sessionID]
        )
        // Only restoredWindow was visible on the initial settle; pendingWindow remained pending.
        restoreGate.markHandled(restoredWindow.sessionID, for: env.key)
        #expect(!restoreGate.isPending(restoredWindow.sessionID, for: env.key))
        #expect(restoreGate.isPending(pendingWindow.sessionID, for: env.key))

        let displayBVisible = display("B", x: 0).visibleFrame
        // User drags restoredWindow to display B, while pendingWindow has a scrambled post-unplug frame on display B.
        let readings = [
            PlacementReading(
                window: restoredWindow,
                axFullScreen: false,
                displayID: "B",
                frame: Frame(x: 100, y: 100, width: 500, height: 400),
                visibleFrame: displayBVisible
            ),
            PlacementReading(
                window: pendingWindow,
                axFullScreen: false,
                displayID: "B",
                frame: Frame(x: 20, y: 40, width: 400, height: 300),
                visibleFrame: displayBVisible
            )
        ]

        // Automatic capture omits pendingWindow so its saved placement on display A is preserved,
        // while learning the user's new position for restoredWindow on display B.
        let autoUpdates = PlacementLearning.updates(
            from: readings,
            saved: profile.placements,
            pendingSessionIDs: restoreGate.pending(for: env.key)
        )
        profile.merge(autoUpdates)

        #expect(autoUpdates.count == 1)
        #expect(autoUpdates.first?.window == restoredWindow)
        #expect(profile.placements.first { $0.window == restoredWindow }?.displayID == "B")
        #expect(profile.placements.first { $0.window == pendingWindow } == savedPending)

        // Manual Save Current Positions marks all windows restored and allows saving current positions.
        restoreGate.markAllRestored(
            for: env.key,
            savedSessionIDs: Set(profile.placements.map(\.window.sessionID))
        )
        #expect(restoreGate.pending(for: env.key).isEmpty)
        let manualUpdates = PlacementLearning.updates(
            from: readings,
            saved: profile.placements,
            pendingSessionIDs: restoreGate.pending(for: env.key)
        )
        profile.merge(manualUpdates)
        #expect(manualUpdates.count == 2)
        #expect(profile.placements.first { $0.window == pendingWindow }?.displayID == "B")
    }

    @Test func testConservativeRebindTransfersPendingOnlyForCorroboratedWindows() {
        let norm = Frame(x: 0, y: 0, width: 1, height: 1)
        let first = WindowIdentity(sessionID: UUID(), bundleID: "test.app", accessibilityID: "document-one")
        let second = WindowIdentity(sessionID: UUID(), bundleID: "test.app", accessibilityID: "document-two")
        let placements = [first, second].map {
            Placement(window: $0, displayID: "B", normalizedFrame: norm, mode: .nativeFullScreen)
        }
        var gate = OncePerKeyRestore()
        gate.beginSettle(for: "setup", savedSessionIDs: Set([first.sessionID, second.sessionID]))
        let liveFirst = WindowIdentity(sessionID: UUID(), bundleID: "test.app", accessibilityID: "document-one")
        let result = WindowMatcher.rebindPlacements(placements, to: [
            WindowRebindCandidate(window: liveFirst, axFullScreen: true, normalizedFrame: norm)
        ], aliveSessionIDs: [liveFirst.sessionID])
        #expect(result.placements.count == 2)
        #expect(result.reboundSessionIDs == [first.sessionID: liveFirst.sessionID])
        #expect(result.placements.contains(placements[1]))
        gate.rebindSessionIDs(result.reboundSessionIDs,
                              validSavedSessionIDs: Set(result.placements.map(\.window.sessionID)), for: "setup")
        gate.markHandled(liveFirst.sessionID, for: "setup")
        #expect(gate.pending(for: "setup") == [second.sessionID])
        let liveSecond = WindowIdentity(sessionID: UUID(), bundleID: "test.app", accessibilityID: "document-two")
        let later = WindowMatcher.rebindPlacements(result.placements, to: [
            WindowRebindCandidate(window: liveFirst, axFullScreen: true, normalizedFrame: norm),
            WindowRebindCandidate(window: liveSecond, axFullScreen: true, normalizedFrame: norm)
        ], aliveSessionIDs: [liveFirst.sessionID, liveSecond.sessionID])
        #expect(later.reboundSessionIDs == [second.sessionID: liveSecond.sessionID])
        #expect(Set(later.placements.map(\.window.sessionID)) == [liveFirst.sessionID, liveSecond.sessionID])
    }
}
