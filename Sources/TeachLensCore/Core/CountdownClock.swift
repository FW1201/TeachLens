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

/// Reads and writes the length of a class countdown.
enum CountdownLength {
    static let maximum = 180 * 60

    static func text(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "8" is eight minutes, "2:30" two and a half. Nil for anything else, for
    /// zero and for more than three hours.
    static func seconds(from text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "：", with: ":")
            .split(separator: ":", omittingEmptySubsequences: false)
        let seconds: Int
        switch parts.count {
        case 1:
            guard let minutes = Double(parts[0]), minutes.isFinite, minutes >= 0, minutes <= 1000 else { return nil }
            seconds = Int((minutes * 60).rounded())
        case 2:
            guard let minutes = Int(parts[0]), let rest = Int(parts[1]), (0...1000).contains(minutes), (0..<60).contains(rest)
            else { return nil }
            seconds = minutes * 60 + rest
        default:
            return nil
        }
        return (1...maximum).contains(seconds) ? seconds : nil
    }
}
