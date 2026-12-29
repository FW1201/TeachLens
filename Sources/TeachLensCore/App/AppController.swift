import AppKit

@MainActor
final class AppController: NSObject {
    private let settingsStore: SettingsStore
    private let permissionService: PermissionService
    private let hotkeyService: HotkeyService
    private let modeCoordinator: ModeCoordinator
    private let userSelectedResourceAccess: UserSelectedResourceAccess
    let keystrokeController: KeystrokeController
    let spotlightController: SpotlightController
    let captionController: CaptionController
    /// Set by AppDelegate before Settings is first opened.
    var teaching: TeachingControllers?
    private lazy var settingsWindowController = SettingsWindowController(
        settingsStore: settingsStore,
        onHotKeyChange: { [weak self] in self?.hotkeyService.reloadHotkey() },
        onRequestMicrophone: { [weak self] in self?.permissionService.requestMicrophoneAccess(completion: nil) },
        onRequestSpeechRecognition: { [weak self] in self?.requestSnipDictationPermissions() },
        onRequestCamera: { [weak self] in self?.permissionService.requestCameraAccess(completion: nil) },
        onOpenTrimEditor: { [weak self] in self?.modeCoordinator.openTrimEditor() },
        userSelectedResourceAccess: userSelectedResourceAccess,
        keystrokeController: keystrokeController,
        spotlightController: spotlightController,
        teaching: teaching
    )

    init(
        settingsStore: SettingsStore,
        permissionService: PermissionService,
        hotkeyService: HotkeyService,
        modeCoordinator: ModeCoordinator,
        userSelectedResourceAccess: UserSelectedResourceAccess,
        keystrokeController: KeystrokeController,
        spotlightController: SpotlightController,
        captionController: CaptionController
    ) {
        self.settingsStore = settingsStore
        self.permissionService = permissionService
        self.hotkeyService = hotkeyService
        self.modeCoordinator = modeCoordinator
        self.userSelectedResourceAccess = userSelectedResourceAccess
        self.keystrokeController = keystrokeController
        self.spotlightController = spotlightController
        self.captionController = captionController
        super.init()
        ShortcutCapture.onChange = { [weak hotkeyService] paused in
            paused ? hotkeyService?.stop() : hotkeyService?.start()
        }
    }

    @objc func activateStaticZoom() {
        modeCoordinator.handle(.activateStaticZoom)
    }

    @objc func activateDrawWithoutZoom() {
        modeCoordinator.handle(.activateDrawWithoutZoom)
    }

    @objc func toggleLiveInk() {
        modeCoordinator.handle(.toggleLiveInk)
    }

    @objc func activateLiveZoom() {
        modeCoordinator.handle(.activateLiveZoom)
    }

    @objc func captureRegion() {
        modeCoordinator.handle(.snipRegion(save: false))
    }

    @objc func recognizeText() {
        modeCoordinator.handle(.snipOcr)
    }

    @objc func toggleRecording() {
        modeCoordinator.handle(.toggleRecording(region: false))
    }

    @objc func togglePauseRecording() {
        modeCoordinator.handle(.togglePauseRecording)
    }

    @objc func startPanorama() {
        modeCoordinator.handle(.startPanorama(save: false))
    }

    @objc func toggleDemoMirror() {
        modeCoordinator.handle(.toggleDemoMirror(scope: .screen))
    }

    @objc func toggleBreakTimer() {
        modeCoordinator.handle(.toggleBreakTimer)
    }

    @objc func toggleKeystrokes() {
        keystrokeController.toggle()
    }

    @objc func toggleSpotlight() {
        spotlightController.toggleSpotlight()
    }

    @objc func toggleCaptions() {
        captionController.toggle()
    }

    /// Replaced by WhiteboardController.toggle when the menu is built.
    @objc func toggleWhiteboard() {}

    func reloadSettingsForLanguageChange() {
        settingsWindowController.reloadForLanguageChange()
    }

    @objc func showSettings() {
        settingsWindowController.show()
    }

    /// Opens Settings on one pane (by its stable id, e.g. "Check").
    func openSettingsPane(_ pane: String) {
        settingsWindowController.show()
        settingsWindowController.select(pane: pane)
    }

    /// See `SettingsWindowController.prepareWindow()`.
    func prepareSettingsWindow() {
        settingsWindowController.prepareWindow()
    }

    /// Requests dictation's microphone and Speech Recognition permissions in
    /// sequence so two macOS privacy prompts never compete for the foreground.
    private func requestSnipDictationPermissions() {
        let requestSpeech: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.permissionService.speechRecognitionStatus() == .notDetermined else { return }
            self.permissionService.requestSpeechRecognitionAccess(completion: nil)
        }
        if permissionService.microphoneStatus() == .notDetermined {
            permissionService.requestMicrophoneAccess {
                requestSpeech()
            }
        } else {
            requestSpeech()
        }
    }

    @objc func quit() {
        // The app delegate may ask first; the shortcuts keep working until then.
        NSApplication.shared.terminate(nil)
    }
}
