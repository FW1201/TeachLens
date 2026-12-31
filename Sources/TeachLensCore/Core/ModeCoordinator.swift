import AVFoundation
import AppKit

@MainActor
final class ModeCoordinator {
    private let settingsStore: SettingsStore
    private let permissionService: PermissionService
    private let displayManager: DisplayManager
    private let captureService: ScreenCaptureService
    private let overlayController: OverlayWindowController
    private let annotationController: AnnotationController
    private let viewportController: ZoomViewportController
    private let userSelectedResourceAccess: UserSelectedResourceAccess

    private(set) var mode: AppMode = .idle {
        didSet {
            notifyToolsVisibility()
            // The picture just frozen already shows the live drawing.
            if mode != .idle && mode != .recording { liveInk.stop() }
        }
    }
    /// Pen and laser pointer on the moving screen.
    private(set) lazy var liveInk = LiveInk(settingsStore: settingsStore)
    var onToolsCaptureActivityChanged: ((Bool) -> Void)?

    private func notifyToolsVisibility() {
        let busy = isSnipping || (mode != .idle && mode != .recording)
        onToolsCaptureActivityChanged?(busy)
        recordingController.mouseIsBusy = busy
    }
    private var isExiting = false
    /// The screen is being captured for an overlay that isn't up yet. A second
    /// press in that moment must not start another one on top.
    private var isActivating = false
    /// The mode to restore when leaving typing mode (zoom vs. draw-without-zoom).
    private var modeBeforeTyping: AppMode = .staticZoom
    /// The live screen-capture stream that feeds frames while in live zoom.
    private var liveCaptureSession: LiveCaptureSession?
    /// Drives the region snip (Control+6 / Control+Shift+6).
    private lazy var snipController = SnipController(
        captureService: captureService,
        displayManager: displayManager,
        permissionService: permissionService,
        settingsStore: settingsStore
    )
    private var isSnipping = false { didSet { notifyToolsVisibility() } }
    /// Drives screen recording (Control+5 / Control+Shift+5).
    private lazy var recordingController = RecordingController(
        captureService: captureService,
        displayManager: displayManager,
        permissionService: permissionService,
        settingsStore: settingsStore
    )
    /// Drives panorama (scrolling) capture (Control+8 / Control+Shift+8).
    private lazy var panoramaController = PanoramaController(
        displayManager: displayManager,
        permissionService: permissionService,
        settingsStore: settingsStore
    )
    #if !TEACHLENS_APP_STORE
    /// Drives DemoType text synthesis from the configured file.
    private lazy var demoTypeController = DemoTypeController(settingsStore: settingsStore)
    #endif
    /// Drives the full-screen break timer (Control+3).
    private lazy var breakTimerController = BreakTimerController(
        displayManager: displayManager,
        captureService: captureService,
        settingsStore: settingsStore,
        userSelectedResourceAccess: userSelectedResourceAccess
    )
    /// Drives DemoMirror (Control+9 / Shift for a region / Option for a window).
    private lazy var demoMirrorController = DemoMirrorController(
        displayManager: displayManager,
        permissionService: permissionService,
        settingsStore: settingsStore
    )
    /// Notified when recording starts/stops so the UI (menu-bar icon) can react.
    var onRecordingStateChanged: ((Bool) -> Void)?
    var onRecordingPauseChanged: ((Bool) -> Void)?
    /// The recorded length so far, without pauses; nil when not recording.
    var recordingElapsed: TimeInterval? { recordingController.elapsed }
    /// Whether the teacher's voice is being recorded; can change when a
    /// microphone is unplugged.
    var recordingHasVoice: Bool { recordingController.recordsVoice }
    var onRecordingVoiceChanged: (() -> Void)?
    /// Opens Settings on one pane.
    var onOpenSettingsPane: ((String) -> Void)?
    /// Invoked when live zoom starts/stops so global Control+Up/Down zoom
    /// hotkeys can be registered only while live zoom is active.
    var onBeginLiveZoomNavigation: (() -> Void)?
    var onEndLiveZoomNavigation: (() -> Void)?
    /// Toggles the keystroke overlay (owned by KeystrokeController).
    var onToggleKeystrokes: (() -> Void)?
    var onToggleSpotlight: (() -> Void)?
    var onToggleCaptions: (() -> Void)?
    var onToggleWhiteboard: (() -> Void)?
    var onToggleHideOverlays: (() -> Void)?
    var onToggleCountdown: (() -> Void)?
    var onToggleClass: (() -> Void)?

    init(
        settingsStore: SettingsStore,
        permissionService: PermissionService,
        displayManager: DisplayManager,
        captureService: ScreenCaptureService,
        overlayController: OverlayWindowController,
        annotationController: AnnotationController,
        viewportController: ZoomViewportController,
        userSelectedResourceAccess: UserSelectedResourceAccess
    ) {
        self.settingsStore = settingsStore
        self.permissionService = permissionService
        self.displayManager = displayManager
        self.captureService = captureService
        self.overlayController = overlayController
        self.annotationController = annotationController
        self.viewportController = viewportController
        self.userSelectedResourceAccess = userSelectedResourceAccess
        watchPicture()
    }

    // MARK: The teacher's picture

    private func watchPicture() {
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (RecordingController) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self.recordingController) } }
            }
        }
        on(WebcamOverlayController.didSwitch) { $0.updatePicture(explain: true) }
        on(WebcamOverlayController.didRestyle) { $0.updatePicture() }
        on(WebcamOverlayController.didMove) { $0.pictureMoved() }
        on(NSApplication.didChangeScreenParametersNotification) { $0.updatePictureIfShowing() }
        on(AVCaptureDevice.wasConnectedNotification) { $0.cameraConnected() }
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
            guard let device = note.object as? AVCaptureDevice else { return }
            nonisolated(unsafe) let gone = device
            MainActor.assumeIsolated { self?.recordingController.cameraDisconnected(gone) }
        }
    }

    func restorePicture() { recordingController.restorePicture() }
    func setPictureHidden(_ hidden: Bool) { recordingController.pictureHidden = hidden }

    func handle(_ command: AppCommand) {
        if isSnipping {
            // Ignore activation and snip hotkeys while a region selection is on
            // screen so a second trigger can't stack overlays.
            switch command {
            case .activateStaticZoom, .activateLiveZoom, .activateDrawWithoutZoom, .snipRegion, .zoomIn, .zoomOutOrExit:
                return
            default:
                break
            }
        }

        switch command {
        case .activateStaticZoom:
            if mode == .liveZoom {
                toggleLiveZoomDrawing()
            } else {
                activateStaticZoom()
            }
        case .activateLiveZoom:
            activateLiveZoom()
        case .activateDrawWithoutZoom:
            if mode == .liveZoom {
                toggleLiveZoomDrawing()
            } else {
                activateDrawWithoutZoom()
            }
        case .toggleLiveInk:
            if (mode == .idle || mode == .recording) && !isActivating && !isSnipping {
                liveInk.toggle()
            } else {
                NSSound.beep()
            }
        case .zoomIn:
            zoomIn()
        case .zoomOutOrExit:
            zoomOutOrExit()
        case .exit:
            if mode == .breakTimer {
                stopBreakTimer()
            } else {
                animateExit()
            }
        case .snipRegion(let save):
            startSnip(action: save ? .saveImage : .copyImage)
        case .snipOcr:
            startSnip(action: .recognizeText)
        case .toggleRecording(let region):
            toggleRecording(region: region)
        case .togglePauseRecording:
            recordingController.togglePause()
        case .startPanorama(let save):
            togglePanorama(save: save)
        #if !TEACHLENS_APP_STORE
        case .startDemoType:
            liveInk.releaseKeyboard()
            demoTypeController.startOrStop()
        case .resetDemoType:
            demoTypeController.reset()
        #endif
        case .toggleBreakTimer:
            toggleBreakTimer()
        case .toggleKeystrokes:
            onToggleKeystrokes?()
        case .toggleSpotlight:
            onToggleSpotlight?()
        case .toggleCaptions:
            onToggleCaptions?()
        case .toggleWhiteboard:
            onToggleWhiteboard?()
        case .toggleHideOverlays:
            onToggleHideOverlays?()
        case .toggleCountdown:
            onToggleCountdown?()
        case .toggleClass:
            onToggleClass?()
        case .toggleDemoMirror(let scope):
            demoMirrorController.toggle(scope: scope)
        case .setTool, .setColor, .setHighlightColor, .increasePenWidth, .decreasePenWidth, .setPenWidth, .undo, .clear:
            annotationController.apply(command)
            overlayController.refreshPalette()
            overlayController.requestRedraw()
        case .toggleTyping(let rightAligned):
            if mode == .typing {
                mode = modeBeforeTyping
            } else {
                modeBeforeTyping = mode
                mode = .typing
                annotationController.beginTypingSession(rightAligned: rightAligned)
            }
            overlayController.updateInteractionMode(mode)
            overlayController.requestRedraw()
        case .increaseFontSize:
            annotationController.increaseFontSize()
            saveCurrentTypingFontSize()
            overlayController.requestRedraw()
        case .decreaseFontSize:
            annotationController.decreaseFontSize()
            saveCurrentTypingFontSize()
            overlayController.requestRedraw()
        }
    }

    private func saveCurrentTypingFontSize() {
        var settings = settingsStore.load()
        settings.typingFontSize = annotationController.typingFontSize
        settingsStore.save(settings)
    }

    private func activateStaticZoom() {
        guard mode == .idle else {
            animateExit()
            return
        }
        guard !isActivating, !isSnipping else { return }

        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            return
        }

        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            return
        }

        isActivating = true
        Task { @MainActor [self] in
            defer { isActivating = false }
            do {
                let frame = try await captureService.captureDisplay(display)
                let settings = settingsStore.load()
                viewportController.configure(for: frame, initialZoom: settings.defaultZoomFactor)
                liveInk.rememberPen()
                annotationController.takeUpPen(settings)
                if settings.animateZoom {
                    // Start fully zoomed out so the overlay telescopes in to the
                    // target zoom, matching Windows ZoomIt.
                    viewportController.beginZoomInAnimation()
                }
                overlayController.show(
                    frame: frame,
                    viewportController: viewportController,
                    annotationController: annotationController,
                    smoothImage: settings.smoothImage,
                    commandSink: { [weak self] command in self?.handle(command) }
                )
                mode = .staticZoom
                if settings.animateZoom {
                    overlayController.runZoomAnimation()
                }
            } catch {
                presentError(error)
            }
        }
    }

    private func activateLiveZoom() {
        guard mode == .idle else {
            animateExit()
            return
        }
        guard !isActivating, !isSnipping else { return }

        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            return
        }

        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            return
        }

        isActivating = true
        Task { @MainActor [self] in
            var session: LiveCaptureSession?
            do {
                // Capture one still frame for the initial display, then let the
                // live stream keep refreshing the magnified content. The stream
                // has no drawing in it, so the first picture has none either.
                let frame = try await captureService.captureDisplay(display, showing: .clean)
                let settings = settingsStore.load()
                viewportController.configure(for: frame, initialZoom: settings.defaultZoomFactor)
                liveInk.rememberPen()
                annotationController.takeUpPen(settings)
                if settings.animateZoom {
                    viewportController.beginZoomInAnimation()
                }
                overlayController.show(
                    frame: frame,
                    viewportController: viewportController,
                    annotationController: annotationController,
                    smoothImage: settings.smoothImage,
                    commandSink: { [weak self] command in self?.handle(command) }
                )
                mode = .liveZoom
                isActivating = false
                overlayController.updateInteractionMode(.liveZoom)
                if settings.animateZoom {
                    overlayController.runZoomAnimation()
                }

                // Start streaming live frames into the overlay. The stream
                // excludes the overlay window so it is never captured back
                // into itself.
                let stream = LiveCaptureSession(onStop: { [weak self] in
                    // Without new pictures the overlay would freeze over the screen.
                    guard let self, self.liveCaptureSession != nil else { return }
                    self.exitActiveMode()
                }, frameHandler: { [weak self] frame in
                    guard let self, self.mode == .liveZoom || self.isExiting else { return }
                    self.overlayController.updateLiveFrame(frame)
                })
                session = stream
                liveCaptureSession = stream
                guard let overlay = overlayController.overlayWindowNumber else { return }
                try await stream.start(display: display, overlayWindowNumber: overlay)
                // Live zoom may have been closed while the stream was starting.
                guard liveCaptureSession === stream else {
                    await stream.stop()
                    return
                }

                // Enable Control+Up/Down zoom while live zoom is on screen.
                onBeginLiveZoomNavigation?()
            } catch {
                if let session {
                    // Closed meanwhile: nothing to take down or report.
                    guard liveCaptureSession === session else { return }
                } else {
                    isActivating = false
                }
                // Take the overlay down first: it would cover the message.
                exitActiveMode()
                presentError(error)
            }
        }
    }

    /// While live zoomed, the draw/zoom hotkeys toggle drawing on the live view
    /// without changing magnification or exiting. Annotations live in stable
    /// screen-content coordinates, so the live image keeps updating beneath them.
    private func toggleLiveZoomDrawing() {
        guard mode == .liveZoom else { return }
        overlayController.toggleDrawingMode()
    }

    private func activateDrawWithoutZoom() {
        guard mode == .idle else {
            animateExit()
            return
        }
        guard !isActivating, !isSnipping else { return }

        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            return
        }

        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            return
        }

        isActivating = true
        Task { @MainActor [self] in
            defer { isActivating = false }
            do {
                let frame = try await captureService.captureDisplay(display)
                let settings = settingsStore.load()
                // Draw-without-zoom freezes the screen at 1x and goes straight
                // into drawing mode; there is no magnification or animation.
                viewportController.configure(for: frame, initialZoom: 1)
                liveInk.rememberPen()
                annotationController.takeUpPen(settings)
                overlayController.show(
                    frame: frame,
                    viewportController: viewportController,
                    annotationController: annotationController,
                    smoothImage: settings.smoothImage,
                    commandSink: { [weak self] command in self?.handle(command) }
                )
                mode = .drawOnly
                // Arm drawing mode immediately so the first click starts a stroke.
                overlayController.updateInteractionMode(.drawOnly)
            } catch {
                presentError(error)
            }
        }
    }

    /// At the zoom-out floor (1x), decides whether the overlay should exit.
    /// Matches Windows ZoomIt: static zoom stays active at 1x, while live zoom
    /// (and its typing sub-mode) still exits when zoomed all the way out.
    static func exitsOnZoomOutFloor(mode: AppMode) -> Bool {
        mode != .staticZoom
    }

    private func zoomIn() {
        guard mode == .staticZoom || mode == .liveZoom || mode == .typing, !isExiting else { return }
        let settings = settingsStore.load()
        let current = viewportController.targetZoomFactor
        guard current < settings.maximumZoomFactor else { return }

        // TeachLens's mouse-wheel zoom-in steps: snap to 2x, then keep doubling.
        let target = current < 2 ? 2 : min(settings.maximumZoomFactor, current * 2)
        applyZoom(to: target, animate: settings.animateZoom)
    }

    private func zoomOutOrExit() {
        guard mode == .staticZoom || mode == .liveZoom || mode == .typing, !isExiting else { return }
        let settings = settingsStore.load()
        let current = viewportController.targetZoomFactor
        // At 1x there is nothing left to zoom out of.
        guard current > settings.minimumZoomFactor else {
            // Static zoom matches Windows ZoomIt: it stays active at 1x instead
            // of exiting when the user zooms all the way out. Only Esc (or right
            // click) exits static zoom. Live zoom still exits at 1x.
            if Self.exitsOnZoomOutFloor(mode: mode) {
                animateExit()
            }
            return
        }

        // TeachLens's zoom-out steps: halve while above 2x, then ease out by 0.75
        // down to the 1x minimum.
        let target = current <= 2
            ? max(settings.minimumZoomFactor, current * 0.75)
            : current / 2
        applyZoom(to: target, animate: settings.animateZoom)
    }

    private func applyZoom(to target: CGFloat, animate: Bool) {
        if animate {
            viewportController.animateZoom(to: target, firstStepWasImmediate: mode != .liveZoom)
            overlayController.runZoomAnimation()
        } else {
            viewportController.setZoomFactor(target)
            overlayController.requestRedraw()
        }
    }

    private func animateExit() {
        guard mode != .idle, !isExiting else { return }
        isExiting = true
        // Telescope back out to 1x before tearing down the overlay.
        viewportController.animateZoom(to: 1)
        overlayController.runZoomAnimation { [weak self] in
            self?.exitActiveMode()
        }
    }

    private func exitActiveMode() {
        if mode == .breakTimer {
            stopBreakTimer()
            return
        }
        stopLiveCapture()
        overlayController.close()
        annotationController.putDownPen(settingsStore)
        annotationController.reset()
        mode = .idle
        isExiting = false
    }

    /// Starts a region snip. From idle it captures the screen; while zoomed it
    /// selects within the current viewport so TeachLens's own overlay is reused
    /// rather than captured.
    private func startSnip(action: SnipAction) {
        guard !isSnipping else {
            NSSound.beep()
            return
        }
        switch mode {
        case .idle where !isActivating:
            isSnipping = true
            snipController.begin(action: action) { [weak self] in
                self?.isSnipping = false
            }
        case .staticZoom, .liveZoom, .drawOnly, .typing:
            isSnipping = true
            overlayController.beginRegionSnip(action: action) { [weak self] in
                self?.isSnipping = false
            }
        default:
            NSSound.beep()
        }
    }

    /// Opens an existing video in the clip editor (trim/append/save) without
    /// recording, mirroring TeachLens's standalone Trim workflow.
    func openTrimEditor() {
        recordingController.openForTrim()
    }

    /// Reminds the teacher of recordings that were never saved.
    func remindOfUnsavedRecordings() {
        recordingController.remindOfLeftovers()
    }

    /// Starts/stops screen recording. Recording runs independently of the zoom
    /// overlay so the user can zoom and draw (and have those captured) while a
    /// recording is in progress.
    private func toggleRecording(region: Bool) {
        // Make sure the Save dialog (shown after stopping) isn't hidden behind a
        // zoom overlay by dismissing any active overlay first.
        recordingController.onWillShowSaveDialog = { [weak self] in
            self?.overlayController.prepareForPresentedWindow()
            self?.exitActiveMode()
        }
        recordingController.onPauseChange = { [weak self] paused in self?.onRecordingPauseChanged?(paused) }
        recordingController.onVoiceChange = { [weak self] in self?.onRecordingVoiceChanged?() }
        recordingController.onOpenSettings = { [weak self] in self?.onOpenSettingsPane?("Record") }
        recordingController.toggle(region: region) { [weak self] recording in
            self?.onRecordingStateChanged?(recording)
        }
    }

    /// Starts/stops panorama (scrolling) capture. Like recording, it runs
    /// independently of the zoom overlay so the Save dialog isn't hidden behind
    /// an active overlay.
    private func togglePanorama(save: Bool) {
        panoramaController.onWillShowSaveDialog = { [weak self] in
            guard let self, self.mode != .idle else { return }
            self.exitActiveMode()
        }
        panoramaController.toggle(save: save) { _ in }
    }

    private func toggleBreakTimer() {
        if mode == .breakTimer {
            stopBreakTimer()
            return
        }

        guard mode == .idle else {
            animateExit()
            return
        }

        guard !isActivating, !isSnipping else { return }
        let settings = settingsStore.load()
        isActivating = true
        Task { @MainActor [self] in
            defer { isActivating = false }
            do {
                try await breakTimerController.begin(settings: settings) { [weak self] in
                    self?.mode = .idle
                }
                mode = .breakTimer
            } catch {
                presentError(error)
            }
        }
    }

    private func stopBreakTimer() {
        breakTimerController.close()
        mode = .idle
        isExiting = false
    }

    /// Tears down the live capture stream, if any, when leaving live zoom.
    private func stopLiveCapture() {
        onEndLiveZoomNavigation?()
        guard let session = liveCaptureSession else { return }
        liveCaptureSession = nil
        Task { await session.stop() }
    }

    private func presentError(_ error: Error) {
        let alert = NSAlert(error: error)
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        alert.runModal()
    }
}