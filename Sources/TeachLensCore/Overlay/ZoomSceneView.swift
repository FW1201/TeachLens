import AppKit
import QuartzCore

/// The zoom overlay's picture. The screen image, the annotations, the text
/// caret and the pen dot are separate layers, so panning and zooming only move
/// them on the GPU, and a pen stroke redraws nothing but itself.
///
/// This view must sit in an unflipped parent: it places layers with a
/// bottom-left origin. Everything passed in uses the canvas's top-left origin.
@MainActor
final class ZoomSceneView: NSView {
    /// What to show. Points are in the canvas's coordinates (top-left origin);
    /// `source`, `annotations` and `caret` are in screen-content coordinates.
    struct Scene {
        var source: CGRect
        var annotations: [Annotation]
        /// Sketch pad: a plain colour instead of the screen.
        var blank: NSColor?
        var caret: (origin: CGPoint, height: CGFloat, color: NSColor)?
        var pen: (center: CGPoint, width: CGFloat, color: NSColor)?
        /// The zoom level is still changing.
        var zooming = false
    }

    let imageLayer = CALayer()
    let annotationLayers = AnnotationLayers()
    let caretLayer = CALayer()
    let penLayer = CALayer()

    init(frame frameRect: CGRect, smoothImage: Bool) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frameRect.size)
        root.masksToBounds = true
        root.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer = root
        wantsLayer = true
        autoresizingMask = [.width, .height]
        imageLayer.magnificationFilter = smoothImage ? .linear : .nearest
        for sublayer in [imageLayer, annotationLayers.root, caretLayer, penLayer] { root.addSublayer(sublayer) }
        caretLayer.isHidden = true
        penLayer.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Input belongs to the canvas view above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows a CGImage or an IOSurface of the whole display.
    func setImage(_ contents: Any) {
        withoutAnimation { imageLayer.contents = contents }
    }

    func update(_ scene: Scene) {
        guard bounds.width > 0, bounds.height > 0, scene.source.width > 0 else { return }
        let zoom = bounds.width / scene.source.width
        withoutAnimation {
            imageLayer.isHidden = scene.blank != nil
            layer?.backgroundColor = scene.blank?.cgColor ?? CGColor(gray: 0, alpha: 1)
            imageLayer.frame = Self.place(CGRect(origin: .zero, size: bounds.size), source: scene.source, in: bounds.size)
            annotationLayers.update(scene.annotations, source: scene.source, destination: bounds.size,
                                    contentsScale: window?.backingScaleFactor ?? 2, zooming: scene.zooming)

            caretLayer.isHidden = scene.caret == nil
            if let caret = scene.caret {
                let width = max(1, caret.height * 0.06)
                caretLayer.backgroundColor = caret.color.cgColor
                caretLayer.frame = Self.place(CGRect(x: caret.origin.x - width / 2, y: caret.origin.y, width: width, height: caret.height),
                                              source: scene.source, in: bounds.size)
            }
            penLayer.isHidden = scene.pen == nil
            if let pen = scene.pen {
                let radius = max(4, pen.width * zoom / 2)
                penLayer.backgroundColor = pen.color.cgColor
                penLayer.cornerRadius = radius
                penLayer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
                penLayer.position = CGPoint(x: pen.center.x, y: bounds.height - pen.center.y)
            }
        }
    }

    /// Where a rectangle of the screen content (top-left origin) lands in a
    /// layer of `size` with a bottom-left origin when `source` fills it.
    static func place(_ rect: CGRect, source: CGRect, in size: CGSize) -> CGRect {
        let zoom = size.width / source.width
        return CGRect(x: (rect.minX - source.minX) * zoom,
                      y: size.height - (rect.maxY - source.minY) * zoom,
                      width: rect.width * zoom, height: rect.height * zoom)
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Annotations as layers. Each one is drawn when it is added or changes; pans
/// only move the group, and a zoom level is drawn sharp once it settles.
@MainActor
final class AnnotationLayers {
    let root = CALayer()
    /// Highlights share one half-transparent group, so crossing strokes don't
    /// add up, and sit beneath solid ink.
    private let highlightGroup = CALayer()
    private let solidGroup = CALayer()
    private var highlights: [Entry] = []
    private var solids: [Entry] = []
    /// The zoom level the shapes are drawn for.
    private var drawnZoom: CGFloat = 0
    private var contentsScale: CGFloat = 0
    /// Number of annotations drawn so far; self-tests check that finished
    /// strokes are not drawn again.
    private(set) var drawCount = 0

    private struct Entry {
        var annotation: Annotation
        let layer: CALayer
    }

    /// Text is drawn to a bitmap no larger than this.
    private static let maxTextPixels: CGFloat = 8192

    init() {
        root.anchorPoint = .zero
        highlightGroup.opacity = Float(AnnotationStyle.highlightAlpha)
        highlightGroup.allowsGroupOpacity = true
        root.addSublayer(highlightGroup)
        root.addSublayer(solidGroup)
    }

    func update(_ annotations: [Annotation], source: CGRect, destination: CGSize, contentsScale: CGFloat, zooming: Bool) {
        let zoom = destination.width / source.width
        var redraw = false
        if drawnZoom == 0 || contentsScale != self.contentsScale || (!zooming && abs(zoom - drawnZoom) > zoom * 0.0001) {
            drawnZoom = zoom
            self.contentsScale = contentsScale
            redraw = true
        }
        let ratio = zoom / drawnZoom
        root.transform = abs(ratio - 1) < 0.0002 ? CATransform3DIdentity : CATransform3DMakeScale(ratio, ratio, 1)
        root.position = CGPoint(x: -source.minX * zoom, y: destination.height + source.minY * zoom)
        sync(annotations.filter(AnnotationController.isHighlight), with: &highlights, in: highlightGroup, redraw: redraw)
        sync(annotations.filter { !AnnotationController.isHighlight($0) }, with: &solids, in: solidGroup, redraw: redraw)
    }

    private func sync(_ annotations: [Annotation], with entries: inout [Entry], in group: CALayer, redraw: Bool) {
        while entries.count > annotations.count { entries.removeLast().layer.removeFromSuperlayer() }
        for (index, annotation) in annotations.enumerated() {
            if index < entries.count {
                if !redraw, entries[index].annotation == annotation { continue }
                entries[index].annotation = annotation
            } else {
                let layer = CALayer()
                group.addSublayer(layer)
                entries.append(Entry(annotation: annotation, layer: layer))
            }
            draw(annotation, in: entries[index].layer)
        }
    }

    private func draw(_ annotation: Annotation, in layer: CALayer) {
        drawCount += 1
        if annotation.tool == .text {
            layer.sublayers = nil
            drawText(annotation, in: layer)
            return
        }
        layer.contents = nil
        layer.bounds = .zero
        layer.position = .zero

        let shapes = AnnotationController.shapes(for: annotation)
        var outlines = (layer.sublayers ?? []).compactMap { $0 as? CAShapeLayer }
        while outlines.count > shapes.count { outlines.removeLast().removeFromSuperlayer() }
        while outlines.count < shapes.count {
            let outline = CAShapeLayer()
            outline.lineCap = .round
            outline.lineJoin = .round
            layer.addSublayer(outline)
            outlines.append(outline)
        }
        // Drawn at the zoomed size, with y pointing up.
        var toLayer = CGAffineTransform(scaleX: drawnZoom, y: -drawnZoom)
        let color = annotation.style.color.nsColor.cgColor
        for (shape, outline) in zip(shapes, outlines) {
            outline.contentsScale = contentsScale
            outline.path = shape.path.copy(using: &toLayer)
            outline.strokeColor = shape.lineWidth == nil ? nil : color
            outline.fillColor = shape.lineWidth == nil ? color : nil
            outline.lineWidth = (shape.lineWidth ?? 0) * drawnZoom
        }
    }

    private func drawText(_ annotation: Annotation, in layer: CALayer) {
        let frame = AnnotationController.textFrame(annotation)
        let padding = annotation.fontSize * 0.25
        let box = frame.insetBy(dx: -padding, dy: -padding)
        let scale = min(drawnZoom * contentsScale, Self.maxTextPixels / max(box.width, box.height, 1))
        let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
        layer.frame = CGRect(x: box.minX * drawnZoom, y: -box.maxY * drawnZoom,
                             width: box.width * drawnZoom, height: box.height * drawnZoom)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            layer.contents = nil
            return
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        AnnotationController.drawText(annotation)
        NSGraphicsContext.restoreGraphicsState()
        layer.contents = context.makeImage()
    }
}
