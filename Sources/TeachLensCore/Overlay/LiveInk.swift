import AppKit

/// Pen and laser pointer on the screen while it keeps moving, for circling
/// something in a video that plays on.
///
/// A clear window lies over the screen. With a pen it takes the mouse; with the
/// laser every click and key goes to the app beneath, so the video can be
/// paused while pointing at it. Students see the drawing, and it is in
/// recordings; the tool strip is for the teacher only.
@MainActor
final class LiveInk {
    static let laserKey = "liveInkLaser"
    private static let tipKey = "liveInkTipShown"

    /// For the menu's check mark and the toolbar.
    private(set) static var isShowing = false

    private let settingsStore: SettingsStore
    private let annotations = AnnotationController()
    private let palette = PenPalette(isLive: true)
    private var panel: LiveInkPanel?
    private var view: LiveInkView?
    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        palette.onPointerInside = { [weak self] in self?.view?.pointerIsAway = $0 }
        palette.onAction = { [weak self] in self?.run($0) }
    }

    var isOn: Bool { panel != nil }

    func toggle() {
        isOn ? stop() : start()
    }

    /// Covers the screen the pointer is on, like the ordinary pen.
    func start() {
        guard panel == nil,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        annotations.takeUpPen(settingsStore.load())
        let panel = Self.makePanel(frame: screen.frame)
        let view = LiveInkView(frame: CGRect(origin: .zero, size: screen.frame.size), annotations: annotations)
        view.onChange = { [weak self] in self?.refreshPalette() }
        view.onCommand = { [weak self] in self?.perform($0) }
        view.onLaser = { [weak self] in self?.setLaser(true) }
        view.onLeave = { [weak self] in self?.stop() }
        panel.contentView = view.makeContainer()
        self.panel = panel
        self.view = view
        Self.isShowing = true
        panel.orderFrontRegardless()
        setLaser(UserDefaults.standard.bool(forKey: Self.laserKey))
        // Another arrangement of displays: the window may lie anywhere now.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        TeachingState.changed()
        showTipOnce()
    }

    func stop() {
        guard let panel else { return }
        rememberPen()
        stopFollowingPointer()
        EscapeKey.shared.release(self)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        palette.hide()
        view?.prepareForClose()
        panel.orderOut(nil)
        self.panel = nil
        view = nil
        annotations.reset()
        Self.isShowing = false
        TeachingState.changed()
    }

    /// Keeps the pen for the next drawing, here or on a frozen screen.
    func rememberPen() {
        if isOn { annotations.putDownPen(settingsStore) }
    }

    /// Keys are about to be typed for the teacher; they belong to the app beneath.
    func releaseKeyboard() {
        if isOn { setLaser(true) }
    }

    static func makePanel(frame: CGRect) -> LiveInkPanel {
        let panel = LiveInkPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Beneath the floating toolbar, so its buttons stay within reach.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        // Students must see the drawing in a recording and in a shared screen.
        panel.sharingType = .readOnly
        CaptureContent.drawing.mark(panel)
        panel.setFrame(frame, display: false)
        return panel
    }

    // MARK: Pen or laser

    private func setLaser(_ laser: Bool) {
        guard let panel, let view else { return }
        UserDefaults.standard.set(laser, forKey: Self.laserKey)
        view.usesLaser = laser
        panel.takesInput = !laser
        if laser {
            followPointer()
            // The keyboard belongs to the app beneath, all but this one key.
            EscapeKey.shared.take(for: self) { [weak self] in self?.stop() }
            // Hands the keyboard back to the app beneath.
            if panel.isKeyWindow {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
        } else {
            stopFollowingPointer()
            EscapeKey.shared.release(self)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
        refreshPalette()
    }

    /// The laser's window gets no mouse events, so it listens for them. macOS
    /// needs no permission for that; keys are never among them.
    private func followPointer() {
        guard monitors.isEmpty else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.view?.laserFollowsPointer() }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.view?.laserFollowsPointer() }
            return event
        }) { monitors.append(monitor) }
        view?.laserFollowsPointer()
    }

    private func stopFollowingPointer() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func refreshPalette() {
        guard let panel, let view else { return }
        palette.show(on: panel.frame, tool: annotations.currentTool, color: annotations.currentStyle.color,
                     width: annotations.currentStyle.rootWidth, laser: view.usesLaser, stroking: view.isStroking)
    }

    private func run(_ action: PenPalette.Action) {
        switch action {
        case .laser: setLaser(true)
        case .tool(let tool):
            setLaser(false)
            perform(.setTool(tool))
        case .color(let color):
            setLaser(false)
            perform(.setColor(color))
        case .width(let width):
            setLaser(false)
            perform(.setPenWidth(width))
        case .undo: perform(.undo)
        case .clear: perform(.clear)
        case .leave: stop()
        }
    }

    private func perform(_ command: AppCommand) {
        annotations.apply(command)
        view?.needsDisplay = true
        refreshPalette()
    }

    private func showTipOnce() {
        guard !UserDefaults.standard.bool(forKey: Self.tipKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.tipKey)
        GlassToast.shared.show(
            symbol: "scribble.variable", title: L10n.t("The screen keeps moving while you draw", "畫圖時，畫面會繼續動"),
            message: L10n.t("With the laser pointer you can still click the screen. Esc or ✕ leaves.",
                            "選「雷射筆」時可以照常點按畫面。按 Esc 或 ✕ 離開。"),
            duration: 7)
    }
}

/// Takes the mouse and the keyboard only while a pen is in use, and never
/// brings TeachLens itself to the front.
final class LiveInkPanel: NSPanel {
    var takesInput = false {
        didSet {
            // Set explicitly, macOS also delivers clicks on fully clear parts.
            ignoresMouseEvents = !takesInput
        }
    }
    override var canBecomeKey: Bool { takesInput }
    override var canBecomeMain: Bool { false }
}

/// The drawing on the live screen: ink and pen dot are layers (`ZoomSceneView`
/// without a picture), the laser is drawn here.
@MainActor
final class LiveInkView: NSView {
    let scene: ZoomSceneView
    private let annotations: AnnotationController
    private(set) var laser = LaserTrail()
    private var laserLink: CADisplayLink?
    private var pointer: CGPoint?
    private var strokeTool: AnnotationTool?
    private var scrollStepper = ScrollStepper()

    /// The strip should show something else.
    var onChange: (() -> Void)?
    var onCommand: ((AppCommand) -> Void)?
    var onLaser: (() -> Void)?
    var onLeave: (() -> Void)?

    var usesLaser = false {
        didSet {
            guard usesLaser != oldValue else { return }
            endStroke()
            laser.clear()
            stopLaserLink()
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    /// On the tool strip the ordinary pointer is enough.
    var pointerIsAway = false { didSet { if pointerIsAway != oldValue { needsDisplay = true } } }

    var isStroking: Bool { strokeTool != nil }

    init(frame: CGRect, annotations: AnnotationController) {
        self.annotations = annotations
        scene = ZoomSceneView(frame: frame, smoothImage: true)
        super.init(frame: frame)
        // 1.5 points on screen, as on a frozen screen.
        annotations.pointSpacing = 1.5
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The ink layers need an unflipped parent, so they lie beneath this view.
    func makeContainer() -> NSView {
        let container = NSView(frame: frame)
        container.wantsLayer = true
        for view: NSView in [scene, self] as [NSView] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        return container
    }

    func prepareForClose() {
        endStroke()
        stopLaserLink()
        laser.clear()
    }

    override func draw(_ dirtyRect: NSRect) {
        updateScene()
        guard !laser.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        laser.draw(in: context, now: ProcessInfo.processInfo.systemUptime)
    }

    func updateScene() {
        var content = ZoomSceneView.Scene(source: bounds, annotations: annotations.visibleAnnotations)
        // Barely there: macOS sends clicks on a fully clear window to the app beneath.
        content.blank = usesLaser ? .clear : NSColor.black.withAlphaComponent(0.005)
        let drawsShape = strokeTool.map { $0 != .pen && $0 != .highlighter } ?? false
        if !usesLaser, !pointerIsAway, !drawsShape, let pointer {
            content.pen = (center: pointer, width: annotations.currentStyle.rootWidth, color: annotations.currentStyle.color.nsColor)
        }
        scene.update(content)
    }

    // MARK: Pen

    override func resetCursorRects() {
        if !usesLaser { addCursorRect(bounds, cursor: .crosshair) }
    }

    private func follow(_ event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) {
        pointer = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        // The toolbar or a screenshot may have had the keyboard meanwhile.
        if window?.isKeyWindow == false { window?.makeKey() }
        follow(event)
        guard !usesLaser, let pointer else { return }
        let tool = ZoomCanvasView.gestureTool(for: event) ?? annotations.currentTool
        annotations.begin(at: pointer, tool: tool)
        strokeTool = tool
        NSEvent.isMouseCoalescingEnabled = false
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        follow(event)
        if isStroking, let pointer { annotations.update(at: pointer) }
    }

    override func mouseUp(with event: NSEvent) {
        follow(event)
        endStroke()
    }

    private func endStroke() {
        guard isStroking else { return }
        if let pointer { annotations.end(at: pointer) }
        strokeTool = nil
        NSEvent.isMouseCoalescingEnabled = true
        needsDisplay = true
        onChange?()
    }

    /// Puts the pen down, as on a frozen screen; the drawing stays.
    override func rightMouseDown(with event: NSEvent) {
        if !isStroking { onLaser?() }
    }

    override func scrollWheel(with event: NSEvent) {
        let steps = scrollStepper.steps(for: event)
        for _ in 0..<abs(steps) { onCommand?(steps > 0 ? .increasePenWidth : .decreasePenWidth) }
    }

    /// ⌘Z belongs to the drawing, ahead of the Edit menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, event.keyCode == 6,
              event.modifierFlags.intersection([.command, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        onCommand?(.undo)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if event.keyCode == 53 {
            onLeave?()
        } else if event.keyCode == 6, flags.contains(.control) || flags.contains(.command) {
            onCommand?(.undo)
        } else if flags.isDisjoint(with: [.command, .control, .option]), let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "d" {
                onLaser?()
            } else if let command = AppCommand.drawingKey(key, shift: flags.contains(.shift)) {
                onCommand?(command)
            }
        }
        // Other keys do nothing, without a beep in the middle of a class.
    }

    // MARK: Laser

    func laserFollowsPointer() {
        guard usesLaser, let window else { return }
        moveLaser(to: convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil),
                  now: ProcessInfo.processInfo.systemUptime)
        startLaserLink()
    }

    func moveLaser(to point: CGPoint, now: TimeInterval) {
        if !bounds.contains(point) {
            // On another screen the dot goes out.
            laser.isHeld = false
        } else if laser.isHeld {
            laser.add(point, now: now)
        } else {
            laser.begin(at: point, now: now)
        }
    }

    private func startLaserLink() {
        guard laserLink == nil, !laser.isEmpty else { return }
        let link = displayLink(target: self, selector: #selector(laserTick(_:)))
        link.add(to: .main, forMode: .common)
        laserLink = link
    }

    /// The display link keeps its target alive, so it must not outlive the window.
    private func stopLaserLink() {
        laserLink?.invalidate()
        laserLink = nil
    }

    @objc private func laserTick(_ link: CADisplayLink) {
        let before = laser.rect
        laser.fade(now: ProcessInfo.processInfo.systemUptime)
        let changed = before.union(laser.rect)
        if !changed.isNull { setNeedsDisplay(changed.insetBy(dx: -2, dy: -2)) }
        if laser.isEmpty || laser.isResting { stopLaserLink() }
    }
}
