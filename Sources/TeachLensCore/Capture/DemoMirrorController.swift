import AppKit
@preconcurrency import ScreenCaptureKit

/// Draws a bright green border around the source window being mirrored, on
/// the source display, matching Windows ZoomIt's DemoMirror border color. It
/// lives in a click-through, non-shareable window so it never appears in the
/// mirrored content itself.
@MainActor
private final class DemoMirrorBorderView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lineWidth: CGFloat = 4
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        context.setStrokeColor(NSColor(red: 0, green: 1, blue: 0, alpha: 1).cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(rect)
    }
}

/// A flipped container so a border view lines up with the top-left origin
/// rectangle it is given.
@MainActor
private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

/// Displays the live mirrored image. Each frame goes to the screen as it is,
/// without a copy.
@MainActor
private final class DemoMirrorImageView: NSView {
    private let picture = CALayer()
    /// The frame on screen, kept until the next one replaces it.
    private var frameOnScreen: LiveFrame?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        picture.contentsGravity = .resize
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        picture.frame = bounds
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        picture.frame = bounds
    }

    func show(_ frame: LiveFrame) {
        guard let surface = CVPixelBufferGetIOSurface(frame.pixelBuffer)?.takeUnretainedValue() else { return }
        picture.contents = surface
        frameOnScreen = frame
    }
}

/// Forwards ScreenCaptureKit frames from the mirrored source to the main actor.
private final class DemoMirrorStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let frameHandler: @MainActor (LiveFrame) -> Void

    init(frameHandler: @escaping @MainActor (LiveFrame) -> Void) {
        self.frameHandler = frameHandler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let frame = LiveFrame(pixelBuffer: pixelBuffer)
        let handler = frameHandler
        Task { @MainActor in
            handler(frame)
        }
    }
}

/// Drives DemoMirror: mirrors the entire screen, a selected region, or the
/// window under the cursor (including the mouse pointer) onto a second
/// display, matching Windows ZoomIt's DemoMirror feature (Ctrl+9, Shift for a
/// region, Option for a window). Lets a presenter show a demo app on the
/// presentation display, on top of a slide show, without leaving the current
/// view. Enter the hotkey again (any of the three variants) to stop.
@MainActor
final class DemoMirrorController {
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore

    /// True once mirroring is on screen (streaming to the target display).
    private(set) var isActive = false
    /// True while a region drag-selection is in progress (before mirroring
    /// actually starts), so a second hotkey press cancels it.
    private var isSelecting = false
    /// Counts the starts and stops. A start that finds another number after
    /// waiting for macOS was stopped meanwhile and must show nothing.
    private var attempt = 0

    private var stream: SCStream?
    private var streamStop: StreamStopObserver?
    private var streamOutput: DemoMirrorStreamOutput?
    private var teacherWindows: TeacherWindowFilter? { didSet { if teacherWindows !== oldValue { oldValue?.stop() } } }
    private let sampleQueue = DispatchQueue(label: "com.teachlens.demomirror")

    private var backdropWindow: NSWindow?
    private var mirrorWindow: NSWindow?
    private var mirrorImageView: DemoMirrorImageView?
    private var borderWindow: NSWindow?
    private var selectionWindow: NSWindow?
    private var cursorLease: CrosshairCursorLease?

    private var sourceDisplay: DisplayDescriptor?
    private var targetDisplay: DisplayDescriptor?
    /// The window being mirrored, if any (nil for screen/region mirroring).
    private var trackedWindowID: CGWindowID?
    /// Re-checks a tracked window's position/existence periodically, matching
    /// Windows ZoomIt's window-tracking + topmost-reclaim timer.
    private var trackingTimer: Timer?
    /// Watches for displays being connected/disconnected so mirroring can stop
    /// if the target display goes away.
    private var screenParametersObserver: NSObjectProtocol?

    init(
        displayManager: DisplayManager,
        permissionService: PermissionService,
        settingsStore: SettingsStore
    ) {
        self.displayManager = displayManager
        self.permissionService = permissionService
        self.settingsStore = settingsStore
    }

    /// Toggles DemoMirror. If mirroring is active, or a region selection is in
    /// progress, any of the three hotkey variants stops it (matching "enter the
    /// hotkey again to stop mirroring"). Otherwise begins mirroring per `scope`.
    func toggle(scope: DemoMirrorScope) {
        if isActive || isSelecting {
            stop()
            return
        }

        guard ScreenRecordingPrompt.ensureGranted(permissionService) else { return }

        let displays = displayManager.displays()
        guard let source = displayManager.activeDisplay() else {
            NSSound.beep()
            return
        }
        guard let target = displays.first(where: { $0.id != source.id }) else {
            GlassToast.shared.show(symbol: "rectangle.on.rectangle.slash",
                                   title: L10n.t("Connect a second display first", "請先接上第二個螢幕"),
                                   message: L10n.t("Mirroring shows this screen on another one.", "鏡像會把這個螢幕顯示到另一個螢幕。"),
                                   tint: .orange, duration: 4)
            return
        }

        sourceDisplay = source
        targetDisplay = target
        // Until the picture is there, the shortcut cancels.
        isSelecting = true

        switch scope {
        case .screen:
            Task { [attempt] in await beginMirroring(source: source, target: target, region: nil, window: nil, attempt: attempt) }
        case .region:
            beginRegionSelection(source: source, target: target)
        case .window:
            Task { [attempt] in await beginWindowSelection(source: source, target: target, attempt: attempt) }
        }
    }

    func stop() {
        attempt += 1
        isSelecting = false
        isActive = false
        trackingTimer?.invalidate()
        trackingTimer = nil
        trackedWindowID = nil
        sourceDisplay = nil
        targetDisplay = nil

        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }

        cursorLease?.invalidate()
        cursorLease = nil
        if let selectionWindow {
            EscapeKey.shared.uncover(selectionWindow)
            selectionWindow.orderOut(nil)
            FocusReturn.giveBack()
        }
        selectionWindow = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        mirrorWindow?.orderOut(nil)
        mirrorWindow = nil
        mirrorImageView = nil
        backdropWindow?.orderOut(nil)
        backdropWindow = nil

        teacherWindows = nil
        let activeStream = stream
        stream = nil
        streamStop = nil
        streamOutput = nil
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
    }

    // MARK: - Region selection (Shift variant)

    private func beginRegionSelection(source: DisplayDescriptor, target: DisplayDescriptor) {
        let attempt = attempt
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let scDisplay = content.displays.first(where: { $0.displayID == source.id }) else {
                if attempt == self.attempt { fail() }
                return
            }
            let filter = CaptureFilter.withoutOverlays(content, display: scDisplay)
            let configuration = SCStreamConfiguration()
            let scale = source.scaleFactor
            configuration.width = Int(source.frame.width * scale)
            configuration.height = Int(source.frame.height * scale)
            configuration.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else {
                if attempt == self.attempt { fail() }
                return
            }
            guard attempt == self.attempt else { return }
            showRegionSelector(image: image, source: source, target: target)
        }
    }

    private func showRegionSelector(image: CGImage, source: DisplayDescriptor, target: DisplayDescriptor) {
        let window = SnipWindow(
            contentRect: source.frame,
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
            frame: CGRect(origin: .zero, size: source.frame.size),
            image: image,
            borderColor: NSColor(red: 0, green: 1, blue: 0, alpha: 1)
        )
        view.onComplete = { [weak self] rect in
            self?.finishRegionSelection(rect, source: source, target: target)
        }
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        FocusReturn.takeFocus()
        window.makeFirstResponder(view)
        EscapeKey.shared.cover(window) { [weak view] in view?.onComplete?(nil) }
        let lease = CrosshairCursorLease(window: window)
        lease.activate()
        cursorLease = lease
        selectionWindow = window
    }

    private func finishRegionSelection(_ rect: CGRect?, source: DisplayDescriptor, target: DisplayDescriptor) {
        cursorLease?.invalidate()
        cursorLease = nil
        if let selectionWindow { EscapeKey.shared.uncover(selectionWindow) }
        selectionWindow?.orderOut(nil)
        selectionWindow = nil
        FocusReturn.giveBack()

        guard let rect else { return stop() }
        Task { [attempt] in await beginMirroring(source: source, target: target, region: rect, window: nil, attempt: attempt) }
    }

    // MARK: - Window selection (Option variant)

    private func beginWindowSelection(source: DisplayDescriptor, target: DisplayDescriptor, attempt: Int) async {
        let window = await windowUnderCursor()
        guard attempt == self.attempt else { return }
        guard let window else {
            NSSound.beep()
            stop()
            return
        }
        trackedWindowID = window.windowID
        await beginMirroring(source: source, target: target, region: nil, window: window, attempt: attempt)
    }

    /// Finds the frontmost on-screen window (excluding TeachLens's own windows and
    /// the desktop) under the current mouse location.
    private func windowUnderCursor() async -> SCWindow? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return nil
        }
        let cursor = Self.quartzGlobalPoint(fromAppKitGlobal: NSEvent.mouseLocation)
        let ownProcessID = ProcessInfo.processInfo.processIdentifier
        return content.windows.first { window in
            // macOS lists the pointer, the Dock and the menu bar as windows too.
            window.windowLayer >= 0 && window.windowLayer < Int(CGWindowLevelForKey(.dockWindow)) &&
                window.owningApplication?.processID != ownProcessID &&
                window.frame.width > 20 && window.frame.height > 20 &&
                window.frame.contains(cursor)
        }
    }

    private func showWindowBorder(source: DisplayDescriptor, localRect: CGRect) {
        let window = NSWindow(
            contentRect: source.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        TeacherWindows.register(window)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false

        let container = FlippedContainerView(frame: CGRect(origin: .zero, size: source.frame.size))
        container.addSubview(DemoMirrorBorderView(frame: localRect))
        window.contentView = container
        window.orderFrontRegardless()
        borderWindow = window
    }

    // MARK: - Mirroring

    private func beginMirroring(source: DisplayDescriptor, target: DisplayDescriptor, region: CGRect?, window: SCWindow?,
                                attempt: Int) async {
        let content = try? await CaptureFilter.everyWindow()
        guard attempt == self.attempt else { return }
        guard let content, let scDisplay = content.displays.first(where: { $0.displayID == source.id }) else {
            fail()
            return
        }

        let settings = settingsStore.load()
        let trackWindow = settings.demoMirrorTrackWindowRegion
        let scale = source.scaleFactor

        let filter: SCContentFilter
        let contentSize: CGSize
        // The mirrored area in source-display-local, top-left-origin points, so
        // the green border can mark it on the source display.
        let sourceRect: CGRect
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = true
        // The mirror holds on to the frame it shows, so leave some to capture into.
        configuration.queueDepth = 5
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)

        if let window, !trackWindow {
            // Mirror the window's surface directly: unaffected by overlapping
            // windows, but TeachLens's own overlays (drawn as separate windows)
            // won't be visible in the mirror.
            filter = SCContentFilter(desktopIndependentWindow: window)
            contentSize = CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
            configuration.width = Int(contentSize.width)
            configuration.height = Int(contentSize.height)
            sourceRect = Self.displayLocalRect(fromQuartzGlobal: window.frame, display: source)
        } else {
            filter = CaptureFilter.withoutTeacherWindows(content, display: scDisplay)
            let cropRect: CGRect
            if let window {
                // Track the window's screen region instead of its surface, so
                // TeachLens zoom/draw overlays (drawn on top, on the source
                // display) show in the mirror in place.
                cropRect = Self.displayLocalRect(fromQuartzGlobal: window.frame, display: source)
            } else if let region {
                cropRect = region
            } else {
                cropRect = CGRect(origin: .zero, size: source.frame.size)
            }
            configuration.sourceRect = cropRect
            configuration.width = Int(cropRect.width * scale)
            configuration.height = Int(cropRect.height * scale)
            contentSize = CGSize(width: cropRect.width * scale, height: cropRect.height * scale)
            sourceRect = cropRect
        }

        // A capture ended by macOS would leave a frozen picture on the projector.
        let newStop = StreamStopObserver { [weak self] _ in
            guard let self, self.isActive else { return }
            self.stop()
        }
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: newStop)
        let output = DemoMirrorStreamOutput { [weak self] frame in
            self?.mirrorImageView?.show(frame)
        }
        do {
            try newStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStream.startCapture()
        } catch {
            if attempt == self.attempt { fail() }
            return
        }
        guard attempt == self.attempt else {
            try? await newStream.stopCapture()
            return
        }

        stream = newStream
        streamStop = newStop
        streamOutput = output
        isSelecting = false
        isActive = true

        // Also leaves out the border, which appears only now.
        if window == nil || trackWindow {
            teacherWindows = TeacherWindowFilter(stream: newStream, displayID: source.id)
        }
        showBackdrop(target: target)
        showMirrorWindow(target: target, contentSize: contentSize)
        // Mark what's being mirrored on the source display, for every scope
        // (whole screen, selected region, or window).
        showWindowBorder(source: source, localRect: sourceRect)
        startWatchingForDisplayChanges()
        if window != nil {
            startTrackingTimer(source: source)
        }
    }

    private func showBackdrop(target: DisplayDescriptor) {
        let window = NSWindow(
            contentRect: target.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.backgroundColor = .black
        window.isOpaque = true
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        backdropWindow = window
    }

    private func showMirrorWindow(target: DisplayDescriptor, contentSize: CGSize) {
        let frame = Self.fitRect(contentSize: contentSize, in: target.frame)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .black
        window.isOpaque = true
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false

        let view = DemoMirrorImageView(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = view
        mirrorImageView = view
        window.orderFrontRegardless()
        mirrorWindow = window
    }

    /// Stops mirroring if the target (or source) display is disconnected.
    /// Without this, the mirror's full-screen, screen-saver-level windows get
    /// migrated by macOS onto the remaining display, where they cover
    /// everything (including the menu bar) and — being click-through — leave no
    /// way to reach TeachLens to turn mirroring off.
    private func startWatchingForDisplayChanges() {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                let displayIDs = Set(self.displayManager.displays().map(\.id))
                let targetGone = self.targetDisplay.map { !displayIDs.contains($0.id) } ?? true
                let sourceGone = self.sourceDisplay.map { !displayIDs.contains($0.id) } ?? true
                if targetGone || sourceGone {
                    self.stop()
                }
            }
        }
    }

    /// Periodically re-checks a tracked window: stops mirroring if it closed,
    /// and re-fits the crop region / border / mirror window if it moved or
    /// resized. Also re-asserts front ordering, matching Windows ZoomIt's
    /// topmost-reclaim behavior (e.g. against a reasserting slide show window).
    private func startTrackingTimer(source: DisplayDescriptor) {
        trackingTimer?.invalidate()
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { @MainActor in
                    await self.refreshTrackedWindow(source: source)
                }
            }
        }
    }

    private func refreshTrackedWindow(source: DisplayDescriptor) async {
        guard isActive, let trackedWindowID else { return }
        let attempt = attempt
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == trackedWindowID }) else {
            // The mirrored window closed.
            if attempt == self.attempt { stop() }
            return
        }
        guard attempt == self.attempt else { return }

        let localRect = Self.displayLocalRect(fromQuartzGlobal: window.frame, display: source)
        // Moved to another screen: go black. The capture still covers the old
        // place, so students would see whatever was behind the window.
        let isAway = localRect.width < 1 || localRect.height < 1
        mirrorImageView?.isHidden = isAway && settingsStore.load().demoMirrorTrackWindowRegion
        borderWindow?.contentView?.isHidden = isAway
        guard !isAway else { return }
        if let borderView = borderWindow?.contentView?.subviews.first {
            borderView.frame = localRect
        }

        guard settingsStore.load().demoMirrorTrackWindowRegion, let stream else { return }
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = true
        configuration.sourceRect = localRect
        let scale = source.scaleFactor
        configuration.width = Int(localRect.width * scale)
        configuration.height = Int(localRect.height * scale)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 5
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        try? await stream.updateConfiguration(configuration)

        if let target = targetDisplay, let mirrorWindow {
            let contentSize = CGSize(width: localRect.width * scale, height: localRect.height * scale)
            let frame = Self.fitRect(contentSize: contentSize, in: target.frame)
            if frame != mirrorWindow.frame {
                mirrorWindow.setFrame(frame, display: true)
                mirrorImageView?.frame = CGRect(origin: .zero, size: frame.size)
            }
        }

        backdropWindow?.orderFrontRegardless()
        mirrorWindow?.orderFrontRegardless()
        borderWindow?.orderFrontRegardless()
    }

    private func fail() {
        stop()
        GlassToast.shared.show(symbol: "exclamationmark.triangle.fill",
                               title: L10n.t("Mirroring couldn’t start", "無法開始鏡像"),
                               message: L10n.t("Check the Screen Recording permission.", "請檢查「螢幕錄製」權限。"), tint: .orange, duration: 4)
    }

    // MARK: - Geometry helpers

    /// Converts an AppKit global point (origin bottom-left of the primary
    /// display, y increasing upward) to the Quartz/ScreenCaptureKit global
    /// space that `SCWindow.frame` uses (origin top-left of the primary
    /// display, y increasing downward).
    private static func quartzGlobalPoint(fromAppKitGlobal point: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Converts a Quartz-global rect (as reported by `SCWindow.frame`) into a
    /// rect local to `display`, in top-left-origin view points — the same
    /// coordinate space `SCStreamConfiguration.sourceRect` expects.
    private static func displayLocalRect(fromQuartzGlobal rect: CGRect, display: DisplayDescriptor) -> CGRect {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        // The display's own AppKit frame has a bottom-left origin; its top-left
        // corner in Quartz global space is (minX, primaryHeight - maxY).
        let displayQuartzOrigin = CGPoint(x: display.frame.minX, y: primaryHeight - display.frame.maxY)
        let local = CGRect(
            x: rect.minX - displayQuartzOrigin.x,
            y: rect.minY - displayQuartzOrigin.y,
            width: rect.width,
            height: rect.height
        )
        // Clamp to the display's own bounds so a partially off-screen window
        // doesn't produce an invalid capture region.
        return local.intersection(CGRect(origin: .zero, size: display.frame.size))
    }

    /// The largest rect that fits `contentSize` within `bounds` while
    /// preserving its aspect ratio, centered (letterboxing any leftover space).
    private static func fitRect(contentSize: CGSize, in bounds: CGRect) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0 else { return bounds }
        let scale = min(bounds.width / contentSize.width, bounds.height / contentSize.height)
        let width = (contentSize.width * scale).rounded()
        let height = (contentSize.height * scale).rounded()
        let x = (bounds.minX + (bounds.width - width) / 2).rounded()
        let y = (bounds.minY + (bounds.height - height) / 2).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
