import HarborCore
import Testing

/// Pure: readings passed in by hand, no displays and no timers.
struct DisplaySettleSamplerTests {
    @Test func threeEqualUsableReadingsInARowSettle() {
        var sampler = DisplaySettleSampler()
        let run = sampler.restart()
        #expect(sampler.observe(run: run, key: "a", usable: true) == .readAgain)
        #expect(sampler.observe(run: run, key: "a", usable: true) == .readAgain)
        #expect(sampler.observe(run: run, key: "a", usable: true) == .settled)
    }

    @Test func aDifferentOrUnusableReadingStartsTheCountAgain() {
        var sampler = DisplaySettleSampler()
        let run = sampler.restart()
        for (key, usable) in [("a", true), ("a", true), ("b", true), ("b", true), ("b", false), ("b", true)] {
            #expect(sampler.observe(run: run, key: key, usable: usable) == .readAgain)
        }
        #expect(sampler.observe(run: run, key: "b", usable: true) == .settled)
    }

    @Test func aNewerRunOrACancellationSupersedesTheOlderOne() {
        var sampler = DisplaySettleSampler()
        let old = sampler.restart()
        _ = sampler.observe(run: old, key: "a", usable: true)
        _ = sampler.observe(run: old, key: "a", usable: true)
        let new = sampler.restart()
        #expect(sampler.observe(run: old, key: "a", usable: true) == .superseded)
        // Readings of the older run do not count for the new one.
        #expect(sampler.observe(run: new, key: "a", usable: true) == .readAgain)
        sampler.cancel()
        #expect(sampler.observe(run: new, key: "a", usable: true) == .superseded)
    }

    @Test func displaysThatNeverSettleAreAbandonedAfterTheLimit() {
        var sampler = DisplaySettleSampler()
        let run = sampler.restart()
        for index in 0..<DisplaySettleSampler.maxAttempts {
            #expect(sampler.observe(run: run, key: "\(index)", usable: true) == .readAgain)
        }
        #expect(sampler.observe(run: run, key: "last", usable: true)
                == .abandoned(attempts: DisplaySettleSampler.maxAttempts))
    }
}
