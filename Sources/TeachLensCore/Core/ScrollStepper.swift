import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Turns scrolling into whole steps (one pen width, one minute). A trackpad
/// sends dozens of tiny deltas per swipe and keeps coasting afterwards;
/// treating each one as a step makes values jump far past the target.
struct ScrollStepper {
    /// Points of trackpad travel per step.
    var pointsPerStep: Double = 16
    private var accumulated = 0.0

    init(pointsPerStep: Double = 16) {
        self.pointsPerStep = pointsPerStep
    }

    /// Steps to take for one scroll event: positive is up.
    mutating func steps(delta: Double, precise: Bool, coasting: Bool) -> Int {
        guard delta != 0, !coasting else { return 0 }
        // A classic wheel sends one event per notch.
        guard precise else { return delta > 0 ? 1 : -1 }
        if (delta > 0) != (accumulated > 0) { accumulated = 0 }
        accumulated += delta
        let steps = (accumulated / pointsPerStep).rounded(.towardZero)
        accumulated -= steps * pointsPerStep
        return Int(steps)
    }

    #if canImport(AppKit)
    mutating func steps(for event: NSEvent) -> Int {
        let delta = event.scrollingDeltaY == 0 ? event.deltaY : event.scrollingDeltaY
        return steps(delta: Double(delta), precise: event.hasPreciseScrollingDeltas, coasting: !event.momentumPhase.isEmpty)
    }
    #endif
}
