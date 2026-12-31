import AppKit
import QuartzCore

/// The rings that show students where the pointer clicks. A ring appears the
/// moment a button goes down, stays under the pointer while it is held or
/// dragged, and spreads out when it is released. With the highlight ring on,
/// the spreading ring stays centred on it; otherwise it marks where the click was.
///
/// Drawn with Core Animation in its own view: a click never waits for the
/// keystroke pills to be laid out, and never inherits their animation.
@MainActor
final class ClickEffectView: NSView {
    /// Blue for the left button, orange for the others. Each ring also has a
    /// white edge, so one of the two always stands out from the background.
    static let primaryColor = CGColor(srgbRed: 0.0, green: 0.44, blue: 1.0, alpha: 1)
    static let secondaryColor = CGColor(srgbRed: 0.93, green: 0.42, blue: 0.0, alpha: 1)
    static let radius: CGFloat = 22
    /// A quick click still shows its ring this long before it spreads.
    static let minimumPress: CFTimeInterval = 0.12
    static let releaseDuration: CFTimeInterval = 0.42

    private struct Press {
        let ring: CALayer
        let startedAt: CFTimeInterval
        let followsPointer: Bool
    }
    private var presses: [String: Press] = [:]
    /// Released rings that are still spreading out.
    private var spreading: [CALayer] = []

    var isPressing: Bool { !presses.isEmpty }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Layer-hosting: the sublayers are ours alone, bottom-left origin.
        layer = CALayer()
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows a ring at `point` (view coordinates) until `release`. With
    /// `followsPointer` false a drag lets go of it: on the whiteboard the pen
    /// stroke is the feedback, and a ring around it would be in the way.
    func press(_ button: String, at point: CGPoint, color: CGColor, scale: CGFloat, followsPointer: Bool = true) {
        release(button)
        let ring = makeRing(color: color, scale: scale)
        ring.position = point
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.addSublayer(ring)
        if !TeachLensChrome.reduceMotion {
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1.35
            shrink.toValue = 1
            shrink.duration = 0.12
            shrink.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(shrink, forKey: "press")
        }
        CATransaction.commit()
        presses[button] = Press(ring: ring, startedAt: CACurrentMediaTime(), followsPointer: followsPointer)
    }

    /// Keeps held rings under the pointer during a drag.
    func move(to point: CGPoint) {
        guard !presses.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (button, press) in presses {
            if press.followsPointer { press.ring.position = point } else { release(button) }
        }
        CATransaction.commit()
    }

    /// Keeps every ring on the pointer, spreading ones included, in the same
    /// frame as the highlight ring.
    func follow(_ point: CGPoint) {
        guard !presses.isEmpty || !spreading.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for press in presses.values where press.followsPointer { press.ring.position = point }
        for ring in spreading { ring.position = point }
        CATransaction.commit()
    }

    func release(_ button: String) {
        guard let press = presses.removeValue(forKey: button) else { return }
        let ring = press.ring
        let now = CACurrentMediaTime()

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0.85, 0]
        fade.keyTimes = [0, 0.4, 1]
        let group = CAAnimationGroup()
        group.animations = [fade]
        if !TeachLensChrome.reduceMotion {
            let spread = CABasicAnimation(keyPath: "transform.scale")
            spread.fromValue = 1
            spread.toValue = 1.6
            group.animations = [fade, spread]
        }
        group.duration = Self.releaseDuration
        group.beginTime = now + max(0, press.startedAt + Self.minimumPress - now)
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if press.followsPointer { spreading.append(ring) }
        ring.opacity = 0
        ring.add(group, forKey: "release")
        CATransaction.commit()
        // Not a completion block: that one comes early by the wait above, and
        // the ring would stay behind for its last moments.
        let end = group.beginTime + group.duration - now
        DispatchQueue.main.asyncAfter(deadline: .now() + end) { [weak self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.removeFromSuperlayer()
            CATransaction.commit()
            self?.spreading.removeAll { $0 === ring }
        }
    }

    /// Lets go of rings whose button came up unseen.
    func releaseAll(heldFor minimum: CFTimeInterval = 0) {
        let now = CACurrentMediaTime()
        for (button, press) in presses where now - press.startedAt >= minimum { release(button) }
    }

    func clear() {
        presses = [:]
        spreading = []
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private func makeRing(color: CGColor, scale: CGFloat) -> CALayer {
        let line = 3.5 * scale
        let side = (Self.radius * scale + line * 2) * 2
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let circle = CGPath(ellipseIn: bounds.insetBy(dx: line * 2, dy: line * 2), transform: nil)
        let backing = window?.backingScaleFactor ?? 2

        let edge = CAShapeLayer()
        edge.fillColor = nil
        edge.strokeColor = CGColor(gray: 1, alpha: 0.95)
        edge.lineWidth = line + 3 * scale
        let body = CAShapeLayer()
        body.fillColor = color.copy(alpha: 0.24)
        body.strokeColor = color
        body.lineWidth = line

        let ring = CALayer()
        ring.bounds = bounds
        for shape in [edge, body] {
            shape.frame = bounds
            shape.path = circle
            shape.contentsScale = backing
            ring.addSublayer(shape)
        }
        return ring
    }
}
