import Testing
import Foundation
@testable import HarborCore

struct RestoreVerificationTests {
    private let target = Frame(x: 100, y: 200, width: 800, height: 600)

    @Test func testDelayStaysInsideFiveSecondLearningCooldown() {
        #expect(RestoreVerification.delay == 1)
        #expect(RestoreVerification.delay > 0)
        #expect(RestoreVerification.delay < 5)
    }

    @Test func testAcceptsExactAndBoundaryToleranceFramesInSameEpoch() {
        #expect(RestoreVerification.verify(
            expectedEpoch: 7, currentEpoch: 7, target: target, actual: target) == .accept)

        let withinFourPoints = Frame(
            x: target.x + 4, y: target.y - 4,
            width: target.width + 4, height: target.height - 4)
        #expect(RestoreVerification.verify(
            expectedEpoch: 7, currentEpoch: 7, target: target, actual: withinFourPoints) == .accept)
    }

    @Test func testQuarantinesFrameBeyondFourPointTolerance() {
        let driftedX = Frame(x: target.x + 4.01, y: target.y, width: target.width, height: target.height)
        let driftedY = Frame(x: target.x, y: target.y - 4.01, width: target.width, height: target.height)
        let driftedWidth = Frame(x: target.x, y: target.y, width: target.width + 4.01, height: target.height)
        let driftedHeight = Frame(x: target.x, y: target.y, width: target.width, height: target.height - 4.01)

        #expect(RestoreVerification.verify(
            expectedEpoch: 3, currentEpoch: 3, target: target, actual: driftedX) == .quarantine)
        #expect(RestoreVerification.verify(
            expectedEpoch: 3, currentEpoch: 3, target: target, actual: driftedY) == .quarantine)
        #expect(RestoreVerification.verify(
            expectedEpoch: 3, currentEpoch: 3, target: target, actual: driftedWidth) == .quarantine)
        #expect(RestoreVerification.verify(
            expectedEpoch: 3, currentEpoch: 3, target: target, actual: driftedHeight) == .quarantine)
    }

    @Test func testQuarantinesMissingFrameInSameEpoch() {
        #expect(RestoreVerification.verify(
            expectedEpoch: 5, currentEpoch: 5, target: target, actual: nil) == .quarantine)
    }

    @Test func testStaleEpochIsIgnoredEvenWhenFrameDriftedOrMissing() {
        let drifted = Frame(x: 900, y: 900, width: 400, height: 300)
        #expect(RestoreVerification.verify(
            expectedEpoch: 5, currentEpoch: 6, target: target, actual: target) == .ignoreStaleEpoch)
        #expect(RestoreVerification.verify(
            expectedEpoch: 5, currentEpoch: 6, target: target, actual: drifted) == .ignoreStaleEpoch)
        #expect(RestoreVerification.verify(
            expectedEpoch: 5, currentEpoch: 6, target: target, actual: nil) == .ignoreStaleEpoch)
    }

    @Test func testOnlyLiveUnminimizedWindowedElementsAreEligibleForVerification() {
        #expect(RestoreVerification.shouldVerifyWindow(isLive: true, minimized: false, axFullScreen: false))
        #expect(!RestoreVerification.shouldVerifyWindow(isLive: false, minimized: false, axFullScreen: false))
        #expect(!RestoreVerification.shouldVerifyWindow(isLive: true, minimized: true, axFullScreen: false))
        #expect(!RestoreVerification.shouldVerifyWindow(isLive: true, minimized: nil, axFullScreen: false))
        #expect(!RestoreVerification.shouldVerifyWindow(isLive: true, minimized: false, axFullScreen: true))
        #expect(!RestoreVerification.shouldVerifyWindow(isLive: true, minimized: false, axFullScreen: nil))
    }
}
