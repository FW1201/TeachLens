import Foundation

/// Keeps the paused stretches out of a recording: turns capture times into
/// movie times. All times are seconds on the capture clock.
struct RecordingTimeline: Equatable {
    private let startedAt: TimeInterval
    /// Seconds paused so far, without the pause that is going on now.
    private var removed: TimeInterval = 0
    private var pausedAt: TimeInterval?
    private var lastPause: ClosedRange<TimeInterval>?

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    var isPaused: Bool { pausedAt != nil }

    mutating func pause(at time: TimeInterval) {
        guard pausedAt == nil else { return }
        pausedAt = max(time, lastPause?.upperBound ?? startedAt)
    }

    mutating func resume(at time: TimeInterval) {
        guard let pausedAt else { return }
        let end = max(time, pausedAt)
        lastPause = pausedAt...end
        removed += end - pausedAt
        self.pausedAt = nil
    }

    /// How much earlier something captured at `time` belongs in the movie, or
    /// nil when it was captured during a pause. Sound and pictures arrive a
    /// little late, so a sample can still belong before the last pause.
    func offset(at time: TimeInterval) -> TimeInterval? {
        if let pausedAt, time >= pausedAt { return nil }
        guard let lastPause, time < lastPause.upperBound else { return removed }
        if time >= lastPause.lowerBound { return nil }
        return removed - (lastPause.upperBound - lastPause.lowerBound)
    }

    /// The recorded length so far.
    func elapsed(at now: TimeInterval) -> TimeInterval {
        max(0, (pausedAt ?? now) - startedAt - removed)
    }

    /// "5:07", or "1:02:09" from an hour on.
    static func text(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let minutes = String(format: total >= 3600 ? "%02d:%02d" : "%d:%02d", total / 60 % 60, total % 60)
        return total >= 3600 ? "\(total / 3600):\(minutes)" : minutes
    }
}
