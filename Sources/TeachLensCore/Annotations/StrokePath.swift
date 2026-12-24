import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Hand-drawn lines as smooth curves, for the pen and the whiteboard.
enum StrokePath {
    struct Curve: Equatable {
        var control: CGPoint
        var end: CGPoint
    }

    /// Adds a pointer position to a stroke. The newest point keeps moving with
    /// the pointer until it is `spacing` away from the one before, so slow
    /// hand jitter adds no corners and the line still reaches the pen tip.
    static func append(_ point: CGPoint, to points: inout [CGPoint], spacing: CGFloat) {
        let count = points.count
        if spacing > 0, count >= 2, distance(points[count - 2], points[count - 1]) < spacing {
            points[count - 1] = point
        } else {
            points.append(point)
        }
    }

    /// Quadratic curves from the first point to the last, bending at each point
    /// in between and joining halfway between neighbours, where the directions
    /// match. Straight lines between points show as corners when drawing fast.
    static func curves(through points: [CGPoint]) -> [Curve] {
        guard points.count > 2 else { return [] }
        let lastBend = points.count - 2
        return (1...lastBend).map { i in
            let next = points[i + 1]
            let end = i == lastBend ? next : CGPoint(x: (points[i].x + next.x) / 2, y: (points[i].y + next.y) / 2)
            return Curve(control: points[i], end: end)
        }
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    #if canImport(CoreGraphics)
    static func path(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        let curves = curves(through: points)
        if curves.isEmpty {
            path.addLine(to: last)
        } else {
            for curve in curves { path.addQuadCurve(to: curve.end, control: curve.control) }
        }
        return path
    }
    #endif
}
