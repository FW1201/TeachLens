import AppKit

/// One outline (or, without a line width, one filled area) of an annotation.
struct AnnotationShape {
    var path: CGPath
    var lineWidth: CGFloat?
}

@MainActor
final class AnnotationController {
    var currentTool: AnnotationTool = .pen
    var currentStyle: AnnotationStyle = .default

    // Typing mode state, mirroring TeachLens's font scaling and justification.
    static let defaultFontSize: CGFloat = 20
    var typingFontSize: CGFloat = AnnotationController.defaultFontSize
    var typingRightAligned: Bool = false
    /// PostScript/font family name used for typing mode. Empty means the
    /// system font, matching the default appearance.
    var typingFontName: String = ""

    private var annotations: [Annotation] = []
    /// What "clear" removed, so Undo can bring it back.
    private var cleared: [Annotation] = []
    private var inProgress: Annotation?
    private var textAnnotationIndex: Int?
    private var insertionPoint: CGPoint = CGPoint(x: 120, y: 120)

    /// Pen points closer together than this (content points) are merged.
    var pointSpacing: CGFloat = 0

    var annotationSnapshot: [Annotation] {
        annotations
    }

    /// Everything on screen, including the stroke being drawn.
    var visibleAnnotations: [Annotation] {
        inProgress.map { annotations + [$0] } ?? annotations
    }

    /// Builds the typing-mode font for the given name and size, falling back to
    /// the semibold system font when no custom font is configured or available.
    static func typingFont(named name: String, size: CGFloat) -> NSFont {
        if !name.isEmpty, let font = NSFont(name: name, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size, weight: .regular)
    }

    func reset() {
        annotations.removeAll()
        cleared.removeAll()
        inProgress = nil
        textAnnotationIndex = nil
        insertionPoint = CGPoint(x: 120, y: 120)
        currentTool = .pen
        currentStyle = .default
        typingFontSize = AnnotationController.defaultFontSize
        typingRightAligned = false
    }

    func setInsertionPoint(_ point: CGPoint) {
        insertionPoint = point
        textAnnotationIndex = nil
    }

    /// Starts a fresh typing session, matching TeachLens's behaviour when entering
    /// type mode (T enters left-justified, Shift+T right-justified).
    func beginTypingSession(rightAligned: Bool) {
        typingRightAligned = rightAligned
        textAnnotationIndex = nil
    }

    func increaseFontSize() {
        setTypingFontSize(typingFontSize * 1.1)
    }

    func decreaseFontSize() {
        setTypingFontSize(typingFontSize / 1.1)
    }

    private func setTypingFontSize(_ size: CGFloat) {
        typingFontSize = min(max(size, 10), 600)
        // Live-resize the text currently being typed, like TeachLens.
        if let textAnnotationIndex, annotations.indices.contains(textAnnotationIndex),
           annotations[textAnnotationIndex].tool == .text {
            annotations[textAnnotationIndex].fontSize = typingFontSize
        }
    }

    /// Whether the typing caret is locked in place. TeachLens lets the caret
    /// follow the mouse until the first character is typed, then locks it.
    var isTypingLocked: Bool {
        if let textAnnotationIndex, annotations.indices.contains(textAnnotationIndex),
           annotations[textAnnotationIndex].tool == .text {
            return true
        }
        return false
    }

    /// Returns the caret origin (top) and height in content space for the text
    /// currently being typed, or the insertion point when no text exists yet.
    func typingCaret() -> (origin: CGPoint, height: CGFloat)? {
        let activeAnnotation: Annotation?
        if let textAnnotationIndex, annotations.indices.contains(textAnnotationIndex),
           annotations[textAnnotationIndex].tool == .text {
            activeAnnotation = annotations[textAnnotationIndex]
        } else {
            activeAnnotation = nil
        }

        let fontSize = activeAnnotation?.fontSize ?? typingFontSize
        let fontName = activeAnnotation?.fontName ?? typingFontName
        let font = Self.typingFont(named: fontName, size: fontSize)
        let lineHeight = font.ascender - font.descender + font.leading

        guard let annotation = activeAnnotation, let point = annotation.points.first else {
            return (insertionPoint, lineHeight)
        }

        let lines = annotation.text.components(separatedBy: "\n")
        let lastLine = lines.last ?? ""
        let lastWidth = NSString(string: lastLine).size(withAttributes: [.font: font]).width
        let y = point.y + CGFloat(lines.count - 1) * lineHeight
        // Right-justified text grows to the left, so the caret stays at the
        // insertion point's x; left-justified text trails the last line.
        let x = annotation.rightAligned ? point.x : point.x + lastWidth
        return (CGPoint(x: x, y: y), lineHeight)
    }

    func begin(at point: CGPoint) {
        inProgress = Annotation(tool: currentTool, points: [point], style: currentStyle)
    }

    func begin(at point: CGPoint, tool: AnnotationTool) {
        inProgress = Annotation(tool: tool, points: [point], style: currentStyle)
    }

    func update(at point: CGPoint) {
        guard var annotation = inProgress else { return }
        // Let go of the stored copy so appending doesn't duplicate every point.
        inProgress = nil
        if annotation.tool == .pen || annotation.tool == .highlighter {
            StrokePath.append(point, to: &annotation.points, spacing: pointSpacing)
        } else if annotation.points.count == 1 {
            annotation.points.append(point)
        } else {
            annotation.points[1] = point
        }
        inProgress = annotation
    }

    func end(at point: CGPoint) {
        update(at: point)
        guard let annotation = inProgress else { return }
        annotations.append(annotation)
        inProgress = nil
    }

    func undo() {
        if annotations.popLast() == nil {
            annotations = cleared
            cleared.removeAll()
        }
        textAnnotationIndex = nil
    }

    func clear() {
        if !annotations.isEmpty { cleared = annotations }
        annotations.removeAll()
        inProgress = nil
        textAnnotationIndex = nil
    }

    func insertText(_ text: String) {
        if let textAnnotationIndex, annotations.indices.contains(textAnnotationIndex), annotations[textAnnotationIndex].tool == .text {
            annotations[textAnnotationIndex].text.append(contentsOf: text)
            return
        }

        let annotation = Annotation(tool: .text, points: [insertionPoint], style: currentStyle, text: text, fontSize: typingFontSize, fontName: typingFontName, rightAligned: typingRightAligned)
        annotations.append(annotation)
        textAnnotationIndex = annotations.indices.last
    }

    func deleteBackward() {
        guard let textAnnotationIndex, annotations.indices.contains(textAnnotationIndex), annotations[textAnnotationIndex].tool == .text else {
            _ = annotations.popLast()
            textAnnotationIndex = nil
            return
        }

        if annotations[textAnnotationIndex].text.isEmpty {
            annotations.remove(at: textAnnotationIndex)
            self.textAnnotationIndex = nil
        } else {
            annotations[textAnnotationIndex].text.removeLast()
        }
    }

    /// A highlight is the translucent highlighter tool or any shape drawn with
    /// the translucent Shift+color style. Text is never treated as a highlight.
    nonisolated static func isHighlight(_ annotation: Annotation) -> Bool {
        guard annotation.tool != .text else { return false }
        return annotation.tool == .highlighter || annotation.style.alpha < 1
    }

    func render(in context: CGContext, bounds: CGRect) {
        let all = visibleAnnotations
        let highlights = all.filter(Self.isHighlight)
        let solids = all.filter { !Self.isHighlight($0) }

        // Composite every highlight into a single transparency layer drawn at
        // full opacity, then blend the whole layer once at the highlight alpha.
        // This way overlapping highlight strokes (within or across annotations)
        // paint the same opaque pixels and never accumulate, so going over a
        // highlight again doesn't darken it. Highlights sit beneath solid ink.
        if !highlights.isEmpty {
            context.saveGState()
            context.setAlpha(AnnotationStyle.highlightAlpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            for annotation in highlights {
                render(annotation, in: context, forceOpaque: true)
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }

        for annotation in solids {
            render(annotation, in: context)
        }
    }

    private func render(_ annotation: Annotation, in context: CGContext, forceOpaque: Bool = false) {
        if annotation.tool == .text {
            Self.drawText(annotation)
            return
        }
        // Inside the highlight transparency layer everything is drawn opaque so
        // overlaps don't accumulate; the layer applies the highlight alpha once.
        let alpha: CGFloat = forceOpaque ? 1 : annotation.style.alpha
        let color = annotation.style.color.nsColor.withAlphaComponent(alpha)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for shape in Self.shapes(for: annotation) {
            context.addPath(shape.path)
            if let width = shape.lineWidth {
                context.setLineWidth(width)
                context.strokePath()
            } else {
                context.fillPath()
            }
        }
    }

    /// The outlines that make up an annotation (none for text), in content
    /// coordinates. Shared by the on-screen layers and by snapshots.
    static func shapes(for annotation: Annotation) -> [AnnotationShape] {
        guard let first = annotation.points.first, let last = annotation.points.last else { return [] }
        let width = annotation.style.rootWidth
        let highlight = isHighlight(annotation)
        let box = CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y).standardized
        switch annotation.tool {
        case .pen, .highlighter:
            if annotation.points.allSatisfy({ $0 == first }) { return [dot(at: first, width: width)] }
            return [AnnotationShape(path: StrokePath.path(through: annotation.points), lineWidth: width)]
        case .line, .arrow:
            if first == last { return [dot(at: first, width: width)] }
            // Only draw the arrowhead once the shaft is long enough to make the
            // direction unambiguous; until then show a plain line without a tip.
            if annotation.tool == .arrow, StrokePath.distance(first, last) >= width * 3.5 {
                // TeachLens anchors the arrowhead at the start point (where the
                // drag began) and trails the shaft out to the current cursor.
                return arrow(tail: last, tip: first, width: width)
            }
            return [AnnotationShape(path: StrokePath.path(through: [first, last]), lineWidth: width)]
        case .rectangle:
            // In highlight mode shapes are filled so they read as a highlight
            // swatch; otherwise they're outlined.
            return [AnnotationShape(path: CGPath(rect: box, transform: nil), lineWidth: highlight ? nil : width)]
        case .ellipse:
            return [AnnotationShape(path: CGPath(ellipseIn: box, transform: nil), lineWidth: highlight ? nil : width)]
        case .text:
            return []
        }
    }

    /// A click without a drag leaves a round dot.
    private static func dot(at point: CGPoint, width: CGFloat) -> AnnotationShape {
        let rect = CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width)
        return AnnotationShape(path: CGPath(ellipseIn: rect, transform: nil), lineWidth: nil)
    }

    private static func arrow(tail: CGPoint, tip: CGPoint, width: CGFloat) -> [AnnotationShape] {
        let dx = tip.x - tail.x
        let dy = tip.y - tail.y
        let length = StrokePath.distance(tail, tip)
        let ux: CGFloat = length > 0 ? dx / length : 1
        let uy: CGFloat = length > 0 ? dy / length : 0

        // Slightly larger than TeachLens's head (penWidth * 2.5 / 1.5) for a more
        // visible arrowhead.
        let headLength = width * 3.5
        let headHalfWidth = width * 2.0

        // Base midpoint, backed off from the tip along the shaft.
        let baseX = tip.x - ux * headLength
        let baseY = tip.y - uy * headLength
        // Wings perpendicular to the shaft.
        let left = CGPoint(x: baseX - uy * headHalfWidth, y: baseY + ux * headHalfWidth)
        let right = CGPoint(x: baseX + uy * headHalfWidth, y: baseY - ux * headHalfWidth)
        // Indented base center for a concave (nicer) arrowhead.
        let mid = CGPoint(x: tip.x - ux * headLength / 2, y: tip.y - uy * headLength / 2)

        // Filled arrowhead: tip -> left wing -> indented mid -> right wing.
        let head = CGMutablePath()
        head.addLines(between: [tip, left, mid, right])
        head.closeSubpath()
        // Shaft runs from the tail to the indented base of the head.
        return [AnnotationShape(path: StrokePath.path(through: [tail, mid]), lineWidth: width),
                AnnotationShape(path: head, lineWidth: nil)]
    }

    private static func textAttributes(_ annotation: Annotation) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = annotation.rightAligned ? .right : .left
        return [
            .font: typingFont(named: annotation.fontName, size: annotation.fontSize),
            .foregroundColor: annotation.style.color.nsColor.withAlphaComponent(annotation.style.alpha),
            .paragraphStyle: paragraph
        ]
    }

    /// Where a text annotation is drawn. Right-aligned text ends at the
    /// insertion point and grows to the left, as TeachLens's right-justified
    /// mode does.
    static func textFrame(_ annotation: Annotation) -> CGRect {
        let point = annotation.points.first ?? .zero
        let size = NSString(string: annotation.text).size(withAttributes: textAttributes(annotation))
        return CGRect(x: annotation.rightAligned ? point.x - size.width : point.x, y: point.y,
                      width: size.width, height: size.height)
    }

    /// Draws into the current NSGraphicsContext, which must be flipped.
    static func drawText(_ annotation: Annotation) {
        guard let point = annotation.points.first else { return }
        let attributes = textAttributes(annotation)
        let string = NSString(string: annotation.text)
        if annotation.rightAligned {
            string.draw(in: textFrame(annotation), withAttributes: attributes)
        } else {
            string.draw(at: point, withAttributes: attributes)
        }
    }
}

// MARK: - The teacher's pen

extension AnnotationController {
    /// Commands about the pen and the drawing; others are ignored.
    func apply(_ command: AppCommand) {
        switch command {
        case .setTool(let tool): currentTool = tool
        case .setColor(let color):
            currentStyle.color = color
            currentStyle.alpha = 1
        case .setHighlightColor(let color):
            currentStyle.color = color
            currentStyle.alpha = AnnotationStyle.highlightAlpha
        case .increasePenWidth: currentStyle.rootWidth += 1
        case .decreasePenWidth: currentStyle.rootWidth = max(1, currentStyle.rootWidth - 1)
        case .setPenWidth(let width): currentStyle.rootWidth = max(1, width)
        case .undo: undo()
        case .clear: clear()
        default: break
        }
    }

    /// Clears the drawing and picks up the pen the teacher used last.
    func takeUpPen(_ settings: AppSettings) {
        reset()
        let memory = PenMemory.load()
        currentTool = memory.tool
        currentStyle.color = memory.color
        currentStyle.rootWidth = settings.rootPenWidth
        typingFontName = settings.typingFontName
        typingFontSize = settings.typingFontSize
    }

    func putDownPen(_ store: SettingsStore) {
        var memory = PenMemory.load()
        let before = memory
        if currentTool != .text { memory.tool = currentTool }
        // Shift + a colour marks one thing; the pen keeps its own colour.
        if currentStyle.alpha == 1 { memory.color = currentStyle.color }
        if memory != before { memory.save() }
        var settings = store.load()
        if settings.rootPenWidth != currentStyle.rootWidth {
            settings.rootPenWidth = currentStyle.rootWidth
            store.save(settings)
        }
    }
}
