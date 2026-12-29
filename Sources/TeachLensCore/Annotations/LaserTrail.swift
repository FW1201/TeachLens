import CoreGraphics
import Foundation

/// What a laser pointer leaves behind: a trail that fades after a moment and is
/// never saved. Shared by the whiteboard and the live screen.
struct LaserTrail {
    static let life: TimeInterval = 1.2

    /// Points with the time they were drawn.
    private(set) var strokes: [[(point: CGPoint, time: TimeInterval)]] = []
    /// The dot stays where the pointer rests.
    var isHeld = false
    var width: CGFloat = 6
    var glow: CGFloat = 16

    var isEmpty: Bool { strokes.isEmpty }
    /// Only the dot under a resting pointer is left, so nothing moves.
    var isResting: Bool { isHeld && strokes.count == 1 && strokes[0].count == 1 }

    /// Everything the trail covers.
    var rect: CGRect {
        var box = CGRect.null
        for stroke in strokes {
            for (point, _) in stroke { box = box.union(CGRect(origin: point, size: .zero)) }
        }
        return box.isNull ? box : box.insetBy(dx: -glow, dy: -glow)
    }

    mutating func begin(at point: CGPoint, now: TimeInterval) {
        strokes.append([(point, now)])
        isHeld = true
    }

    mutating func add(_ point: CGPoint, now: TimeInterval) {
        guard let last = strokes.indices.last else { return begin(at: point, now: now) }
        if isResting { strokes[last][0].time = now }
        strokes[last].append((point, now))
    }

    /// Drops what has faded.
    mutating func fade(now: TimeInterval) {
        if isHeld, let last = strokes.indices.last, let point = strokes[last].indices.last {
            strokes[last][point].time = now
        }
        strokes = strokes.map { stroke in stroke.filter { now - $0.time < Self.life } }.filter { !$0.isEmpty }
    }

    mutating func clear() {
        strokes = []
        isHeld = false
    }

    /// A comet tail: the trail thins out with age. It is painted in one solid
    /// colour and blended as a whole, so joints between segments don't show.
    func draw(in context: CGContext, now: TimeInterval) {
        guard !strokes.isEmpty else { return }
        let now = isResting ? strokes[0][0].time : now
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(CGColor(red: 1, green: 0.15, blue: 0.2, alpha: 1))
        for (width, alpha) in [(glow, 0.35), (self.width, 1.0)] {
            context.saveGState()
            context.setAlpha(alpha)
            context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
            for stroke in strokes {
                guard var previous = stroke.first?.point else { continue }
                for (point, time) in stroke {
                    let left = CGFloat(max(0, 1 - (now - time) / Self.life))
                    context.setLineWidth(max(0.5, width * left))
                    // A lone point still shows as a dot.
                    context.strokeLineSegments(between: [previous, previous == point ? CGPoint(x: point.x + 0.1, y: point.y) : point])
                    previous = point
                }
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        context.restoreGState()
    }
}
