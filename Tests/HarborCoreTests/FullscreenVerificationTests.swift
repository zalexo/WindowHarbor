import Foundation
import Testing
@testable import HarborCore

struct FullscreenVerificationTests {
    let target = Display(id: "target", name: "Target", frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                         visibleFrame: Frame(x: 0, y: 25, width: 1000, height: 750))
    let other = Display(id: "other", name: "Other", frame: Frame(x: 1000, y: 0, width: 1000, height: 800),
                        visibleFrame: Frame(x: 1000, y: 25, width: 1000, height: 750))

    @Test(arguments: [true, false, nil] as [Bool?])
    func fullscreenRequiresKnownTrueMode(fullscreen: Bool?) {
        #expect(FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: fullscreen,
            minimized: false, frame: target.frame, target: target, environment: Environment(displays: [target, other]))
                == (fullscreen == true))
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func maximizedRequiresKnownFalseMode(fullscreen: Bool?) {
        #expect(FullscreenVerification.accepts(mode: .maximized, fullscreen: fullscreen,
            minimized: false, frame: target.visibleFrame, target: target, environment: Environment(displays: [target, other]))
                == (fullscreen == false))
    }

    @Test
    func unreadableMinimizedWrongDisplayAndAmbiguousGeometryFail() {
        let env = Environment(displays: [target, other])
        for minimized in [true, nil] as [Bool?] {
            #expect(!FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: true,
                minimized: minimized, frame: target.frame, target: target, environment: env))
        }
        for frame in [nil, other.frame, Frame(x: 500, y: 0, width: 1000, height: 800),
                      Frame(x: 0, y: 0, width: .nan, height: 800),
                      Frame(x: 0, y: 0, width: 0, height: 800)] as [Frame?] {
            #expect(!FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: true,
                minimized: false, frame: frame, target: target, environment: env))
        }
        #expect(!FullscreenVerification.accepts(mode: .maximized, fullscreen: false,
            minimized: false, frame: Frame(x: 10, y: 40, width: 500, height: 500), target: target, environment: env))
    }

    @Test
    func entryRequestIsRepeatedOnlyForAKnownWindowedWindowBeforeTheLastReadback() {
        let last = FullscreenVerification.entryReadbacks
        for readback in 1..<last {
            #expect(FullscreenVerification.mayRepeatEntry(afterReadback: readback, fullscreen: false,
                                                          minimized: false, frame: target.frame))
        }
        for readback in [0, last, last + 1] {
            #expect(!FullscreenVerification.mayRepeatEntry(afterReadback: readback, fullscreen: false,
                                                           minimized: false, frame: target.frame))
        }
        // Fullscreen elsewhere, unknown mode, minimized or unreadable geometry is a result.
        for fullscreen in [true, nil] as [Bool?] {
            #expect(!FullscreenVerification.mayRepeatEntry(afterReadback: 1, fullscreen: fullscreen,
                                                           minimized: false, frame: other.frame))
        }
        for minimized in [true, nil] as [Bool?] {
            #expect(!FullscreenVerification.mayRepeatEntry(afterReadback: 1, fullscreen: false,
                                                           minimized: minimized, frame: target.frame))
        }
        for frame in [nil, Frame(x: 0, y: 0, width: .nan, height: 800), Frame(x: 0, y: 0, width: 0, height: 800)] as [Frame?] {
            #expect(!FullscreenVerification.mayRepeatEntry(afterReadback: 1, fullscreen: false,
                                                           minimized: false, frame: frame))
        }
    }

    @Test
    func destinationOrderDoesNotResolveOverlapTies() {
        var duplicate = target
        duplicate.id = "another-uuid"
        for displays in [[target, duplicate], [duplicate, target]] {
            #expect(!FullscreenVerification.accepts(mode: .nativeFullScreen, fullscreen: true,
                minimized: false, frame: target.frame, target: target, environment: Environment(displays: displays)))
        }
    }
}
