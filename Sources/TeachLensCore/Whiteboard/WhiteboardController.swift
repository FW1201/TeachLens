import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

enum WhiteboardTool: String, CaseIterable, Sendable {
    case pen, highlighter, laser, eraser, move
    case line, arrow, rectangle, ellipse, text

    /// The drawing tools on the bar; shapes and text sit in one menu.
    static let barTools: [WhiteboardTool] = [.pen, .highlighter, .laser]
    static let shapeTools: [WhiteboardTool] = [.line, .arrow, .rectangle, .ellipse, .text]

    var isShape: Bool { Self.shapeTools.contains(self) }
    /// Whether colour and width mean anything to the tool.
    var usesColor: Bool { self != .eraser && self != .laser && self != .move }

    var title: String {
        switch self {
        case .pen: return L10n.t("Pen", "畫筆")
        case .highlighter: return L10n.t("Highlighter", "螢光筆")
        case .laser: return L10n.t("Laser Pointer", "雷射筆")
        case .eraser: return L10n.t("Eraser", "橡皮擦")
        case .move: return L10n.t("Move", "移動")
        case .line: return L10n.t("Line", "直線")
        case .arrow: return L10n.t("Arrow", "箭頭")
        case .rectangle: return L10n.t("Box", "方框")
        case .ellipse: return L10n.t("Ellipse", "圓形")
        case .text: return L10n.t("Text", "文字")
        }
    }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .laser: return "wand.and.rays"
        case .eraser: return "eraser"
        case .move: return "hand.draw"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        }
    }

    var key: String? {
        switch self {
        case .pen: return "P"
        case .highlighter: return "H"
        case .laser: return "L"
        case .eraser: return "E"
        case .move: return "V"
        case .arrow: return "A"
        case .ellipse: return "O"
        case .text: return "T"
        default: return nil
        }
    }

    var strokeKind: WhiteboardStrokeKind {
        switch self {
        case .line: return .line
        case .arrow: return .arrow
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .text: return .text
        default: return .free
        }
    }
}

@MainActor
final class WhiteboardModel: ObservableObject {
    @Published var document: WhiteboardDocument
    @Published var tool: WhiteboardTool = .pen
    @Published var color: WhiteboardColor = WhiteboardColor.palette[0]
    @Published var width: Double = 4
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var undoStack: [WhiteboardDocument] = []
    /// What Undo took back, until something new is drawn.
    private var redoStack: [WhiteboardDocument] = []
    /// What the last checkpoint dropped, in case nothing changed after all.
    private var droppedRedo: [WhiteboardDocument] = []

    static let widths: [Double] = [2, 4, 8, 12]

    init(document: WhiteboardDocument) {
        self.document = document
    }

    func checkpoint() {
        undoStack.append(document)
        if undoStack.count > 100 { undoStack.removeFirst() }
        droppedRedo = redoStack
        redoStack = []
        updateHistory()
    }

    /// Drops the checkpoint taken for a gesture that changed nothing (an eraser
    /// tap that missed every stroke), so Undo isn't spent on a no-op.
    func discardCheckpointIfUnchanged() {
        guard let last = undoStack.last, last == document else { return }
        undoStack.removeLast()
        redoStack = droppedRedo
        droppedRedo = []
        updateHistory()
    }

    private func updateHistory() {
        if canUndo == undoStack.isEmpty { canUndo = !undoStack.isEmpty }
        if canRedo == redoStack.isEmpty { canRedo = !redoStack.isEmpty }
    }

    /// Erases around `point`. Touching nothing publishes nothing, so moving the
    /// eraser over empty paper costs no redraw.
    func erase(at point: CGPoint, radius: Double) -> Bool {
        guard document.hasStroke(at: point, radius: radius) else { return false }
        document.erase(at: point, radius: radius)
        return true
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(document)
        document = last
        updateHistory()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        updateHistory()
    }
}

/// The stroke in progress and the laser, on a clear layer above the page. A
/// drag redraws only the part of this layer that changed.
@MainActor
final class WhiteboardInkView: NSView {
    var stroke: WhiteboardStroke?
    var laser = LaserTrail()
    /// The page's place in this view; canvas points are scaled into it.
    var pageRect: CGRect = .zero { didSet { if pageRect != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var scale: CGFloat { pageRect.width / WhiteboardDocument.canvasSize.width }

    /// Redraws a part given in canvas coordinates.
    func invalidate(_ canvas: CGRect) {
        guard !canvas.isNull, !canvas.isEmpty else { return }
        setNeedsDisplay(CGRect(x: pageRect.minX + canvas.minX * scale, y: pageRect.minY + canvas.minY * scale,
                               width: canvas.width * scale, height: canvas.height * scale).insetBy(dx: -2, dy: -2))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard stroke != nil || !laser.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: pageRect)
        context.translateBy(x: pageRect.minX, y: pageRect.minY)
        context.scaleBy(x: scale, y: scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if let stroke { WhiteboardRenderer.stroke(stroke, in: context) }
        laser.draw(in: context, now: ProcessInfo.processInfo.systemUptime)
        context.restoreGState()
    }
}

/// The drawing surface. Maps the view to the fixed page canvas (aspect fit).
///
/// Performance: the page lives in a bitmap at the view's pixel size. A finished
/// stroke is added to it, so its cost doesn't grow with the page; only undo,
/// erasing or another page start the bitmap over. The stroke in progress and
/// the laser are drawn by `WhiteboardInkView`, so a drag doesn't touch the page.
final class WhiteboardCanvasView: NSView, NSTextFieldDelegate {
    var model: WhiteboardModel?
    var onChange: (() -> Void)?
    private let ink = WhiteboardInkView(frame: .zero)
    private var cachedPage: WhiteboardPage?
    private var cachedPixelSize: CGSize = .zero
    private var cachedContext: CGContext?
    private var cachedImage: CGImage?
    /// The decoded screenshot of the page last drawn.
    private var screenshot: (data: Data, image: CGImage)?
    /// How often the bitmap was started over; self-tests check that adding a
    /// stroke doesn't.
    private(set) var fullPageDraws = 0

    private var laserLink: CADisplayLink?

    /// The stroke being moved: its place on the page, and where it was grabbed.
    private var moving: (index: Int, stroke: WhiteboardStroke, grab: CGPoint)?

    /// The text box being typed into, and where (canvas coordinates).
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero

    /// Room kept around the page for the floating toolbars.
    static let insets = NSEdgeInsets(top: 66, left: 28, bottom: 62, right: 28)
    /// Pointer moves shorter than this (canvas points) don't add a point.
    static let minimumPointSpacing: CGFloat = 1.2
    static let eraserRadius: Double = 14

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(ink)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        ink.frame = bounds
        ink.pageRect = pageRect
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pageRect: CGRect {
        let i = Self.insets
        let area = CGRect(x: bounds.minX + i.left, y: bounds.minY + i.top,
                          width: max(1, bounds.width - i.left - i.right),
                          height: max(1, bounds.height - i.top - i.bottom))
        return WhiteboardRenderer.aspectFit(WhiteboardDocument.canvasSize, in: area).integral
    }

    private var canvasScale: CGFloat { pageRect.width / WhiteboardDocument.canvasSize.width }

    private func canvasPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let rect = pageRect
        let scale = WhiteboardDocument.canvasSize.width / rect.width
        return CGPoint(x: (p.x - rect.minX) * scale, y: (p.y - rect.minY) * scale)
    }

    private func viewPoint(_ canvas: CGPoint) -> CGPoint {
        let rect = pageRect
        return CGPoint(x: rect.minX + canvas.x * canvasScale, y: rect.minY + canvas.y * canvasScale)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        cachedContext = nil
        needsDisplay = true
    }

    /// The page as a bitmap, brought up to date with as little drawing as possible.
    func pageImage(_ page: WhiteboardPage, pixelSize: CGSize) -> CGImage? {
        if let cachedContext, cachedPixelSize == pixelSize, let old = cachedPage,
           old.background == page.background, old.imagePNG == page.imagePNG,
           page.strokes.starts(with: old.strokes) {
            if page.strokes.count == old.strokes.count, let cachedImage { return cachedImage }
            cachedImage = nil
            WhiteboardRenderer.draw(page.strokes[old.strokes.count...], in: cachedContext)
        } else {
            let width = Int(pixelSize.width), height = Int(pixelSize.height)
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / WhiteboardDocument.canvasSize.width,
                            y: -CGFloat(height) / WhiteboardDocument.canvasSize.height)
            WhiteboardRenderer.drawBackground(page, screenshot: decodedScreenshot(page), in: context)
            WhiteboardRenderer.draw(page.strokes[...], in: context)
            cachedContext = context
            cachedPixelSize = pixelSize
            fullPageDraws += 1
        }
        cachedPage = page
        cachedImage = cachedContext?.makeImage()
        return cachedImage
    }

    private func decodedScreenshot(_ page: WhiteboardPage) -> CGImage? {
        guard let data = page.imagePNG else { return nil }
        if let screenshot, screenshot.data == data { return screenshot.image }
        guard let image = WhiteboardRenderer.screenshot(of: page) else { return nil }
        screenshot = (data, image)
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        guard let model, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = pageRect
        let backing = window?.backingScaleFactor ?? 2

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 3), blur: 14, color: CGColor(gray: 0, alpha: 0.22))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.clip()
        var page = model.document.currentPage
        // The stroke being moved is drawn on the layer above.
        if let moving, page.strokes.indices.contains(moving.index) { page.strokes.remove(at: moving.index) }
        if let image = pageImage(page,
                                 pixelSize: CGSize(width: rect.width * backing, height: rect.height * backing)) {
            // The bitmap is upright; flip locally because this view is flipped.
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        }
        context.restoreGState()
    }

    // MARK: Ink

    /// Shows the stroke in progress (nil removes it).
    private func setActiveStroke(_ stroke: WhiteboardStroke?, changed: CGRect) {
        ink.stroke = stroke
        ink.invalidate(changed)
    }

    private func startLaser() {
        guard laserLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(laserTick(_:)))
        link.add(to: .main, forMode: .common)
        laserLink = link
    }

    private func stopLaser() {
        laserLink?.invalidate()
        laserLink = nil
        ink.laser.clear()
        ink.needsDisplay = true
    }

    @objc private func laserTick(_ link: CADisplayLink) {
        let before = ink.laser.rect
        ink.laser.fade(now: ProcessInfo.processInfo.systemUptime)
        ink.invalidate(before.union(ink.laser.rect))
        if ink.laser.isEmpty { stopLaser() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The display link keeps its target alive, so it must not outlive the window.
        if window == nil {
            stopLaser()
            setGestureActive(false)
        }
    }

    /// While drawing, macOS delivers every pointer position instead of merging
    /// the ones between two screen refreshes.
    private func setGestureActive(_ active: Bool) {
        NSEvent.isMouseCoalescingEnabled = !active
    }

    // MARK: Text

    private func beginText(at canvas: CGPoint) {
        commitText()
        guard let model else { return }
        textOrigin = canvas
        let probe = WhiteboardStroke(points: [canvas], color: model.color, width: model.width, isHighlighter: false,
                                     kind: .text, text: "")
        let fontSize = probe.fontSize * canvasScale
        let origin = viewPoint(canvas)
        let field = NSTextField(frame: NSRect(x: origin.x - 4, y: origin.y - 2, width: 320, height: fontSize * 1.5))
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        field.textColor = NSColor(cgColor: model.color.cgColor) ?? .black
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        field.focusRingType = .exterior
        field.placeholderString = L10n.t("Type, then press Return", "輸入文字後按 Return")
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
    }

    /// Adds the typed text to the page (empty text adds nothing).
    private func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        guard let model, !text.isEmpty else { return }
        model.checkpoint()
        model.document.currentPage.strokes.append(
            WhiteboardStroke(points: [textOrigin], color: model.color, width: model.width, isHighlighter: false,
                             kind: .text, text: text))
        needsDisplay = true
        onChange?()
        window?.makeFirstResponder(self)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            textField?.stringValue = ""
            commitText()
            return true
        }
        return false
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        commitText()
        window?.makeFirstResponder(self)
        let point = canvasPoint(event)
        switch model.tool {
        case .laser:
            ink.laser.begin(at: point, now: ProcessInfo.processInfo.systemUptime)
            setGestureActive(true)
            startLaser()
            return
        case .text:
            beginText(at: point)
            return
        case .move:
            guard let index = model.document.currentPage.topStroke(at: point) else { return }
            let stroke = model.document.currentPage.strokes[index]
            moving = (index, stroke, point)
            setActiveStroke(stroke, changed: stroke.paintedRect)
            needsDisplay = true
            NSCursor.closedHand.set()
            return
        default:
            break
        }
        setGestureActive(true)
        model.checkpoint()
        switch model.tool {
        case .eraser:
            erase(at: point)
        case .line, .arrow, .rectangle, .ellipse:
            setActiveStroke(WhiteboardStroke(points: [point, point], color: model.color, width: model.width,
                                             isHighlighter: false, kind: model.tool.strokeKind), changed: .null)
        case .pen, .highlighter:
            let highlighter = model.tool == .highlighter
            let stroke = WhiteboardStroke(points: [point], color: model.color,
                                          width: highlighter ? max(16, model.width * 4) : model.width,
                                          isHighlighter: highlighter)
            setActiveStroke(stroke, changed: stroke.paintedRect)
        case .laser, .text, .move:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model else { return }
        let point = canvasPoint(event)
        if model.tool == .eraser {
            erase(at: point)
        } else if model.tool == .laser {
            guard ink.laser.isHeld else { return }
            ink.laser.add(point, now: ProcessInfo.processInfo.systemUptime)
        } else if let moving {
            let before = ink.stroke?.paintedRect ?? .null
            let moved = moving.stroke.moved(from: moving.grab, to: point)
            setActiveStroke(moved, changed: before.union(moved.paintedRect))
        } else if var stroke = ink.stroke {
            // Let go of the drawn copy so adding a point doesn't duplicate them all.
            ink.stroke = nil
            var changed = CGRect.null
            if stroke.kind == .free {
                StrokePath.append(point, to: &stroke.points, spacing: Self.minimumPointSpacing)
                // A new point bends the curve back to the two before it.
                var tail = stroke
                tail.points = Array(stroke.points.suffix(4))
                changed = tail.paintedRect
            } else {
                changed = stroke.paintedRect
                stroke.points[stroke.points.count - 1] = point
                changed = changed.union(stroke.paintedRect)
            }
            setActiveStroke(stroke, changed: changed)
        }
    }

    private func finishMoving(_ index: Int) {
        moving = nil
        window?.invalidateCursorRects(for: self)
        guard let model, let stroke = ink.stroke else { return }
        setActiveStroke(nil, changed: stroke.paintedRect)
        needsDisplay = true
        guard model.document.currentPage.strokes.indices.contains(index),
              model.document.currentPage.strokes[index] != stroke else { return }
        model.checkpoint()
        model.document.currentPage.strokes[index] = stroke
        onChange?()
    }

    override func resetCursorRects() {
        if model?.tool == .move { addCursorRect(pageRect, cursor: .openHand) }
    }

    private func erase(at point: CGPoint) {
        if model?.erase(at: point, radius: Self.eraserRadius) == true { needsDisplay = true }
    }

    override func mouseUp(with event: NSEvent) {
        setGestureActive(false)
        guard let model else { return }
        if ink.laser.isHeld {
            ink.laser.isHeld = false
            return
        }
        if let moving {
            finishMoving(moving.index)
            return
        }
        guard model.tool != .laser, model.tool != .text, model.tool != .move else { return }
        if let stroke = ink.stroke {
            let first = stroke.points.first ?? .zero, last = stroke.points.last ?? .zero
            // A shape needs a real drag; a click without one adds nothing.
            if stroke.kind == .free || hypot(last.x - first.x, last.y - first.y) > 3 {
                model.document.currentPage.strokes.append(stroke)
            } else {
                model.discardCheckpointIfUnchanged()
            }
            setActiveStroke(nil, changed: stroke.paintedRect)
        } else {
            model.discardCheckpointIfUnchanged()
        }
        needsDisplay = true
        onChange?()
    }

    override func keyDown(with event: NSEvent) {
        // ⌘A, ⌘P and the like belong to the menus and the system, not to a tool.
        guard let model, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            return super.keyDown(with: event)
        }
        // Not while a stroke is on its way: another page would get it.
        guard moving == nil, ink.stroke == nil else { return }
        switch Int(event.keyCode) {
        case 123: model.document.go(-1)            // ←
        case 124: model.document.go(1)             // →
        case 35: model.tool = .pen                 // P
        case 4: model.tool = .highlighter          // H
        case 37: model.tool = .laser               // L
        case 14: model.tool = .eraser              // E
        case 9: model.tool = .move                 // V
        case 0: model.tool = .arrow                // A
        case 31: model.tool = .ellipse             // O
        case 17: model.tool = .text                // T
        default:
            super.keyDown(with: event)
            return
        }
        needsDisplay = true
        onChange?()
    }
}

struct WhiteboardCanvas: NSViewRepresentable {
    @ObservedObject var model: WhiteboardModel
    let onChange: () -> Void

    func makeNSView(context: Context) -> WhiteboardCanvasView {
        let view = WhiteboardCanvasView(frame: .zero)
        view.model = model
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: WhiteboardCanvasView, context: Context) {
        view.model = model
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

/// The whiteboard window's content: the page fills the window and two
/// floating glass bars carry the controls, matching Graphical Mode.
struct WhiteboardView: View {
    @ObservedObject var model: WhiteboardModel
    let onChange: () -> Void
    let onInsertScreenshot: () -> Void
    let onExportPDF: () -> Void
    let onExportPNG: () -> Void
    let onToggleFullScreen: () -> Void

    @State private var showingPages = false

    var body: some View {
        ZStack {
            WhiteboardCanvas(model: model, onChange: onChange)
            VStack {
                toolBar
                Spacer(minLength: 0)
                pageBar
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    // MARK: Tool bar

    private func toolHelp(_ tool: WhiteboardTool) -> String {
        tool.key.map { L10n.t("\(tool.title) (\($0))", "\(tool.title)（\($0)）") } ?? tool.title
    }

    private func toolButton(_ tool: WhiteboardTool, index: Int) -> some View {
        Button { model.tool = tool } label: { Image(systemName: tool.symbol) }
            .buttonStyle(ChromeIconButtonStyle(isOn: model.tool == tool, tint: tool == .laser ? .red : .accentColor))
            .help(toolHelp(tool))
            .accessibilityLabel(tool.title)
            .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
            .staggered(index)
    }

    private var shapesMenu: some View {
        let current = model.tool.isShape ? model.tool : nil
        return Menu {
            ForEach(WhiteboardTool.shapeTools, id: \.self) { tool in
                MenuChoice(toolHelp(tool), tool.symbol, isOn: tool == current) { model.tool = tool }
            }
        } label: {
            Image(systemName: current?.symbol ?? "square.on.circle")
        }
        .menuStyle(.button)
        .buttonStyle(ChromeIconButtonStyle(isOn: current != nil))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.t("Shapes and text", "形狀與文字"))
        .accessibilityLabel(L10n.t("Shapes and text", "形狀與文字"))
    }

    private var toolBar: some View {
        HStack(spacing: 4) {
            ForEach(Array(WhiteboardTool.barTools.enumerated()), id: \.element) { index, tool in
                toolButton(tool, index: index)
            }
            shapesMenu.staggered(3)
            toolButton(.eraser, index: 4)
            toolButton(.move, index: 5)

            ChromeDivider()

            HStack(spacing: 5) {
                ForEach(Array(WhiteboardColor.palette.enumerated()), id: \.offset) { index, color in
                    swatch(color, index: index)
                }
            }
            .opacity(model.tool.usesColor ? 1 : 0.45)

            ChromeDivider()

            widthMenu.staggered(12)
            backgroundMenu.staggered(13)

            ChromeDivider()

            Button { model.undo(); onChange() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(ChromeIconButtonStyle())
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)
                .help(L10n.t("Undo (⌘Z)", "復原（⌘Z）"))
                .accessibilityLabel(L10n.t("Undo", "復原"))
                .staggered(14)
            Button { model.redo(); onChange() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(ChromeIconButtonStyle())
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
                .help(L10n.t("Redo (⇧⌘Z)", "重做（⇧⌘Z）"))
                .accessibilityLabel(L10n.t("Redo", "重做"))
                .staggered(14)
            Button(action: onInsertScreenshot) { Image(systemName: "camera.viewfinder") }
                .buttonStyle(ChromeIconButtonStyle())
                .help(L10n.t("Insert a screenshot (⌘V pastes a picture or text)", "插入螢幕截圖（⌘V 可貼上圖片或文字）"))
                .accessibilityLabel(L10n.t("Insert Screenshot", "插入螢幕截圖"))
                .staggered(15)
            Button(action: onToggleFullScreen) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(ChromeIconButtonStyle())
                .keyboardShortcut("f", modifiers: [.control, .command])
                .help(L10n.t("Full Screen (⌃⌘F)", "全螢幕（⌃⌘F）"))
                .accessibilityLabel(L10n.t("Full Screen", "全螢幕"))
                .staggered(16)
            Menu {
                Button(action: onExportPDF) {
                    Label(L10n.t("Export All Pages as PDF…", "匯出全部頁面為 PDF…"), systemImage: "doc.richtext")
                }
                Button(action: onExportPNG) {
                    Label(L10n.t("Export This Page as PNG…", "匯出本頁為 PNG…"), systemImage: "photo")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .chromeIconMenu()
            .help(L10n.t("Export", "匯出"))
            .accessibilityLabel(L10n.t("Export", "匯出"))
            .staggered(17)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .chromeSurface(Capsule())
    }

    private func swatch(_ color: WhiteboardColor, index: Int) -> some View {
        let selected = model.color == color && model.tool.usesColor
        return Button {
            model.color = color
            if !model.tool.usesColor { model.tool = .pen }
        } label: {
            Circle()
                .fill(Color(cgColor: color.cgColor))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                .scaleEffect(selected ? 1.08 : 1)
                .animation(.easeOut(duration: 0.15), value: selected)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .staggered(5 + index)
    }

    private var widthMenu: some View {
        Menu {
            ForEach(WhiteboardModel.widths, id: \.self) { width in
                MenuChoice(Self.widthTitle(width), isOn: model.width == width) {
                    model.width = width
                    if !model.tool.usesColor { model.tool = .pen }
                }
            }
        } label: {
            Circle()
                .fill(Color.primary)
                .frame(width: 4 + model.width, height: 4 + model.width)
                .frame(width: 18, height: 18)
        }
        .chromeIconMenu()
        .help(L10n.t("Line width and text size", "線條粗細與文字大小"))
        .accessibilityLabel(L10n.t("Line width", "線條粗細"))
        .accessibilityValue(Self.widthTitle(model.width))
    }

    static func widthTitle(_ width: Double) -> String {
        switch width {
        case ..<3: return L10n.t("Fine", "細")
        case ..<6: return L10n.t("Medium", "中")
        case ..<10: return L10n.t("Bold", "粗")
        default: return L10n.t("Extra Bold", "特粗")
        }
    }

    private var backgroundMenu: some View {
        let current = model.document.currentPage.background
        return Menu {
            ForEach(WhiteboardBackground.allCases, id: \.self) { background in
                MenuChoice(background.title, background.symbol, isOn: background == current) {
                    guard background != model.document.currentPage.background else { return }
                    model.checkpoint()
                    model.document.currentPage.background = background
                    onChange()
                }
            }
        } label: {
            Image(systemName: current.symbol)
        }
        .chromeIconMenu()
        .help(L10n.t("Background", "背景"))
        .accessibilityLabel(L10n.t("Background", "背景"))
        .accessibilityValue(current.title)
    }

    // MARK: Page bar

    private var pageBar: some View {
        let document = model.document
        return HStack(spacing: 4) {
            Button { model.document.go(-1); onChange() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(ChromeIconButtonStyle())
                .disabled(document.currentIndex == 0)
                .help(L10n.t("Previous Page (←)", "上一頁（←）"))
                .accessibilityLabel(L10n.t("Previous Page", "上一頁"))
            Button { showingPages.toggle() } label: {
                Text("\(document.currentIndex + 1) / \(document.pages.count)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.15), value: document.currentIndex)
                    .frame(minWidth: 52, minHeight: TeachLensChrome.iconHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("Show all pages", "顯示所有頁面"))
            .accessibilityLabel(L10n.t("Page \(document.currentIndex + 1) of \(document.pages.count)",
                                       "第 \(document.currentIndex + 1) 頁，共 \(document.pages.count) 頁"))
            .popover(isPresented: $showingPages, arrowEdge: .top) {
                WhiteboardPagesView(model: model, onChange: onChange) { showingPages = false }
            }
            Button { model.document.go(1); onChange() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(ChromeIconButtonStyle())
                .disabled(document.currentIndex >= document.pages.count - 1)
                .help(L10n.t("Next Page (→)", "下一頁（→）"))
                .accessibilityLabel(L10n.t("Next Page", "下一頁"))

            ChromeDivider()

            Button { model.checkpoint(); model.document.addPage(); onChange() } label: { Image(systemName: "plus") }
                .buttonStyle(ChromeIconButtonStyle())
                .help(L10n.t("New Page", "新增頁面"))
                .accessibilityLabel(L10n.t("New Page", "新增頁面"))
            Menu {
                Button {
                    model.checkpoint(); model.document.duplicateCurrentPage(); onChange()
                } label: {
                    Label(L10n.t("Duplicate Page", "複製本頁"), systemImage: "plus.square.on.square")
                }
                Button {
                    model.checkpoint()
                    model.document.currentPage.strokes = []
                    model.document.currentPage.imagePNG = nil
                    onChange()
                } label: {
                    Label(L10n.t("Clear Page", "清除本頁"), systemImage: "xmark.square")
                }
                Button(role: .destructive) {
                    model.checkpoint(); model.document.deleteCurrentPage(); onChange()
                } label: {
                    Label(L10n.t("Delete Page", "刪除本頁"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .chromeIconMenu()
            .help(L10n.t("Page Options", "頁面選項"))
            .accessibilityLabel(L10n.t("Page Options", "頁面選項"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .chromeSurface(Capsule())
    }
}

/// Page thumbnails: click to jump, right-click to move a page.
private struct WhiteboardPagesView: View {
    @ObservedObject var model: WhiteboardModel
    let onChange: () -> Void
    let dismiss: () -> Void
    @State private var thumbnails: [NSImage] = []

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                // Counted from the pages: the popover takes its size before the
                // pictures are ready.
                ForEach(model.document.pages.indices, id: \.self) { index in
                    let current = index == model.document.currentIndex
                    Button {
                        model.document.currentIndex = index
                        onChange()
                        dismiss()
                    } label: {
                        VStack(spacing: 4) {
                            thumbnail(index)
                                .frame(width: 128, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(current ? Color.accentColor : Color.primary.opacity(0.15),
                                                  lineWidth: current ? 2.5 : 1))
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(current ? Color.accentColor : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { move(index, by: -1) } label: {
                            Label(L10n.t("Move Earlier", "往前移"), systemImage: "arrow.left")
                        }
                        .disabled(index == 0)
                        Button { move(index, by: 1) } label: {
                            Label(L10n.t("Move Later", "往後移"), systemImage: "arrow.right")
                        }
                        .disabled(index >= model.document.pages.count - 1)
                    }
                    .accessibilityLabel(L10n.t("Page \(index + 1)", "第 \(index + 1) 頁"))
                }
            }
            .padding(14)
        }
        .frame(width: min(620, CGFloat(model.document.pages.count) * 138 + 18))
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: render)
    }

    @ViewBuilder
    private func thumbnail(_ index: Int) -> some View {
        if thumbnails.indices.contains(index) {
            Image(nsImage: thumbnails[index]).resizable()
        } else {
            Color.white
        }
    }

    private func move(_ index: Int, by delta: Int) {
        model.checkpoint()
        model.document.movePage(from: index, by: delta)
        onChange()
        render()
    }

    /// Small renders of every page, made when the popover opens.
    private func render() {
        thumbnails = model.document.pages.map { page in
            guard let image = WhiteboardRenderer.thumbnail(page) else {
                return NSImage(size: NSSize(width: 256, height: 160))
            }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
    }
}

/// The whiteboard window.
@MainActor
final class WhiteboardController: NSObject, NSWindowDelegate {
    private let store: WhiteboardStore
    private let model: WhiteboardModel
    private var window: NSWindow?
    private var saveTask: Task<Void, Never>?
    /// Encoding a page with a screenshot is megabytes of JSON; do it off the
    /// main thread, one save at a time, so drawing never stutters.
    private let saveQueue = DispatchQueue(label: "io.github.fw1201.teachlens.whiteboard-save", qos: .utility)
    private var terminateObserver: NSObjectProtocol?
    /// Takes a still of the screen students see. Set by AppDelegate.
    var captureScreen: (@MainActor () async throws -> CGImage)?

    /// Screenshots are scaled down to this width before they are stored: twice
    /// the page width is sharp in PDF and PNG exports and keeps saves small.
    static let maxScreenshotWidth = Int(WhiteboardDocument.canvasSize.width * 2)

    init(store: WhiteboardStore = WhiteboardStore()) {
        self.store = store
        self.model = WhiteboardModel(document: store.load())
        super.init()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSynchronously() }
        }
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var pageCount: Int { model.document.pages.count }
    var saveLocation: URL { store.url }

    /// The shortcut hides the whiteboard only when the class can see it.
    /// Behind another window, or on another desktop, it comes to the front.
    @objc func toggle() {
        if let window, window.isVisible, window.isOnActiveSpace, window.isKeyWindow || !Self.isCovered(window) {
            window.orderOut(nil)
            saveNow()
            TeachingState.changed()
        } else {
            show()
        }
    }

    /// Whether an ordinary window lies on part of this one. Panels that float
    /// above everything (the toolbar, captions) don't count.
    private static func isCovered(_ window: NSWindow) -> Bool {
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                               CGWindowID(window.windowNumber)) as? [[String: Any]] ?? []
        let frames = above.compactMap { info -> CGRect? in
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        // Core Graphics counts from the top of the first screen.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = window.frame
        return isCovered(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height), by: frames)
    }

    /// A few points at the edge don't hide anything.
    static func isCovered(_ frame: CGRect, by others: [CGRect]) -> Bool {
        others.contains {
            let overlap = $0.intersection(frame)
            return !overlap.isNull && overlap.width > 40 && overlap.height > 40
        }
    }

    func show() {
        if window == nil {
            let view = WhiteboardView(
                model: model,
                onChange: { [weak self] in self?.scheduleSave() },
                onInsertScreenshot: { [weak self] in self?.insertScreenshot() },
                onExportPDF: { [weak self] in self?.exportPDF() },
                onExportPNG: { [weak self] in self?.exportPNG() },
                onToggleFullScreen: { [weak self] in self?.window?.toggleFullScreen(nil) }
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.t("TeachLens Whiteboard", "TeachLens 白板")
            window.titlebarAppearsTransparent = true
            window.backgroundColor = .underPageBackgroundColor
            window.contentView = FirstClickHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenPrimary]
            _ = window.setFrameAutosaveName("TeachLensWhiteboard")
            window.delegate = self
            if !window.setFrameUsingName("TeachLensWhiteboard") {
                window.center()
            }
            self.window = window
        }
        FocusReturn.keepFocus()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        TeachingState.changed()
        showSharingTipOnce()
    }

    /// The whiteboard is its own window: if the class only sees a shared
    /// window (e.g. the slides), students won't see it. Say so the first time.
    private func showSharingTipOnce() {
        let key = "whiteboardSharingTipShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        GlassToast.shared.show(
            symbol: "rectangle.on.rectangle",
            title: L10n.t("Students see the whiteboard only if you share it", "學生要看到白板，需分享它"),
            message: L10n.t("Share your entire screen, or share the whiteboard window. ⌃⌘F makes it full screen.",
                            "請分享整個螢幕，或在會議軟體改分享白板視窗；⌃⌘F 可切換全螢幕。"),
            duration: 6)
    }

    func windowWillClose(_ notification: Notification) {
        saveNow()
        TeachingState.changed()
    }

    func windowDidMiniaturize(_ notification: Notification) { TeachingState.changed() }
    func windowDidDeminiaturize(_ notification: Notification) { TeachingState.changed() }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        let document = model.document
        let store = self.store
        saveQueue.async { store.save(document) }
    }

    /// At quit, write the latest document and wait for queued saves.
    private func saveSynchronously() {
        saveTask?.cancel()
        let document = model.document
        let store = self.store
        saveQueue.sync { store.save(document) }
    }

    private func insertScreenshot() {
        guard let captureScreen else { return NSSound.beep() }
        // The whiteboard itself must not be in the picture.
        let window = self.window
        window?.orderOut(nil)
        Task { @MainActor [weak self] in
            // Let the windows behind redraw what the whiteboard covered.
            try? await Task.sleep(nanoseconds: 150_000_000)
            let image = try? await captureScreen()
            window?.makeKeyAndOrderFront(nil)
            guard let self else { return }
            if let image, let png = Self.storablePNG(image) {
                self.add { $0.addPicture(png: png) }
                return
            }
            GlassToast.shared.show(
                symbol: "exclamationmark.triangle.fill",
                title: L10n.t("Couldn’t capture the screen", "無法擷取螢幕"),
                message: L10n.t("Allow Screen Recording for TeachLens, then reopen it.",
                                "請允許 TeachLens 的「螢幕錄製」權限，再重新打開。"),
                tint: .orange,
                action: GlassToast.Action(title: L10n.t("Open Settings", "打開設定")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                },
                duration: 8)
        }
    }

    // MARK: Adding pictures and text

    /// Changes the document as one undo step and saves it.
    private func add(_ change: (inout WhiteboardDocument) -> Void) {
        model.checkpoint()
        change(&model.document)
        scheduleSave()
    }

    /// Puts a picture on the page, or on a new one when the page is in use.
    func addPicture(_ image: CGImage) {
        guard let png = Self.storablePNG(image) else { return NSSound.beep() }
        add { $0.addPicture(png: png) }
        if !isVisible { show() }
    }

    func addText(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
        let color = model.color, width = model.width
        var complete = true
        add { complete = $0.addText(text, color: color, width: width) }
        if !isVisible { show() }
        if !complete {
            GlassToast.shared.show(
                symbol: "text.badge.xmark", title: L10n.t("The text was too long", "文字太長"),
                message: L10n.t("Only the first \(WhiteboardDocument.maxTextLines) lines are on the whiteboard.",
                                "白板只放入前 \(WhiteboardDocument.maxTextLines) 行。"),
                tint: .orange, duration: 4)
        }
    }

    /// ⌘V in the whiteboard window. The window's delegate is asked when no
    /// text is being typed.
    @objc func paste(_ sender: Any?) {
        if let image = Self.picture(on: .general) {
            addPicture(image)
        } else if let text = NSPasteboard.general.string(forType: .string) {
            addText(text)
        } else {
            NSSound.beep()
        }
    }

    /// A copied picture, or a copied picture file. Any other copied file only
    /// carries its icon, which nobody wants on the board.
    static func picture(on pasteboard: NSPasteboard) -> CGImage? {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let image: NSImage?
        if let file = files.first {
            guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image) else { return nil }
            image = NSImage(contentsOf: file)
        } else {
            image = NSImage(pasteboard: pasteboard)
        }
        guard let image else { return nil }
        // The sharpest version, not the one that fits the image's size in points.
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        return bitmaps.max { $0.pixelsWide < $1.pixelsWide }?.cgImage
            ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // MARK: Class record

    var document: WhiteboardDocument { model.document }

    /// PNG data for a screenshot, scaled down to `maxScreenshotWidth`.
    static func storablePNG(_ image: CGImage) -> Data? {
        var output = image
        if image.width > maxScreenshotWidth {
            let width = maxScreenshotWidth
            let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
            if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let scaled = context.makeImage() { output = scaled }
            }
        }
        return NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
    }

    /// The save dialog leaves no window with the keyboard, so shortcuts such as
    /// full screen would do nothing until the next click.
    private func takeKeyboardBack() {
        if window?.isVisible == true { window?.makeKeyAndOrderFront(nil) }
    }

    func exportPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = L10n.t("TeachLens Whiteboard.pdf", "TeachLens 白板.pdf")
        defer { takeKeyboardBack() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WhiteboardRenderer.pdfData(model.document).write(to: url)
            ExportFeedback.saved(url)
        } catch {
            ExportFeedback.failed(error)
        }
    }

    func exportPNG() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = L10n.t("TeachLens Whiteboard Page \(model.document.currentIndex + 1).png",
                                            "TeachLens 白板 第\(model.document.currentIndex + 1)頁.png")
        defer { takeKeyboardBack() }
        guard panel.runModal() == .OK, let url = panel.url,
              let data = WhiteboardRenderer.pngData(model.document.currentPage, scale: 2) else { return }
        do {
            try data.write(to: url)
            ExportFeedback.saved(url)
        } catch {
            ExportFeedback.failed(error)
        }
    }
}
