/// Decides when the displays have settled after a change. Pure: the app takes a reading about once
/// a second and passes it in; three equal usable readings in a row are a settled setup.
/// Each restart or cancellation makes the readings of an older run meaningless.
public struct DisplaySettleSampler: Sendable {
    public enum Verdict: Equatable, Sendable {
        /// A newer display event or a cancellation replaced this run.
        case superseded
        case readAgain
        case settled
        /// The displays kept changing for the whole run.
        case abandoned(attempts: Int)
    }

    /// Readings after the first that must repeat it.
    public static let requiredRepeats = 2
    /// Readings after the first before a run gives up.
    public static let maxAttempts = 12

    public private(set) var run = 0
    private var previousKey: String?
    private var repeats = 0
    private var attempts = 0

    public init() {}

    /// Starts a new run and returns its number.
    public mutating func restart() -> Int {
        run += 1
        previousKey = nil
        repeats = 0
        attempts = 0
        return run
    }

    /// Ends the current run without starting another: sleep, or Quit.
    public mutating func cancel() { _ = restart() }

    public mutating func observe(run: Int, key: String, usable: Bool) -> Verdict {
        guard run == self.run else { return .superseded }
        repeats = usable && key == previousKey ? repeats + 1 : 0
        if repeats >= Self.requiredRepeats { return .settled }
        guard attempts < Self.maxAttempts else { return .abandoned(attempts: attempts) }
        previousKey = key
        attempts += 1
        return .readAgain
    }
}
