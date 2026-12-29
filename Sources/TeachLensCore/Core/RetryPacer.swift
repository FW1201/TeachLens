import Foundation

/// Spaces out restarts of something that keeps failing right away. A failure
/// after a healthy run restarts at once.
struct RetryPacer: Sendable {
    /// Running at least this long counts as healthy.
    static let healthy: TimeInterval = 5
    static let longestDelay: TimeInterval = 8

    private(set) var failures = 0

    /// Failing for long enough that the teacher should know.
    var isTroubled: Bool { failures >= 4 }

    /// Notes a failure after `lifetime` seconds and returns how long to wait.
    mutating func failed(after lifetime: TimeInterval) -> TimeInterval {
        if lifetime >= Self.healthy {
            failures = 0
            return 0
        }
        failures += 1
        return min(Self.longestDelay, 0.25 * pow(2, Double(failures - 1)))
    }

    mutating func succeeded() {
        failures = 0
    }
}
