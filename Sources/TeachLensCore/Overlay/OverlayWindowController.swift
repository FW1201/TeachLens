import AppKit

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class OverlayWindowController {
    private let settingsStore: SettingsStore
    private let permissionService: PermissionService
    private var window: NSWindow?
    private weak var canvasView: ZoomCanvasView?
    private var viewportController: ZoomViewportController?
    private weak var annotationController: AnnotationController?
    private var commandSink: ((AppCommand) -> Void)?
    private lazy var palette = makePalette()
    private var zoomTimer: Timer?
    private var zoomAnimationCompletion: (() -> Void)?

    /// Fast enough for 120 Hz displays; redraws merge into one per refresh.
    private static let zoomFrameInterval: TimeInterval = 1.0 / 120.0

    init(
        settingsStore: SettingsStore,
        permissionService: PermissionService
    ) {
        self.settingsStore = settingsStore
        self.permissionService = permissionService
    }

    func show(
        frame capturedFrame: CapturedFrame,
        viewportController: ZoomViewportController,
        annotationController: AnnotationController,
        smoothImage: Bool,
        commandSink: @escaping (AppCommand) -> Void
    ) {
        close()

        let window = OverlayWindow(
            contentRect: capturedFrame.display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = .black
        window.isOpaque = true
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        // Students must see the zoom in a recording and in a shared screen. Live
        // zoom leaves this window out of its own capture (LiveCaptureSession).
        window.sharingType = .readOnly

        let canvasView = ZoomCanvasView(
            frame: CGRect(origin: .zero, size: capturedFrame.display.frame.size),
            capturedFrame: capturedFrame,
            viewportController: viewportController,
            annotationController: annotationController,
            smoothImage: smoothImage,
            settingsStore: settingsStore,
            permissionService: permissionService,
            commandSink: commandSink
        )
        window.contentView = canvasView.makeContainer()
        window.makeKeyAndOrderFront(nil)
        // Activate the app so NSCursor.hide() takes effect immediately; as a
        // menu-bar accessory the app is otherwise inactive and the hidden cursor
        // would stay visible until the first click or mouse move.
        FocusReturn.takeFocus()
        window.makeFirstResponder(canvasView)
        EscapeKey.shared.cover(window) { [weak canvasView] in canvasView?.escape() }
        self.canvasView = canvasView
        self.window = window
        self.viewportController = viewportController
        self.annotationController = annotationController
        self.commandSink = commandSink
        canvasView.onToolsChange = { [weak self] in self?.refreshPalette() }
    }

    // MARK: Pen palette

    private func makePalette() -> PenPalette {
        let palette = PenPalette()
        palette.onPointerInside = { [weak self] in self?.canvasView?.pointerOnPalette = $0 }
        palette.onAction = { [weak self] in self?.run($0) }
        return palette
    }

    /// Shows the palette while drawing or typing, with the current pen.
    func refreshPalette() {
        guard PenPalette.isEnabled, let window, let canvasView, let annotationController, canvasView.wantsPalette else {
            palette.hide()
            return
        }
        palette.show(on: window.frame,
                     tool: canvasView.interactionMode == .typing ? .text : annotationController.currentTool,
                     color: annotationController.currentStyle.color, width: annotationController.currentStyle.rootWidth,
                     stroking: canvasView.isStroking)
    }

    private func run(_ action: PenPalette.Action) {
        guard let canvasView, let commandSink else { return }
        switch action {
        case .tool(.text):
            if canvasView.interactionMode != .typing { commandSink(.toggleTyping(rightAligned: false)) }
        case .tool(let tool):
            canvasView.startDrawing()
            commandSink(.setTool(tool))
        case .laser: break
        case .color(let color): commandSink(.setColor(color))
        case .width(let width): commandSink(.setPenWidth(width))
        case .undo: commandSink(.undo)
        case .clear: commandSink(.clear)
        case .leave: canvasView.stepBack()
        }
        requestRedraw()
    }

    func runZoomAnimation(completion: (() -> Void)? = nil) {
        zoomTimer?.invalidate()
        zoomTimer = nil
        zoomAnimationCompletion = nil
        requestRedraw()

        guard let viewportController, viewportController.isAnimatingZoom else {
            completion?()
            return
        }

        zoomAnimationCompletion = completion
        let timer = Timer(timeInterval: Self.zoomFrameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleZoomTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        zoomTimer = timer
    }

    private func handleZoomTick() {
        guard let viewportController else {
            zoomTimer?.invalidate()
            zoomTimer = nil
            zoomAnimationCompletion = nil
            return
        }

        let continuing = viewportController.advanceZoomAnimation()
        canvasView?.needsDisplay = true
        if !continuing {
            zoomTimer?.invalidate()
            zoomTimer = nil
            let completion = zoomAnimationCompletion
            zoomAnimationCompletion = nil
            completion?()
        }
    }

    func updateInteractionMode(_ mode: AppMode) {
        canvasView?.interactionMode = mode
        requestRedraw()
    }

    /// Pushes a freshly captured live frame to the canvas during live zoom.
    func updateLiveFrame(_ frame: LiveFrame) {
        canvasView?.updateLiveFrame(frame)
    }

    /// Toggles drawing mode on the overlay (used by the draw hotkey while live
    /// zoomed): arms drawing if idle, or leaves it if already drawing.
    func toggleDrawingMode() {
        canvasView?.toggleDrawingMode()
    }

    /// Begins a region snip on the current viewport (used when the snip hotkey is
    /// pressed while already zoomed). `onFinished` is called when it ends.
    func beginRegionSnip(action: SnipAction, onFinished: @escaping () -> Void) {
        guard let canvasView else {
            onFinished()
            return
        }
        canvasView.beginRegionSnip(action: action, onFinished: onFinished)
    }

    /// The overlay's window number, so live zoom can check that its capture
    /// leaves the overlay out.
    var overlayWindowNumber: Int? { window?.windowNumber }

    func requestRedraw() {
        canvasView?.needsDisplay = true
    }

    func prepareForPresentedWindow() {
        guard let window else { return }
        EscapeKey.shared.uncover(window)
        canvasView?.onToolsChange = nil
        palette.hide()
        canvasView?.prepareForClose()
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
    }

    func close() {
        zoomTimer?.invalidate()
        zoomTimer = nil
        zoomAnimationCompletion = nil

        guard let window else { return }

        EscapeKey.shared.uncover(window)
        canvasView?.onToolsChange = nil
        palette.hide()
        canvasView?.prepareForClose()
        window.orderOut(nil)
        canvasView = nil
        viewportController = nil
        commandSink = nil
        self.window = nil
        FocusReturn.giveBack()

        // Defer the final close so the window and its content view are not
        // deallocated while still unwinding the key event that triggered exit.
        DispatchQueue.main.async {
            window.close()
        }
    }
}