import Foundation
import Testing
@testable import HarborCore

struct TraceEventTests {
    private let laptop = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let external = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    private func observation(epoch: Int = 1, placements: [String]? = nil) -> TraceObservation {
        TraceObservation(
            displayUUIDs: [laptop],
            placementDisplayIDs: placements ?? [laptop],
            spaceEpoch: epoch)
    }

    private func observed(epoch: Int = 1, includePlacement: Bool = true) -> String {
        let placement = includePlacement ? " placementDisplayIDs=\(laptop)" : ""
        return "displayUUIDs=\(laptop)\(placement) spaceId=unavailable spaceEpoch=\(epoch)"
    }

    @Test func testLaunchFreezeAndSamplingLines() {
        #expect(TraceEvent.launch(trusted: false) == TraceEvent(category: "launch", message: "phase=start trusted=false"))
        #expect(TraceEvent.accessibilityTrustStatus(trusted: true) ==
            TraceEvent(category: "launch", message: "phase=accessibilityTrust trusted=true"))
        #expect(TraceEvent.freeze() == TraceEvent(category: "launch", message: "phase=freeze"))
        #expect(TraceEvent.samplingScheduled(generation: 3) ==
            TraceEvent(category: "launch", message: "phase=scheduled generation=3"))
        #expect(TraceEvent.samplingStable(generation: 3, displays: 2, usable: true,
                                          observation: observation(epoch: 3)) ==
            TraceEvent(category: "launch", message: "phase=settle generation=3 displays=2 usable=true \(observed(epoch: 3))"))
        #expect(TraceEvent.samplingAbandoned(generation: 3, attempts: 12) ==
            TraceEvent(category: "launch", message: "phase=abandoned generation=3 attempts=12"))
    }

    @Test func testSettleLoadCaptureAndRestoreLines() {
        let seen = observation(epoch: 4)
        let fields = observed(epoch: 4)
        #expect(TraceEvent.settleStart(epoch: 4, generation: 2, displays: 2, profileHit: true,
                                        paused: false, loadFailed: false, trusted: true,
                                        observation: seen).message ==
            "phase=start epoch=4 generation=2 displays=2 profileHit=true paused=false loadFailed=false trusted=true \(fields)")
        #expect(TraceEvent.settleResult(epoch: 4, generation: 2, displays: 2,
                                         outcome: .learningNew, profileHit: false, observation: seen).message ==
            "phase=result epoch=4 generation=2 displays=2 outcome=learningNew profileHit=false \(fields)")
        #expect(TraceEvent.settleResult(epoch: 4, generation: 2, displays: 3,
                                         outcome: .skippedSameKey, profileHit: true, observation: seen).message ==
            "phase=result epoch=4 generation=2 displays=3 outcome=skippedSameKey profileHit=true \(fields)")
        #expect(TraceEvent.loadFailed(errorCode: 260).message == "phase=failed errorCode=260")
        #expect(TraceEvent.loadSucceeded(profileCount: 2).message == "phase=ok profiles=2")
        #expect(TraceEvent.capture(outcome: .skipped, reason: .gateClosed, manual: false, epoch: 4,
                                    generation: 2, displays: 0, updates: 0, quarantined: 1, profileHit: false,
                                    observation: seen).message ==
            "outcome=skipped reason=gateClosed manual=false epoch=4 generation=2 displays=0 updates=0 quarantined=1 profileHit=false \(fields)")
        #expect(TraceEvent.capture(outcome: .saved, manual: true, epoch: 4, generation: 2, displays: 2,
                                    updates: 3, quarantined: 0, profileHit: true, observation: seen).message ==
            "outcome=saved manual=true epoch=4 generation=2 displays=2 updates=3 quarantined=0 profileHit=true \(fields)")
        #expect(TraceEvent.capture(outcome: .saveFailed, reason: .saveFailed, manual: false, epoch: 4,
                                    generation: 2, displays: 2, updates: 1, quarantined: 0, profileHit: true,
                                    errorCode: 513, observation: seen).message ==
            "outcome=saveFailed reason=saveFailed manual=false epoch=4 generation=2 displays=2 updates=1 quarantined=0 profileHit=true errorCode=513 \(fields)")
        #expect(TraceEvent.restoreAttempted(epoch: 4, generation: 2, placements: 5, profileHit: true,
                                             observation: seen).message ==
            "phase=attempted epoch=4 generation=2 placements=5 profileHit=true \(fields)")
        #expect(TraceEvent.restoreAttempted(epoch: 4, generation: 2, placements: 5, profileHit: true,
                                             quarantined: 1, observation: seen).message ==
            "phase=attempted epoch=4 generation=2 placements=5 profileHit=true quarantined=1 \(fields)")
        #expect(TraceEvent.restoreSkipped(epoch: 4, generation: 2, reason: .noProfile, observation: seen).message ==
            "phase=skipped epoch=4 generation=2 reason=noProfile \(fields)")
        #expect(TraceEvent.restoreSkipped(epoch: 4, generation: 2, reason: .sameKey,
                                           profileHit: true, quarantined: 3, observation: seen).message ==
            "phase=skipped epoch=4 generation=2 reason=sameKey profileHit=true quarantined=3 \(fields)")
        #expect(TraceEvent.restoreResult(epoch: 4, generation: 2, attempted: 4, applied: 1,
                                          skipped: 2, quarantined: 1, observation: seen).message ==
            "phase=result epoch=4 generation=2 attempted=4 applied=1 skipped=2 quarantined=1 \(fields)")
        #expect(TraceEvent.restoreVerified(epoch: 4, generation: 2, checked: 3, drifted: 1,
                                            quarantined: 2, observation: seen).message ==
            "phase=verified epoch=4 generation=2 checked=3 drifted=1 quarantined=2 \(fields)")
    }

    @Test func testObservationSummaryKeepsKnownDisplaysAndUnavailableSpace() {
        let event = TraceEvent.capture(
            outcome: .saved, manual: false, epoch: 1, generation: 1, displays: 1, updates: 2,
            quarantined: 0, profileHit: true,
            observation: TraceObservation(
                displayUUIDs: [external, "Window Title", laptop, laptop, "https://documents.example/report"],
                placementDisplayIDs: [laptop, "not-a-display", laptop],
                spaceEpoch: 7))
        #expect(event.message ==
            "outcome=saved manual=false epoch=1 generation=1 displays=1 updates=2 quarantined=0 profileHit=true displayUUIDs=\(laptop),\(external) placementDisplayIDs=\(laptop) spaceId=unavailable spaceEpoch=7")
        #expect(!event.message.contains("Window"))
        #expect(!event.message.contains("http"))
        #expect(!event.message.contains("not-a-display"))
        #expect(event.message.contains("spaceId=\(TraceObservation.unavailableSpaceID)"))

        let withoutStored = TraceEvent.accessibilityScan(
            apps: 1, windows: 1, attributeErrors: 0, errorCode: nil,
            observation: observation(epoch: 2, placements: []))
        #expect(withoutStored.message ==
            "phase=scan apps=1 windows=1 attributeErrors=0 \(observed(epoch: 2, includePlacement: false))")
        #expect(!withoutStored.message.contains("placementDisplayIDs"))
    }

    @Test func testActiveSpaceLineOmitsWindowCountUnlessScanIsRunning() {
        let seen = observation(epoch: 2, placements: [])
        let idle = TraceEvent.activeSpaceChanged(displays: 1, scanningWindows: nil, observation: seen)
        #expect(idle.category == "space")
        #expect(idle.message ==
            "phase=changed displays=1 \(observed(epoch: 2, includePlacement: false))")
        #expect(!idle.message.contains("windows="))
        let scanning = TraceEvent.activeSpaceChanged(displays: 1, scanningWindows: 4, observation: seen)
        #expect(scanning.message ==
            "phase=changed displays=1 windows=4 \(observed(epoch: 2, includePlacement: false))")
        #expect(scanning.message.contains("spaceId=unavailable"))
        #expect(!scanning.message.contains("spaceId=1"))
    }

    @Test func testDisplaySnapshotKeepsUUIDsAndDropsOtherText() {
        let event = TraceEvent.displaySnapshot(count: 2, usable: true, ids: [
            "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB",
            "Window Title",
            "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            "https://documents.example/report",
            "0,0,1440,900"
        ])
        #expect(event.category == "displays")
        #expect(event.message ==
            "phase=snapshot count=2 usable=true ids=AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA,BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")
        #expect(!event.message.contains("Window"))
        #expect(!event.message.contains("Title"))
        #expect(!event.message.contains("http"))
        #expect(!event.message.contains("1440"))
    }

    @Test func testAccessibilityScanOmitsErrorCodeWhenAbsent() {
        let seen = observation()
        let fields = observed()
        #expect(TraceEvent.accessibilityScan(apps: 3, windows: 5, attributeErrors: 1, errorCode: -25204,
                                              observation: seen).message ==
            "phase=scan apps=3 windows=5 attributeErrors=1 errorCode=-25204 \(fields)")
        #expect(TraceEvent.accessibilityScan(apps: 3, windows: 5, attributeErrors: 0, errorCode: nil,
                                              observation: seen).message ==
            "phase=scan apps=3 windows=5 attributeErrors=0 \(fields)")
    }

    @Test func testFormattedLinesStayOperational() {
        let seen = observation()
        let events = [
            TraceEvent.launch(trusted: true),
            TraceEvent.freeze(),
            TraceEvent.samplingScheduled(generation: 1),
            TraceEvent.samplingStable(generation: 1, displays: 1, usable: true, observation: seen),
            TraceEvent.samplingAbandoned(generation: 1, attempts: 12),
            TraceEvent.settleStart(epoch: 1, generation: 1, displays: 1, profileHit: false,
                                    paused: false, loadFailed: true, trusted: false, observation: seen),
            TraceEvent.settleResult(epoch: 1, generation: 1, displays: 1, outcome: .skippedLoadFailed,
                                     profileHit: false, observation: seen),
            TraceEvent.loadFailed(errorCode: 260),
            TraceEvent.loadSucceeded(profileCount: 0),
            TraceEvent.capture(outcome: .unchanged, manual: false, epoch: 1, generation: 1,
                                displays: 1, updates: 0, quarantined: 2, profileHit: true, observation: seen),
            TraceEvent.restoreAttempted(epoch: 1, generation: 1, placements: 0, profileHit: true, observation: seen),
            TraceEvent.restoreSkipped(epoch: 1, generation: 1, reason: .untrusted, observation: seen),
            TraceEvent.restoreResult(epoch: 1, generation: 1, attempted: 0, applied: 0, skipped: 0,
                                      quarantined: 0, observation: seen),
            TraceEvent.restoreVerified(epoch: 1, generation: 1, checked: 0, drifted: 0, quarantined: 0,
                                        observation: seen),
            TraceEvent.displaySnapshot(count: 0, usable: false, ids: []),
            TraceEvent.accessibilityScan(apps: 0, windows: 0, attributeErrors: 0, errorCode: nil, observation: seen),
            TraceEvent.activeSpaceChanged(displays: 1, scanningWindows: nil, observation: seen)
        ]
        for event in events {
            let text = "\(event.category) \(event.message)"
            #expect(!text.contains("\n"))
            #expect(!text.contains("{"))
            #expect(!text.contains("}"))
            #expect(!text.lowercased().contains("title"))
            #expect(!text.contains("http"))
            #expect(!text.contains("://"))
            #expect(!text.contains(".json"))
            #expect(!text.contains("AXDocument"))
        }
    }

    @Test func testWindowTransitionLinesFormatShortSessionAndStayOperational() {
        let sessionID = UUID(uuidString: "12345678-90AB-CDEF-1234-567890ABCDEF")!
        let appeared = TraceEvent.windowTransition(.appeared(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            displayID: external,
            isFullscreen: false,
            spaceEpoch: 1
        ))
        #expect(appeared.category == "window")
        #expect(appeared.message ==
            "transition=appeared bundleID=com.google.Chrome session=12345678 display=\(external) fullscreen=false spaceEpoch=1")

        let entered = TraceEvent.windowTransition(.enteredFullscreen(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            fromDisplayID: external,
            toDisplayID: external,
            spaceEpoch: 2
        ))
        #expect(entered.message ==
            "transition=enteredFullscreen bundleID=com.google.Chrome session=12345678 fromDisplay=\(external) toDisplay=\(external) fullscreen=true spaceEpoch=2")

        let left = TraceEvent.windowTransition(.leftActiveSpace(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            lastDisplayID: external,
            wasFullscreen: true,
            spaceEpoch: 3
        ))
        #expect(left.message ==
            "transition=leftActiveSpace bundleID=com.google.Chrome session=12345678 display=\(external) fullscreen=true spaceEpoch=3")

        let returned = TraceEvent.windowTransition(.returnedToActiveSpace(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            displayID: external,
            isFullscreen: true,
            spaceEpoch: 4
        ))
        #expect(returned.message ==
            "transition=returnedToActiveSpace bundleID=com.google.Chrome session=12345678 display=\(external) fullscreen=true spaceEpoch=4")

        let moved = TraceEvent.windowTransition(.movedDisplay(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            fromDisplayID: external,
            toDisplayID: laptop,
            isFullscreen: true,
            spaceEpoch: 5
        ))
        #expect(moved.message ==
            "transition=movedDisplay bundleID=com.google.Chrome session=12345678 fromDisplay=\(external) toDisplay=\(laptop) fullscreen=true spaceEpoch=5")

        let exited = TraceEvent.windowTransition(.exitedFullscreen(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            fromDisplayID: laptop,
            toDisplayID: laptop,
            spaceEpoch: 6
        ))
        #expect(exited.message ==
            "transition=exitedFullscreen bundleID=com.google.Chrome session=12345678 fromDisplay=\(laptop) toDisplay=\(laptop) fullscreen=false spaceEpoch=6")

        let closed = TraceEvent.windowTransition(.closed(
            bundleID: "com.google.Chrome",
            sessionID: sessionID,
            lastDisplayID: laptop,
            spaceEpoch: 6
        ))
        #expect(closed.message ==
            "transition=closed bundleID=com.google.Chrome session=12345678 display=\(laptop) spaceEpoch=6")

        let relocation = TraceEvent.fullscreenRelocation(
            phase: "start",
            bundleID: "com.jetbrains.intellij",
            sessionID: sessionID,
            fromDisplayID: laptop,
            toDisplayID: external,
            epoch: 3,
            generation: 4
        )
        #expect(relocation.category == "window")
        #expect(relocation.message ==
            "phase=start bundleID=com.jetbrains.intellij session=12345678 fromDisplay=\(laptop) toDisplay=\(external) epoch=3 generation=4")
    }

    // MARK: Space reads

    @Test func summaryLineKeepsTheExactUnavailableTextWithoutData() {
        let seen = TraceObservation(displayUUIDs: [], spaceEpoch: 12)
        let event = TraceEvent.activeSpaceChanged(displays: 1, scanningWindows: nil, observation: seen)
        #expect(event.message.hasSuffix("spaceId=unavailable spaceEpoch=12"))
        #expect(!event.message.contains("spaceState"))
    }

    @Test func summaryLineNamesTheCurrentSpacesAndTheReadState() {
        let map = SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: laptop, currentSpaceID: 1, spaces: []),
            DisplaySpaces(displayID: external, currentSpaceID: 3419, spaces: [])])
        let seen = TraceObservation(displayUUIDs: [], spaceEpoch: 12, spaces: SpaceTraceSummary(map: map, state: .stable))
        let event = TraceEvent.activeSpaceChanged(displays: 1, scanningWindows: nil, observation: seen)
        #expect(event.message.hasSuffix("spaceId=AAAAAAAA:1,BBBBBBBB:3419 spaceState=stable spaceEpoch=12"))
    }

    @Test func spaceReadLinesCarryCountsAndNoNames() {
        var counts = SpaceScanCounts()
        counts.linked = 7; counts.unlinked = 1; counts.mismatched = 0
        counts.shown = 5; counts.hidden = 2; counts.unknown = 1; counts.unregisteredHidden = 4; counts.readMs = 9
        let event = TraceEvent.spaceRead(counts, observation: TraceObservation(displayUUIDs: [], spaceEpoch: 3))
        #expect(event.category == "space")
        #expect(event.message == "phase=read state=stable linked=7 unlinked=1 mismatched=0 shown=5 hidden=2 unknown=1 unregisteredHidden=4 spaceReadMs=9 displayUUIDs= spaceId=unavailable spaceEpoch=3")
    }

    @Test func mapAndMovedLinesUseCleanedPrefixes() {
        let map = SpaceMap(mode: .perDisplay, displays: [
            DisplaySpaces(displayID: external, currentSpaceID: 3417, spaces: [
                SpaceEntry(id: 3219, uuid: "1B83B4C9-0000-0000-0000-000000000000 {x}", kind: .fullscreen),
                SpaceEntry(id: 3417, uuid: "AF32EA31-0000-0000-0000-000000000000", kind: .desktop)])])
        let line = TraceEvent.spaceMap(map.displays[0], in: map)
        #expect(line.category == "space")
        #expect(line.message == "phase=map display=BBBBBBBB current=3417 spaces=3219/fullscreen/1B83B4C9,3417/desktop/AF32EA31")
        let moved = TraceEvent.spaceMoved(map.displays[0].spaces[0], from: laptop, to: external)
        #expect(moved.message == "phase=spaceMoved space=3219/fullscreen/1B83B4C9 fromDisplay=AAAAAAAA toDisplay=BBBBBBBB")
    }

    @Test func movedSpaceTransitionLine() {
        let sessionID = UUID(uuidString: "12345678-90AB-CDEF-1234-567890ABCDEF")!
        let event = TraceEvent.windowTransition(.movedSpace(
            bundleID: "com.google.Chrome", sessionID: sessionID, fromSpace: "3417/desktop/AF32EA31",
            toSpace: "3419/desktop/1FED5940", spaceShown: false, spaceEpoch: 2))
        #expect(event.category == "window")
        #expect(event.message == "transition=movedSpace bundleID=com.google.Chrome session=12345678 fromSpace=3417/desktop/AF32EA31 toSpace=3419/desktop/1FED5940 spaceShown=false spaceEpoch=2")
    }
}
