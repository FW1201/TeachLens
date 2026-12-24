import Foundation

/// A countdown measured against the real end time. Counting timer ticks
/// instead falls behind whenever the Mac is busy or asleep.
struct CountdownClock: Sendable {
    private var end: TimeInterval

    init(seconds: Int, now: TimeInterval) {
        end = now + TimeInterval(seconds)
    }

    /// Whole seconds left, negative once time is up. The first second shows the
    /// full length, and 0 appears exactly at the end.
    func remaining(at now: TimeInterval) -> Int {
        // The small offset hides rounding errors of the subtraction.
        Int((end - now - 0.001).rounded(.up))
    }
}
