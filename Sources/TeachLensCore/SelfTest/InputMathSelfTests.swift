#if DEBUG
import Foundation

/// Scroll steps and stroke smoothing. Foundation only, like
/// `KeystrokeAccuracySelfTests`.
enum InputMathSelfTests {
    static func run() throws {
        try testFocusReturn()
        try testEscapeKey()
        try testScrollSteps()
        try testStrokePoints()
        try testStrokeCurves()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Input math: " + message) }
    }

    /// The keyboard goes back to the slides, but never away from something that
    /// opened meanwhile.
    private static func testFocusReturn() throws {
        try expect(FocusReturn.isLostToMenu(lostAt: 100, now: 100.05) && !FocusReturn.isLostToMenu(lostAt: 100, now: 102)
                   && !FocusReturn.isLostToMenu(lostAt: 100, now: 99),
                   "Only a window that lost the keyboard to the menu bar icon comes back")
        try expect(FocusReturn.isDue(asked: 3, now: 3, isActive: true, inDialog: false),
                   "Focus: the app beneath should get the keyboard back")
        try expect(!FocusReturn.isDue(asked: 3, now: 4, isActive: true, inDialog: false),
                   "Focus: a window opened since then keeps the keyboard")
        try expect(!FocusReturn.isDue(asked: 3, now: 3, isActive: true, inDialog: true)
                   && !FocusReturn.isDue(asked: 3, now: 3, isActive: false, inDialog: false),
                   "Focus: neither a dialog nor another app may lose the keyboard")
    }

    private static func testEscapeKey() throws {
        let toolbar = NSObject(), laser = NSObject()
        var closed: [String] = []
        var waiting = EscapeKey.Waiting()
        waiting.add(laser) { closed.append("laser") }
        waiting.add(toolbar) { closed.append("toolbar") }
        waiting.callLast()
        waiting.remove(toolbar)
        waiting.callLast()
        waiting.add(laser) { closed.append("laser again") }
        waiting.callLast()
        waiting.remove(laser)
        waiting.callLast()
        try expect(closed == ["toolbar", "laser", "laser again"] && waiting.isEmpty,
                   "Esc should close what opened last, once each: \(closed)")
        try expect(EscapeKey.isStuck(clicksPassThrough: false, screens: 1), "Esc must close a frozen screen that lost the keyboard")
        try expect(!EscapeKey.isStuck(clicksPassThrough: true, screens: 1) && !EscapeKey.isStuck(clicksPassThrough: false, screens: 2),
                   "Esc belongs to the app in use during live zoom, or on a second screen")
    }

    private static func testScrollSteps() throws {
        var wheel = ScrollStepper()
        try expect(wheel.steps(delta: 3, precise: false, coasting: false) == 1
                   && wheel.steps(delta: -0.1, precise: false, coasting: false) == -1, "A wheel notch is one step")

        // One short trackpad swipe: 24 events of 2 points, then coasting.
        var trackpad = ScrollStepper(pointsPerStep: 16)
        var total = 0
        for _ in 0..<24 { total += trackpad.steps(delta: 2, precise: true, coasting: false) }
        for _ in 0..<40 { total += trackpad.steps(delta: 4, precise: true, coasting: true) }
        try expect(total == 3, "48 points of travel should be 3 steps, got \(total)")
        try expect(trackpad.steps(delta: -15, precise: true, coasting: false) == 0
                   && trackpad.steps(delta: -1, precise: true, coasting: false) == -1, "Turning around starts counting afresh")
        try expect(trackpad.steps(delta: 40, precise: true, coasting: false) == 2, "A fast swipe can take several steps")
        try expect(trackpad.steps(delta: 0, precise: true, coasting: false) == 0, "No movement, no step")
    }

    private static func testStrokePoints() throws {
        var points = [CGPoint(x: 0, y: 0)]
        for i in 1...100 { StrokePath.append(CGPoint(x: Double(i) * 0.1, y: 0), to: &points, spacing: 2) }
        try expect(points.count <= 7, "Slow movement should not pile up points, got \(points.count)")
        try expect(points.last == CGPoint(x: 10, y: 0), "The line should reach the pen tip, got \(String(describing: points.last))")
        for (a, b) in zip(points.dropLast(), points.dropFirst().dropLast()) {
            try expect(StrokePath.distance(a, b) >= 2 - 1e-9, "Kept points should be spaced out")
        }
        var every = [CGPoint(x: 0, y: 0)]
        for i in 1...5 { StrokePath.append(CGPoint(x: Double(i) * 0.1, y: 0), to: &every, spacing: 0) }
        try expect(every.count == 6, "Without a spacing every point is kept")
    }

    private static func testStrokeCurves() throws {
        try expect(StrokePath.curves(through: []).isEmpty && StrokePath.curves(through: [.zero, CGPoint(x: 1, y: 1)]).isEmpty,
                   "Two points are a straight line")
        let zigzag = (0..<10).map { CGPoint(x: Double($0) * 10, y: $0.isMultiple(of: 2) ? 0 : 20) }
        let curves = StrokePath.curves(through: zigzag)
        try expect(curves.count == 8 && curves.last?.end == zigzag.last, "The curve should end at the last point")
        // Smooth joints: the direction into a joint equals the direction out of it.
        for (a, b) in zip(curves, curves.dropFirst()) {
            let into = CGPoint(x: a.end.x - a.control.x, y: a.end.y - a.control.y)
            let out = CGPoint(x: b.control.x - a.end.x, y: b.control.y - a.end.y)
            try expect(abs(into.x * out.y - into.y * out.x) < 1e-9 && into.x * out.x + into.y * out.y > 0,
                       "Curves should join without a corner")
        }
    }
}
#endif
