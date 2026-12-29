import AppKit

/// A borderless window that can still become key, so the selection view
/// receives key events (Escape) and the crosshair cursor is shown. Shared by
/// the snip and region-recording selectors.
final class SnipWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Owns temporary crosshair cursor pushes for region selection. The second push
/// happens after app/window activation has had a chance to reset the cursor.
@MainActor
final class CrosshairCursorLease {
    private weak var window: NSWindow?
    private var active = false
    private var pushCount = 0

    init(window: NSWindow) {
        self.window = window
    }

    func activate() {
        active = true
        pushIfActive()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.setIfActive()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            MainActor.assumeIsolated {
                self?.pushIfActive()
            }
        }
    }

    func invalidate() {
        active = false
        while pushCount > 0 {
            NSCursor.pop()
            pushCount -= 1
        }
    }

    private func pushIfActive() {
        guard active, window != nil else { return }
        NSCursor.crosshair.push()
        pushCount += 1
        NSCursor.crosshair.set()
    }

    private func setIfActive() {
        guard active, window != nil else { return }
        NSCursor.crosshair.set()
    }
}

/// Finds the windows a click can pick, for screenshots of a whole window.
enum WindowPicker {
    /// Smaller than this is a palette or a helper, not a window to capture.
    static let minimumSide: CGFloat = 60

    /// Ordinary windows on `display`, front to back, in its top-left points.
    @MainActor
    static func windows(on display: DisplayDescriptor) -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let bounds = CGDisplayBounds(display.id)
        return rects(from: list, displayOrigin: bounds.origin, displaySize: display.frame.size)
    }

    static func rects(from list: [[String: Any]], displayOrigin: CGPoint, displaySize: CGSize) -> [CGRect] {
        list.compactMap { info in
            // Layer 0 holds the apps' own windows; menus, the Dock and floating
            // panels are above it.
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let raw = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return nil }
            let visible = frame.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y)
                .intersection(CGRect(origin: .zero, size: displaySize))
            guard !visible.isNull, visible.width >= minimumSide, visible.height >= minimumSide else { return nil }
            return visible
        }
    }
}

/// A full-screen region selector used by the snip feature. It freezes a capture
/// of the display, dims it, and lets the user drag out a rectangle. On mouse-up
/// it reports the selected rectangle (in top-left view points); Escape cancels.
@MainActor
final class SnipSelectionView: NSView {
    private let image: CGImage
    /// Colour of the selection rectangle border. Defaults to white (snip/record
    /// selectors); the panorama selector uses blue to stay distinct from the
    /// orange screen-recording border.
    private let borderColor: NSColor
    /// Called with the selected rectangle in view points (top-left origin), or
    /// nil if the selection was cancelled or empty.
    var onComplete: ((CGRect?) -> Void)?
    var onDictationRequested: (() -> Void)?
    var dictationEnabled = false
    var dictationBadge: SnipDictationBadge? {
        didSet { needsDisplay = true }
    }

    /// The quicker ways to choose, for screenshots: click a window, Return for
    /// the whole screen, R for the region used last. Off for other selectors.
    struct Shortcuts {
        var windows: [CGRect] = []
        var lastRegion: CGRect?
    }
    var shortcuts: Shortcuts? { didSet { needsDisplay = true } }
    private var hoveredWindow: CGRect?

    private var anchorPoint: CGPoint?
    private var selectionRect: CGRect = .zero
    private var dictationKeyGate = SnipDictationKeyGate()
    private var selectionLocked = false

    init(frame frameRect: CGRect, image: CGImage, borderColor: NSColor = .white) {
        self.image = image
        self.borderColor = borderColor
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        // Show a crosshair (plus-sign) cursor over the whole selection area.
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            NSCursor.crosshair.set()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // Draw the frozen capture (CGImage draws bottom-up, so flip it).
        drawImage(in: context)

        // Dim the whole screen, then re-draw the selected region at full
        // brightness with a bright border, like a region screenshot tool.
        context.setFillColor(NSColor(white: 0, alpha: 0.45).cgColor)
        context.fill(bounds)

        guard selectionRect.width > 0, selectionRect.height > 0 else {
            if let shortcuts { drawShortcuts(shortcuts, in: context) }
            return
        }
        context.saveGState()
        context.clip(to: selectionRect)
        drawImage(in: context)
        context.restoreGState()

        context.setStrokeColor(borderColor.cgColor)
        context.setLineWidth(1)
        context.stroke(selectionRect.insetBy(dx: 0.5, dy: 0.5))

        if let dictationBadge {
            SnipDictationBadgeLayout.draw(dictationBadge, selection: selectionRect, in: bounds)
        }
    }

    /// Before a drag: the window a click would take, and what the keys do.
    private func drawShortcuts(_ shortcuts: Shortcuts, in context: CGContext) {
        if let hoveredWindow {
            context.saveGState()
            context.clip(to: hoveredWindow)
            drawImage(in: context)
            context.restoreGState()
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(3)
            context.stroke(hoveredWindow.insetBy(dx: 1.5, dy: 1.5))
        }
        var hint = L10n.t("Drag a region · Click a window · Return: full screen", "拖曳框選 ・ 點一下選視窗 ・ Return 全螢幕")
        if shortcuts.lastRegion != nil { hint += L10n.t(" · R: last region", " ・ R 上次的範圍") }
        hint += L10n.t(" · Esc: cancel", " ・ Esc 取消")
        let text = NSAttributedString(string: hint, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let pill = CGRect(x: bounds.midX - size.width / 2 - 18, y: bounds.maxY - 96, width: size.width + 36, height: size.height + 18)
        context.setFillColor(NSColor(white: 0.08, alpha: 0.82).cgColor)
        context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        context.fillPath()
        text.draw(at: CGPoint(x: pill.minX + 18, y: pill.minY + 9))
    }

    /// Marks the window under the pointer before it first moves.
    func highlightWindowUnderPointer() {
        guard let window else { return }
        updateHoveredWindow(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoveredWindow(at: convert(event.locationInWindow, from: nil))
    }

    private func updateHoveredWindow(at point: CGPoint) {
        guard let shortcuts, anchorPoint == nil, !selectionLocked else { return }
        let window = shortcuts.windows.first { $0.contains(point) }
        guard window != hoveredWindow else { return }
        hoveredWindow = window
        needsDisplay = true
    }

    private func drawImage(in context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        guard !selectionLocked else { return }
        anchorPoint = convert(event.locationInWindow, from: nil)
        selectionRect = .zero
        dictationKeyGate.beginSelection()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !selectionLocked, let anchor = anchorPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        selectionRect = CGRect(
            x: min(anchor.x, point.x),
            y: min(anchor.y, point.y),
            width: abs(point.x - anchor.x),
            height: abs(point.y - anchor.y)
        )
        dictationKeyGate.noteDrag()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !selectionLocked else { return }
        let rect = selectionRect
        anchorPoint = nil
        dictationKeyGate.endDrag()
        if rect.width >= 3, rect.height >= 3 {
            onComplete?(rect)
        } else {
            // A click takes the window under the pointer; elsewhere it cancels.
            let point = convert(event.locationInWindow, from: nil)
            onComplete?(shortcuts?.windows.first { $0.contains(point) })
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape cancels.
            onComplete?(nil)
        } else if shortcuts != nil, anchorPoint == nil, !selectionLocked, event.keyCode == 36 || event.keyCode == 76 {
            onComplete?(bounds)
        } else if let last = shortcuts?.lastRegion, anchorPoint == nil, !selectionLocked, event.keyCode == 15 {
            onComplete?(last)
        } else if dictationKeyGate.shouldStart(
            keyCode: event.keyCode,
            isRepeat: event.isARepeat,
            isEnabled: dictationEnabled,
            isClipboardSnip: true
        ) {
            onDictationRequested?()
        }
    }

    func lockSelectionForDictationFinalization() {
        selectionLocked = true
        anchorPoint = nil
        dictationKeyGate.endDrag()
        needsDisplay = true
    }

    /// Renders the selector with a fixed selection rectangle into a bitmap so
    /// tests can inspect the border colour without synthesizing mouse events.
    func renderForTesting(selection: CGRect) -> NSBitmapImageRep? {
        selectionRect = selection
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}

/// What to do with a selected region: copy the image, save it to a file, or
/// recognize its text and copy that to the clipboard (OCR).
enum SnipAction {
    case copyImage
    case saveImage
    case recognizeText
}

/// Drives the region snip: captures the active display, shows the selection
/// overlay, and copies or saves the chosen region when the drag is released.
@MainActor
final class SnipController {
    private let captureService: ScreenCaptureService
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore

    /// The region chosen last on each display, for the R key.
    private var lastRegions: [CGDirectDisplayID: CGRect] = [:]
    private var window: NSWindow?
    private var capturedFrame: CapturedFrame?
    private var action: SnipAction = .copyImage
    private var onFinished: (() -> Void)?
    private var cursorLease: CrosshairCursorLease?
    private weak var selectionView: SnipSelectionView?
    private var dictationSession: SnipDictationSession?
    private var pendingDictationImage: CGImage?
    private var errorDismissTask: Task<Void, Never>?
    private var dictationGeneration = 0

    init(
        captureService: ScreenCaptureService,
        displayManager: DisplayManager,
        permissionService: PermissionService,
        settingsStore: SettingsStore
    ) {
        self.captureService = captureService
        self.displayManager = displayManager
        self.permissionService = permissionService
        self.settingsStore = settingsStore
    }

    /// Begins a region selection. `action` chooses what to do with the selected
    /// region: copy the image, save it to a file, or OCR it to the clipboard.
    /// `onFinished` is always called once, when the selection completes or is
    /// cancelled.
    func begin(action: SnipAction, onFinished: @escaping () -> Void) {
        self.action = action
        self.onFinished = onFinished
        dictationSession?.cancel()
        dictationSession = nil
        pendingDictationImage = nil
        errorDismissTask?.cancel()
        errorDismissTask = nil
        dictationGeneration += 1

        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            finish()
            return
        }
        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            finish()
            return
        }

        Task { @MainActor in
            do {
                let windows = WindowPicker.windows(on: display)
                let frame = try await captureService.captureDisplay(display, showing: .screenshot)
                self.show(frame: frame, windows: windows)
            } catch {
                GlassToast.shared.show(symbol: "exclamationmark.triangle.fill",
                                       title: L10n.t("The screen could not be captured.", "無法擷取這個螢幕。"), tint: .orange)
                self.finish()
            }
        }
    }

    private func show(frame: CapturedFrame, windows: [CGRect]) {
        capturedFrame = frame

        let window = SnipWindow(
            contentRect: frame.display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false

        let view = SnipSelectionView(
            frame: CGRect(origin: .zero, size: frame.display.frame.size),
            image: frame.image
        )
        view.shortcuts = SnipSelectionView.Shortcuts(windows: windows, lastRegion: lastRegions[frame.display.id])
        if case .copyImage = action {
            view.dictationEnabled = settingsStore.load().snipDictationEnabled
        }
        view.onDictationRequested = { [weak self] in
            self?.startDictation()
        }
        view.onComplete = { [weak self] rect in
            self?.handleSelection(rect)
        }
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        FocusReturn.takeFocus()
        window.makeFirstResponder(view)
        EscapeKey.shared.cover(window) { [weak view] in view?.onComplete?(nil) }
        view.highlightWindowUnderPointer()
        let cursorLease = CrosshairCursorLease(window: window)
        cursorLease.activate()
        self.cursorLease = cursorLease
        self.selectionView = view
        self.window = window
    }

    private func handleSelection(_ rect: CGRect?) {
        let frame = capturedFrame

        guard let rect, let frame else {
            cancelDictation()
            closeWindow()
            finish()
            return
        }

        let scale = frame.display.scaleFactor
        if rect.size != frame.display.frame.size { lastRegions[frame.display.id] = rect }
        let pixelRect = CGRect(
            x: rect.minX * scale,
            y: rect.minY * scale,
            width: rect.width * scale,
            height: rect.height * scale
        ).integral

        guard let cropped = frame.image.cropping(to: pixelRect) else {
            cancelDictation()
            closeWindow()
            finish()
            return
        }

        switch action {
        case .saveImage:
            closeWindow()
            CaptureResults.shared.save(cropped, scale: scale)
        case .copyImage:
            if let dictationSession {
                pendingDictationImage = cropped
                selectionView?.lockSelectionForDictationFinalization()
                dictationSession.stopAndFinalize { [weak self] result in
                    self?.completeDictation(result)
                }
                return
            }
            closeWindow()
            CaptureResults.shared.copy(cropped, scale: scale)
        case .recognizeText:
            closeWindow()
            CaptureResults.shared.recognizeText(in: cropped)
        }
        finish()
    }

    private func startDictation() {
        guard dictationSession == nil else { return }
        let session = SnipDictationSession(permissionService: permissionService)
        session.onBadgeChange = { [weak self] badge in
            self?.selectionView?.dictationBadge = badge
        }
        dictationSession = session
        session.start(deviceID: settingsStore.load().microphoneDeviceID)
    }

    private func completeDictation(_ result: Result<String, SnipDictationFailure>) {
        guard let image = pendingDictationImage else { return }
        switch result {
        case .success(let transcript):
            let normalized = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            pendingDictationImage = nil
            let scale = capturedFrame?.display.scaleFactor ?? 1
            closeWindow()
            CaptureResults.shared.copy(image, scale: scale, transcript: normalized)
            finish()
        case .failure(let failure):
            selectionView?.dictationBadge = .error(failure.message)
            let generation = dictationGeneration
            errorDismissTask?.cancel()
            errorDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.dictationGeneration == generation else { return }
                self.pendingDictationImage = nil
                self.closeWindow()
                self.finish()
            }
        }
    }

    private func cancelDictation() {
        dictationGeneration += 1
        errorDismissTask?.cancel()
        errorDismissTask = nil
        pendingDictationImage = nil
        dictationSession?.cancel()
        dictationSession = nil
    }

    private func closeWindow() {
        cursorLease?.invalidate()
        cursorLease = nil
        if let window {
            EscapeKey.shared.uncover(window)
            FocusReturn.giveBack()
        }
        window?.orderOut(nil)
        window = nil
        selectionView = nil
    }

    private func finish() {
        errorDismissTask?.cancel()
        errorDismissTask = nil
        dictationSession?.cancel()
        dictationSession = nil
        pendingDictationImage = nil
        capturedFrame = nil
        let callback = onFinished
        onFinished = nil
        callback?()
    }
}
