import Foundation
import Testing
@testable import HarborCore

struct WindowSpaceTrackerTests {
    private let laptop = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let external = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    @Test func testFullLifecycleAcrossFullscreenSpacesAndDisplays() {
        var tracker = WindowSpaceTracker()
        let sessionID = UUID(uuidString: "12345678-90AB-CDEF-1234-567890ABCDEF")!
        let window = WindowIdentity(sessionID: sessionID, bundleID: "com.google.Chrome")
        let windowedFrame = Frame(x: 100, y: 120, width: 1200, height: 800)
        let externalFullFrame = Frame(x: 0, y: 0, width: 2560, height: 1440)
        let laptopFullFrame = Frame(x: -1512, y: 0, width: 1512, height: 982)
        let laptopWindowedFrame = Frame(x: -1400, y: 80, width: 1100, height: 700)

        // 1. Appeared on external display (windowed)
        let step1 = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: external,
                    frame: windowedFrame,
                    minimized: false,
                    axFullScreen: false
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 1
        )
        #expect(step1 == [
            .appeared(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                displayID: external,
                isFullscreen: false,
                spaceEpoch: 1
            )
        ])
        let state1 = tracker.state(for: sessionID)
        #expect(state1?.lastDisplayID == external)
        #expect(state1?.lastWindowedDisplayID == external)
        #expect(state1?.lastWindowedFrame == windowedFrame)
        #expect(state1?.lastFullscreenDisplayID == nil)
        #expect(state1?.visibility == .onActiveSpace)
        #expect(state1?.isFullscreen == false)
        #expect(state1?.isMinimized == false)

        // 2. Entered fullscreen on external display
        let step2 = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: external,
                    frame: externalFullFrame,
                    minimized: false,
                    axFullScreen: true
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 2
        )
        #expect(step2 == [
            .enteredFullscreen(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                fromDisplayID: external,
                toDisplayID: external,
                spaceEpoch: 2
            )
        ])
        let state2 = tracker.state(for: sessionID)
        #expect(state2?.lastDisplayID == external)
        #expect(state2?.lastWindowedDisplayID == external)
        #expect(state2?.lastWindowedFrame == windowedFrame)
        #expect(state2?.lastFullscreenDisplayID == external)
        #expect(state2?.visibility == .onActiveSpace)
        #expect(state2?.isFullscreen == true)

        // 3. Left active Space (window still alive in registry, absent from active-Space scan)
        let step3 = tracker.observe(
            scan: [],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 3
        )
        #expect(step3 == [
            .leftActiveSpace(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                lastDisplayID: external,
                wasFullscreen: true,
                spaceEpoch: 3
            )
        ])
        let state3 = tracker.state(for: sessionID)
        #expect(state3?.visibility == .offActiveSpace(sinceSpaceEpoch: 3))
        #expect(state3?.lastDisplayID == external)
        #expect(state3?.lastFullscreenDisplayID == external)
        #expect(state3?.lastWindowedDisplayID == external)

        // Subsequent scan while still off active Space emits nothing
        let step3Repeat = tracker.observe(
            scan: [],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 4
        )
        #expect(step3Repeat.isEmpty)
        #expect(tracker.state(for: sessionID)?.visibility == .offActiveSpace(sinceSpaceEpoch: 3))

        // 4. Returned to active Space on external display (still fullscreen)
        let step4 = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: external,
                    frame: externalFullFrame,
                    minimized: false,
                    axFullScreen: true
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 5
        )
        #expect(step4 == [
            .returnedToActiveSpace(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                displayID: external,
                isFullscreen: true,
                spaceEpoch: 5
            )
        ])
        #expect(tracker.state(for: sessionID)?.visibility == .onActiveSpace)

        // 5. Moved display while fullscreen (e.g. fullscreen Space drifted/collapsed to laptop display)
        let step5 = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: laptop,
                    frame: laptopFullFrame,
                    minimized: false,
                    axFullScreen: true
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 6
        )
        #expect(step5 == [
            .movedDisplay(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                fromDisplayID: external,
                toDisplayID: laptop,
                isFullscreen: true,
                spaceEpoch: 6
            )
        ])
        let state5 = tracker.state(for: sessionID)
        #expect(state5?.lastDisplayID == laptop)
        #expect(state5?.lastFullscreenDisplayID == laptop)
        #expect(state5?.lastWindowedDisplayID == external)
        #expect(state5?.lastWindowedFrame == windowedFrame)
        #expect(state5?.isFullscreen == true)

        // 6. Exited fullscreen on laptop display
        let step6 = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: laptop,
                    frame: laptopWindowedFrame,
                    minimized: false,
                    axFullScreen: false
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 7
        )
        #expect(step6 == [
            .exitedFullscreen(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                fromDisplayID: laptop,
                toDisplayID: laptop,
                spaceEpoch: 7
            )
        ])
        let state6 = tracker.state(for: sessionID)
        #expect(state6?.lastDisplayID == laptop)
        #expect(state6?.lastWindowedDisplayID == laptop)
        #expect(state6?.lastWindowedFrame == laptopWindowedFrame)
        #expect(state6?.lastFullscreenDisplayID == laptop)
        #expect(state6?.isFullscreen == false)

        // 7. Closed (no longer in aliveSessionIDs)
        let step7 = tracker.observe(
            scan: [],
            aliveSessionIDs: [],
            spaceEpoch: 7
        )
        #expect(step7 == [
            .closed(
                bundleID: "com.google.Chrome",
                sessionID: sessionID,
                lastDisplayID: laptop,
                spaceEpoch: 7
            )
        ])
        #expect(tracker.state(for: sessionID) == nil)
        #expect(tracker.windows.isEmpty)
    }

    @Test func testMinimizedWindowDoesNotEmitLeftActiveSpace() {
        var tracker = WindowSpaceTracker()
        let sessionID = UUID(uuidString: "ABCDEF12-3456-7890-ABCD-EF1234567890")!
        let window = WindowIdentity(sessionID: sessionID, bundleID: "com.apple.Safari")
        let frame = Frame(x: 50, y: 60, width: 900, height: 700)

        _ = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: laptop,
                    frame: frame,
                    minimized: false,
                    axFullScreen: false
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 1
        )

        // Minimized in scan
        let minStep = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: nil,
                    frame: nil,
                    minimized: true,
                    axFullScreen: false
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 1
        )
        #expect(minStep.isEmpty)
        #expect(tracker.state(for: sessionID)?.isMinimized == true)

        // Absent from scan while minimized does not emit leftActiveSpace
        let absentStep = tracker.observe(
            scan: [],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 2
        )
        #expect(absentStep.isEmpty)
    }

    @Test func testEnteredFullscreenAfterLeavingActiveSpaceWhileWindowed() {
        var tracker = WindowSpaceTracker()
        let sessionID = UUID(uuidString: "87654321-4321-4321-4321-210987654321")!
        let window = WindowIdentity(sessionID: sessionID, bundleID: "com.todesktop.230313mzl4w4u92")
        let frame = Frame(x: 100, y: 100, width: 1000, height: 700)

        _ = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: external,
                    frame: frame,
                    minimized: false,
                    axFullScreen: false
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 1
        )

        let left = tracker.observe(scan: [], aliveSessionIDs: [sessionID], spaceEpoch: 2)
        #expect(left == [
            .leftActiveSpace(
                bundleID: "com.todesktop.230313mzl4w4u92",
                sessionID: sessionID,
                lastDisplayID: external,
                wasFullscreen: false,
                spaceEpoch: 2
            )
        ])

        let entered = tracker.observe(
            scan: [
                TrackedWindowObservation(
                    window: window,
                    displayID: external,
                    frame: Frame(x: 0, y: 0, width: 2560, height: 1440),
                    minimized: false,
                    axFullScreen: true
                )
            ],
            aliveSessionIDs: [sessionID],
            spaceEpoch: 2
        )
        #expect(entered == [
            .enteredFullscreen(
                bundleID: "com.todesktop.230313mzl4w4u92",
                sessionID: sessionID,
                fromDisplayID: external,
                toDisplayID: external,
                spaceEpoch: 2
            )
        ])
        #expect(tracker.state(for: sessionID)?.visibility == .onActiveSpace)
        #expect(tracker.state(for: sessionID)?.isFullscreen == true)
        #expect(tracker.state(for: sessionID)?.lastWindowedDisplayID == external)
    }

    // MARK: known Space visibility

    private func observation(_ id: UUID, visibility: SpaceVisibility, space: WindowSpacePlace?,
                             display: String? = nil, fullscreen: Bool? = false) -> TrackedWindowObservation {
        TrackedWindowObservation(
            window: WindowIdentity(sessionID: id, bundleID: "example.fixture"),
            displayID: display ?? laptop, frame: Frame(x: 0, y: 0, width: 400, height: 300),
            minimized: false, axFullScreen: fullscreen, spaceVisibility: visibility, space: space)
    }

    private let one = WindowSpacePlace(id: 1, token: "1/desktop/-")
    private let two = WindowSpacePlace(id: 2, token: "2/desktop/22222222")

    @Test func hiddenReadingLeavesTheActiveSpaceEvenWhenTheWindowIsStillAnswered() {
        var tracker = WindowSpaceTracker()
        let id = UUID()
        tracker.observe(scan: [observation(id, visibility: .shown, space: one)], aliveSessionIDs: [id], spaceEpoch: 1)
        let step = tracker.observe(scan: [observation(id, visibility: .hidden, space: two)],
                                   aliveSessionIDs: [id], spaceEpoch: 2)
        #expect(step == [
            .leftActiveSpace(bundleID: "example.fixture", sessionID: id, lastDisplayID: laptop, wasFullscreen: false, spaceEpoch: 2),
            .movedSpace(bundleID: "example.fixture", sessionID: id, fromSpace: one.token, toSpace: two.token,
                        spaceShown: false, spaceEpoch: 2)])
        #expect(tracker.state(for: id)?.visibility == .offActiveSpace(sinceSpaceEpoch: 2))
        // Still hidden on the same Space: nothing new to say.
        #expect(tracker.observe(scan: [observation(id, visibility: .hidden, space: two)],
                                aliveSessionIDs: [id], spaceEpoch: 3).isEmpty)
        // Shown again: the existing return transition fires.
        let back = tracker.observe(scan: [observation(id, visibility: .shown, space: two)],
                                   aliveSessionIDs: [id], spaceEpoch: 4)
        #expect(back == [.returnedToActiveSpace(bundleID: "example.fixture", sessionID: id, displayID: laptop,
                                                isFullscreen: false, spaceEpoch: 4)])
    }

    @Test func hiddenWindowFrameDoesNotCountAsMovingBetweenDisplays() {
        var tracker = WindowSpaceTracker()
        let id = UUID()
        tracker.observe(scan: [observation(id, visibility: .shown, space: one)], aliveSessionIDs: [id], spaceEpoch: 1)
        let step = tracker.observe(scan: [observation(id, visibility: .hidden, space: one, display: external)],
                                   aliveSessionIDs: [id], spaceEpoch: 2)
        #expect(!step.contains { if case .movedDisplay = $0 { return true } else { return false } })
        #expect(tracker.state(for: id)?.lastDisplayID == laptop)
    }

    @Test func unknownReadingNeverClearsTheLastSpaceAndChangesNothingElse() {
        var tracker = WindowSpaceTracker()
        let id = UUID()
        tracker.observe(scan: [observation(id, visibility: .shown, space: one)], aliveSessionIDs: [id], spaceEpoch: 1)
        let step = tracker.observe(scan: [observation(id, visibility: .unknown, space: nil)],
                                   aliveSessionIDs: [id], spaceEpoch: 2)
        #expect(step.isEmpty)
        #expect(tracker.state(for: id)?.lastSpace == one)
    }

    @Test func absenceWithoutAReadingStillGuessesLeftActiveSpaceAsBefore() {
        var tracker = WindowSpaceTracker()
        let id = UUID()
        tracker.observe(scan: [observation(id, visibility: .unknown, space: nil)], aliveSessionIDs: [id], spaceEpoch: 1)
        let step = tracker.observe(scan: [], aliveSessionIDs: [id], spaceEpoch: 2)
        #expect(step == [.leftActiveSpace(bundleID: "example.fixture", sessionID: id, lastDisplayID: laptop,
                                          wasFullscreen: false, spaceEpoch: 2)])
        #expect(tracker.observe(scan: [], aliveSessionIDs: [], spaceEpoch: 3) == [
            .closed(bundleID: "example.fixture", sessionID: id, lastDisplayID: laptop, spaceEpoch: 3)])
    }

    @Test func shownWindowOnAnotherSpaceReportsMovedSpaceWithoutLeaving() {
        var tracker = WindowSpaceTracker()
        let id = UUID()
        tracker.observe(scan: [observation(id, visibility: .shown, space: one)], aliveSessionIDs: [id], spaceEpoch: 1)
        let step = tracker.observe(scan: [observation(id, visibility: .shown, space: two)],
                                   aliveSessionIDs: [id], spaceEpoch: 2)
        #expect(step == [.movedSpace(bundleID: "example.fixture", sessionID: id, fromSpace: one.token,
                                     toSpace: two.token, spaceShown: true, spaceEpoch: 2)])
    }
}
