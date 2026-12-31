import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var graphicalTools: GraphicalTools?
    private var statusItem: NSStatusItem?
    private var appController: AppController?
    private var courseModeController: CourseModeController?
    private var liveZoomObserver: NSObjectProtocol?
    private var whiteboardController: WhiteboardController?
    private var languageObserver: NSObjectProtocol?
    private var classSession: ClassSession?
    private var classItem: NSMenuItem?
    /// "Save Last Class…", shown while there is something to save.
    private weak var classRecordItem: NSMenuItem?
    private var graphicalItem: NSMenuItem?
    private var isRecording = false
    private var recordingPaused = false
    private var recordingClock: Timer?
    /// Stop and Pause, shown at the top of the menu during a recording.
    private var recordingItems: [NSMenuItem] = []
    private weak var pauseItem: NSMenuItem?
    private var recordingElapsed: (() -> TimeInterval?)?
    private var recordingHasVoice: (() -> Bool)?
    /// Shown under Stop and Pause while the teacher's voice isn't recorded.
    private weak var noVoiceItem: NSMenuItem?
    private let clipboardMenu = ClipboardNSMenu()
    /// The display stays on during a class or a recording.
    private let keepAwake = IdleSleepAssertion()
    private var onboarding: OnboardingController?
    /// "Hide overlays" is on.
    private var overlaysHidden = false
    private var setPictureHidden: ((Bool) -> Void)?
    private let shortcutCard = ShortcutCard()
    /// The entries of the Tools submenu with the name of their shortcut.
    private var toolShortcuts: [(item: NSMenuItem, name: String)] = []

    /// Rebuilds the status menu and Settings in the newly chosen language.
    private func applyLanguageChange() {
        guard let appController, let courseModeController else { return }
        MainMenu.install()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = makeStatusItem(controller: appController, courseModes: courseModeController)
        appController.reloadSettingsForLanguageChange()
        graphicalTools?.languageChanged()
    }

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard SingleInstance.claim() else {
            NSApplication.shared.terminate(nil)
            return
        }

        TeachLensAppIcon.apply()
        MainMenu.install()

        let settingsStore = UserDefaultsSettingsStore()
        let savedSettings = settingsStore.load()
        if settingsStore.hasLaunchAtLoginPreference {
            LaunchAtLogin.applySavedPreference(savedSettings.launchAtLogin)
        } else if LaunchAtLogin.isEnabledOrPending {
            var migratedSettings = savedSettings
            migratedSettings.launchAtLogin = true
            settingsStore.save(migratedSettings)
        }
        let permissionService = SystemPermissionService()
        let userSelectedResourceAccess = UserDefaultsUserSelectedResourceAccess()
        let displayManager = SystemDisplayManager()
        let captureService = ScreenCaptureKitCaptureService()
        CaptureResults.shared.configure(settingsStore: settingsStore, access: userSelectedResourceAccess)
        let overlayController = OverlayWindowController(
            settingsStore: settingsStore,
            permissionService: permissionService
        )
        let annotationController = AnnotationController()
        let viewportController = ZoomViewportController()

        let modeCoordinator = ModeCoordinator(
            settingsStore: settingsStore,
            permissionService: permissionService,
            displayManager: displayManager,
            captureService: captureService,
            overlayController: overlayController,
            annotationController: annotationController,
            viewportController: viewportController,
            userSelectedResourceAccess: userSelectedResourceAccess
        )

        let testCenter = TestCenter(permissionService: permissionService)
        let hotkeyService = HotkeyService(settingsStore: settingsStore) { command in
            Task { @MainActor in
                testCenter.record(command)
                modeCoordinator.handle(command)
            }
        }

        // Register Control+Up/Down zoom hotkeys only while live zoom is active.
        modeCoordinator.onBeginLiveZoomNavigation = { [weak hotkeyService] in
            hotkeyService?.beginLiveZoomNavigation()
        }
        modeCoordinator.onEndLiveZoomNavigation = { [weak hotkeyService] in
            hotkeyService?.endLiveZoomNavigation()
        }

        let keystrokeController = KeystrokeController()
        keystrokeController.onHotkeyChange = { [weak hotkeyService] in
            hotkeyService?.reloadHotkey()
        }
        modeCoordinator.onToggleKeystrokes = { [weak keystrokeController] in
            keystrokeController?.toggle()
        }
        let spotlightController = SpotlightController()
        spotlightController.onHotkeyChange = { [weak hotkeyService] in
            hotkeyService?.reloadHotkey()
        }
        modeCoordinator.onToggleSpotlight = { [weak spotlightController] in
            spotlightController?.toggleSpotlight()
        }
        keystrokeController.highlightShowsClicks = { [weak spotlightController] in spotlightController?.showsRing ?? false }
        liveZoomObserver = NotificationCenter.default.addObserver(
            forName: ZoomCanvasView.liveZoomFollowing, object: nil, queue: nil
        ) { [weak spotlightController] note in
            let following = note.object as? Bool ?? false
            MainActor.assumeIsolated { spotlightController?.aboveLiveZoom = following }
        }
        let whiteboardController = WhiteboardController()
        self.whiteboardController = whiteboardController
        modeCoordinator.onToggleWhiteboard = { [weak whiteboardController] in
            whiteboardController?.toggle()
        }
        whiteboardController.captureScreen = {
            let chosen = PresentationDisplay.screen().flatMap(PresentationDisplay.displayID)
            guard let display = displayManager.displays().first(where: { $0.id == chosen }) ?? displayManager.activeDisplay() else {
                throw ScreenCaptureError.displayNotFound
            }
            return try await captureService.captureDisplay(display, showing: .screenshot).image
        }
        CaptureResults.shared.addPictureToWhiteboard = { [weak whiteboardController] in whiteboardController?.addPicture($0) }
        CaptureResults.shared.addTextToWhiteboard = { [weak whiteboardController] in whiteboardController?.addText($0) }

        let captionController = CaptionController()
        captionController.onHotkeyChange = { [weak hotkeyService] in
            hotkeyService?.reloadHotkey()
        }
        modeCoordinator.onToggleCaptions = { [weak captionController] in
            captionController?.toggle()
        }
        keystrokeController.onSettingsChange = { [weak captionController] settings in
            captionController?.avoid(keystrokes: settings)
        }
        captionController.avoid(keystrokes: keystrokeController.settings)
        modeCoordinator.onToggleHideOverlays = { [weak self, weak keystrokeController, weak spotlightController, weak captionController] in
            guard let self, let keystrokeController, let spotlightController, let captionController else { return }
            self.toggleHideOverlays(keystrokes: keystrokeController, spotlight: spotlightController, captions: captionController)
        }
        modeCoordinator.onToggleCountdown = {
            ClassCountdown.shared.toggle()
        }
        keystrokeController.onControlAlone = { [weak self] alone in
            self?.shortcutCard.controlHeld(alone: alone)
        }
        let courseModeController = CourseModeController(keystrokes: keystrokeController, spotlight: spotlightController)
        courseModeController.setCaptions = { [weak captionController] on, explain in
            captionController?.setEnabled(on, explain: explain)
        }
        courseModeController.overlaysHidden = { [weak self] in self?.overlaysHidden ?? false }
        courseModeController.captionsEnabled = { [weak captionController] in
            captionController?.isRunning ?? false
        }
        courseModeController.startBreakTimer = { [weak modeCoordinator] in
            guard let modeCoordinator, modeCoordinator.mode != .breakTimer else { return }
            modeCoordinator.handle(.toggleBreakTimer)
        }
        courseModeController.setToolbar = { [weak self] on in
            self?.setGraphicalTools(on)
        }
        courseModeController.toolbarVisible = {
            UserDefaults.standard.bool(forKey: GraphicalTools.preference)
        }
        self.courseModeController = courseModeController

        appController = AppController(
            settingsStore: settingsStore,
            permissionService: permissionService,
            hotkeyService: hotkeyService,
            modeCoordinator: modeCoordinator,
            userSelectedResourceAccess: userSelectedResourceAccess,
            keystrokeController: keystrokeController,
            spotlightController: spotlightController,
            captionController: captionController
        )

        appController?.teaching = TeachingControllers(
            keystrokes: keystrokeController,
            spotlight: spotlightController,
            captions: captionController,
            courseModes: courseModeController,
            whiteboard: whiteboardController,
            testCenter: testCenter,
            run: { [weak modeCoordinator] command in modeCoordinator?.handle(command) }
        )

        if let teaching = appController?.teaching {
            graphicalTools = GraphicalTools(teaching: teaching)
            graphicalTools?.setVisible(UserDefaults.standard.bool(forKey: GraphicalTools.preference))
            let onboarding = OnboardingController(teaching: teaching)
            onboarding.onFinish = { [weak self] in self?.setGraphicalTools(true) }
            OnboardingController.shared = onboarding
            self.onboarding = onboarding
        }
        let classSession = ClassSession(courseModes: courseModeController, testCenter: testCenter)
        classSession.onChange = { [weak self, weak modeCoordinator] inClass in
            self?.classStateChanged(inClass)
            if !inClass { modeCoordinator?.liveInk.stop() }
        }
        classSession.onMinute = { [weak self] minutes in
            self?.graphicalTools?.classMinutes = minutes
            self?.updateRecordingIndicator()
        }
        modeCoordinator.onToggleClass = { [weak classSession] in classSession?.toggle() }
        classSession.onRecordChange = { [weak self] in self?.updateClassRecordItem() }
        classSession.openCheck = { [weak self] in self?.appController?.openSettingsPane("Check") }
        classSession.isRecording = { [weak self] in self?.isRecording ?? false }
        classSession.makeRecord = { ClassRecord(captions: captionController, whiteboard: whiteboardController) }
        self.classSession = classSession

        FocusReturn.watchMenus()
        statusItem = makeStatusItem(controller: appController!, courseModes: courseModeController)
        languageObserver = NotificationCenter.default.addObserver(
            forName: L10n.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLanguageChange() }
        }
        modeCoordinator.onToolsCaptureActivityChanged = { [weak self] active in
            self?.graphicalTools?.setCaptureActive(active)
        }
        modeCoordinator.onRecordingStateChanged = { [weak self, weak captionController] recording in
            self?.isRecording = recording
            self?.recordingPaused = false
            self?.graphicalTools?.recording = recording
            self?.updateRecordingIndicator()
            self?.updateKeepAwake()
            captionController?.recordingStateChanged(recording)
            if !recording { self?.offerCaptionExport(captionController) }
        }
        modeCoordinator.onRecordingPauseChanged = { [weak self, weak captionController] paused in
            captionController?.recordingPauseChanged(paused)
            self?.recordingPaused = paused
            self?.graphicalTools?.recordingPaused = paused
            self?.updateRecordingIndicator()
        }
        recordingElapsed = { [weak modeCoordinator] in modeCoordinator?.recordingElapsed }
        recordingHasVoice = { [weak modeCoordinator] in modeCoordinator?.recordingHasVoice ?? true }
        modeCoordinator.onRecordingVoiceChanged = { [weak self] in self?.updateRecordingIndicator() }
        modeCoordinator.onOpenSettingsPane = { [weak self] in self?.appController?.openSettingsPane($0) }
        setPictureHidden = { [weak modeCoordinator] in modeCoordinator?.setPictureHidden($0) }
        // Once the launch has settled: opening a camera is slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak modeCoordinator] in
            MainActor.assumeIsolated { modeCoordinator?.restorePicture() }
        }
        hotkeyService.start()
        keystrokeController.start()
        spotlightController.start()
        let interrupted = classSession.restoreInterruptedClass()
        if !interrupted { courseModeController.restoreLastMode() }
        // After the notice about the class, if there is one.
        DispatchQueue.main.asyncAfter(deadline: .now() + (interrupted ? 6 : 2)) { [weak modeCoordinator] in
            MainActor.assumeIsolated { modeCoordinator?.remindOfUnsavedRecordings() }
        }

        // On a fresh install, open the three-step guide so the user has a clear
        // entry point instead of a silent menu-bar-only launch (issue #21).
        // Upgrading users are detected as returning by hasCompletedFirstLaunch,
        // so they don't get an unexpected pop-up. A guide left halfway, for
        // example to reopen TeachLens for a permission, goes on.
        if !settingsStore.hasCompletedFirstLaunch || OnboardingController.unfinishedStep() != nil {
            onboarding?.show(firstLaunch: true)
        }
        settingsStore.markFirstLaunchCompleted()

        // Build the Settings window once the launch work has settled, so the
        // first "Settings…" doesn't pause while 17 panes are laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated { self?.appController?.prepareSettingsWindow() }
        }
    }

    public func applicationDidChangeScreenParameters(_ notification: Notification) {
        graphicalTools?.screenConfigurationChanged()
    }

    /// Quitting during a class, a recording or with an unsaved transcript is
    /// usually a slip, so ask once.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let classSession, let captions = appController?.captionController else { return .terminateNow }
        let concerns = QuitCheck.concerns(recording: isRecording, unsaved: captions.unsavedSentences(),
                                          inClass: classSession.inClass)
        switch QuitCheck.ask(concerns) {
        case .cancel:
            return .terminateCancel
        case .accept(.stopRecording):
            // The video is saved in its own dialog; quitting comes after that.
            appController?.toggleRecording()
            return .terminateCancel
        case .accept(.saveTranscript):
            // A class is saved as a whole, with its whiteboard pages.
            if let record = classSession.record ?? classSession.lastRecord, record.summary != nil, !record.save() {
                return .terminateCancel
            }
            if captions.unsavedSentences() > 0, !captions.exportTranscript("txt") { return .terminateCancel }
        case .accept(.endClass), .quit:
            break
        }
        classSession.endQuietly()
        return .terminateNow
    }

    public func applicationWillTerminate(_ notification: Notification) {
        SingleInstance.release()
        Relaunch.openAgainIfRequested()
    }

    /// While recording, the menu-bar icon turns into a red record (or orange
    /// pause) sign with the recorded time next to it.
    private func updateRecordingIndicator() {
        guard let statusItem, let button = statusItem.button else { return }
        for item in recordingItems { item.isHidden = !isRecording }
        let voice = recordingHasVoice?() ?? true
        if voice { noVoiceItem?.isHidden = true }
        pauseItem?.title = recordingPaused ? L10n.t("Resume Recording", "繼續錄影") : L10n.t("Pause Recording", "暫停錄影")
        pauseItem?.image = Self.menuSymbol(recordingPaused ? "play.circle" : "pause.circle")
        recordingClock?.invalidate()
        recordingClock = nil
        // In class: how long it has been going on, next to the icon. During a
        // recording its own time stands there, and the class time in the menu.
        let classTime = classSession?.minutes.map(ClassSession.text(minutes:))
        classItem?.badge = classTime.map { NSMenuItemBadge(string: $0) }
        guard isRecording else {
            button.image = Self.menuBarIcon()
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
            button.title = classTime.map { " " + $0 } ?? (button.image == nil ? "TeachLens" : "")
            button.imagePosition = button.image == nil ? .noImage : classTime == nil ? .imageOnly : .imageLeading
            button.contentTintColor = classSession?.inClass == true ? .systemGreen : nil
            statusItem.length = classTime == nil && button.image != nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
            return
        }
        button.image = Self.recordingIcon(paused: recordingPaused, voice: voice)
        button.contentTintColor = nil
        button.imagePosition = .imageLeading
        // Digits of one width, so the icons beside it stay put.
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        statusItem.length = NSStatusItem.variableLength
        showRecordingTime()
        guard !recordingPaused else { return }
        let clock = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.showRecordingTime() }
        }
        RunLoop.main.add(clock, forMode: .common)
        recordingClock = clock
    }

    /// The record or pause sign, followed by a crossed-out microphone while the
    /// teacher's voice isn't recorded.
    static func recordingIcon(paused: Bool, voice: Bool) -> NSImage {
        var signs = [paused ? "pause.circle.fill" : "record.circle.fill"]
        if !voice { signs.append("mic.slash.fill") }
        let glyph = menuBarIconGlyph
        let image = NSImage(size: NSSize(width: glyph * CGFloat(signs.count) + CGFloat(signs.count - 1) * 3, height: glyph),
                            flipped: false) { _ in
            for (index, name) in signs.enumerated() {
                let color: NSColor = index > 0 || paused ? .systemOrange : .systemRed
                let config = NSImage.SymbolConfiguration(pointSize: glyph, weight: .regular)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
                guard let sign = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(config) else { continue }
                let scale = min(glyph / sign.size.width, glyph / sign.size.height)
                let size = NSSize(width: sign.size.width * scale, height: sign.size.height * scale)
                sign.draw(in: NSRect(x: CGFloat(index) * (glyph + 3) + (glyph - size.width) / 2, y: (glyph - size.height) / 2,
                                     width: size.width, height: size.height))
            }
            return true
        }
        let state = paused ? L10n.t("Recording paused", "錄影已暫停") : L10n.t("Recording", "錄影中")
        image.accessibilityDescription = voice ? state
            : state + L10n.t(", without your voice", "，沒有錄到你的聲音")
        return image
    }

    private func showRecordingTime() {
        guard let button = statusItem?.button, let elapsed = recordingElapsed?() else { return }
        let text = " " + RecordingTimeline.text(elapsed)
        if button.title != text { button.title = text }
    }

    private func updateKeepAwake() {
        if isRecording || classSession?.inClass == true {
            keepAwake.begin(reason: "TeachLens class or recording")
        } else {
            keepAwake.end()
        }
    }

    /// The menu-bar menu, kept short: the class switch, course modes and the
    /// toolbar on top, every tool in one Tools submenu, then Check & Test,
    /// Settings and Quit.
    private func makeStatusItem(controller: AppController, courseModes: CourseModeController) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Intentionally no autosaveName: persisting an absolute menu-bar slot makes
        // AppKit re-assert that position on every relaunch/relayout, which fights
        // menu-bar managers like Bartender and Ice. Users can still Command-drag it.
        if let button = item.button {
            if let image = Self.menuBarIcon() {
                button.image = image
            } else {
                button.title = "TeachLens"
            }
            // The icon alone has no name for VoiceOver.
            button.setAccessibilityLabel("TeachLens")
        }

        let menu = NSMenu()

        let stopItem = NSMenuItem(title: L10n.t("Stop Recording", "停止錄影"),
                                  action: #selector(AppController.toggleRecording), keyEquivalent: "")
        stopItem.image = Self.menuSymbol("stop.circle")
        let pauseItem = NSMenuItem(title: "", action: #selector(AppController.togglePauseRecording), keyEquivalent: "")
        self.pauseItem = pauseItem
        let noVoiceItem = NSMenuItem(title: L10n.t("Your voice isn’t being recorded", "沒有錄到你的聲音"), action: nil, keyEquivalent: "")
        noVoiceItem.image = Self.menuSymbol("mic.slash")
        self.noVoiceItem = noVoiceItem
        recordingItems = [stopItem, pauseItem, noVoiceItem, .separator()]
        for item in recordingItems {
            item.target = controller
            item.isHidden = true
            menu.addItem(item)
        }

        let classItem = NSMenuItem(title: "", action: #selector(toggleClass(_:)), keyEquivalent: "")
        classItem.target = self
        self.classItem = classItem
        menu.addItem(classItem)
        let classRecordItem = NSMenuItem(title: L10n.t("Save Last Class…", "儲存上一堂課的紀錄…"),
                                         action: #selector(saveClassRecord(_:)), keyEquivalent: "")
        classRecordItem.target = self
        classRecordItem.image = Self.menuSymbol("tray.and.arrow.down")
        self.classRecordItem = classRecordItem
        updateClassRecordItem()
        menu.addItem(classRecordItem)

        let modesItem = NSMenuItem(title: L10n.t("Course Mode", "課程模式"), action: nil, keyEquivalent: "")
        modesItem.image = Self.menuSymbol("square.stack")
        modesItem.submenu = courseModes.makeMenu()
        courseModes.menuItem = modesItem
        menu.addItem(modesItem)

        let graphicalItem = NSMenuItem(title: L10n.t("Floating Toolbar", "圖形工具列"),
                                       action: #selector(toggleGraphicalTools(_:)), keyEquivalent: "")
        graphicalItem.target = self
        graphicalItem.image = Self.menuSymbol("square.grid.2x2")
        graphicalItem.state = UserDefaults.standard.bool(forKey: GraphicalTools.preference) ? .on : .off
        self.graphicalItem = graphicalItem
        menu.addItem(graphicalItem)
        menu.addItem(.separator())

        // Every tool, with its options, in one submenu.
        let tools = NSMenu(title: L10n.t("Tools", "工具"))
        let skipped: Set<Selector> = [#selector(AppController.showSettings), #selector(AppController.quit)]
        toolShortcuts = []
        for entry in Self.statusMenuEntries() {
            if let action = entry.action, skipped.contains(action) { continue }
            if entry.isSeparator {
                if tools.items.last?.isSeparatorItem == false { tools.addItem(.separator()) }
                continue
            }
            let menuItem = NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: entry.keyEquivalent)
            menuItem.image = Self.menuSymbol(entry.symbol)
            menuItem.target = controller
            tools.addItem(menuItem)
            if let shortcut = entry.shortcut { toolShortcuts.append((menuItem, shortcut)) }
        }
        if tools.items.last?.isSeparatorItem == true { tools.removeItem(at: tools.items.count - 1) }

        // Keystroke overlay: the toggle shows a checkmark via the keystroke
        // controller's menu validation, followed by its options submenu.
        if let index = tools.items.firstIndex(where: { $0.action == #selector(AppController.toggleKeystrokes) }) {
            let toggleItem = tools.items[index]
            toggleItem.target = controller.keystrokeController
            toggleItem.action = #selector(KeystrokeController.toggle)
            let optionsItem = NSMenuItem(title: L10n.t("Keystroke Options", "按鍵顯示選項"), action: nil, keyEquivalent: "")
            optionsItem.image = Self.menuSymbol("slider.horizontal.3")
            optionsItem.submenu = controller.keystrokeController.makeMenu()
            tools.insertItem(optionsItem, at: index + 1)
        }
        if let index = tools.items.firstIndex(where: { $0.action == #selector(AppController.toggleWhiteboard) }),
           let whiteboard = whiteboardController {
            tools.items[index].target = whiteboard
            tools.items[index].action = #selector(WhiteboardController.toggle)
        }
        if let index = tools.items.firstIndex(where: { $0.action == #selector(AppController.toggleCaptions) }) {
            let toggleItem = tools.items[index]
            toggleItem.target = controller.captionController
            toggleItem.action = #selector(CaptionController.toggle)
            let optionsItem = NSMenuItem(title: L10n.t("Caption Options", "字幕選項"), action: nil, keyEquivalent: "")
            optionsItem.image = Self.menuSymbol("slider.horizontal.3")
            optionsItem.submenu = controller.captionController.makeMenu()
            tools.insertItem(optionsItem, at: index + 1)
        }
        if let index = tools.items.firstIndex(where: { $0.action == #selector(AppController.toggleSpotlight) }) {
            let toggleItem = tools.items[index]
            toggleItem.target = controller.spotlightController
            toggleItem.action = #selector(SpotlightController.toggleSpotlight)
            let optionsItem = NSMenuItem(title: L10n.t("Spotlight Options", "聚光燈選項"), action: nil, keyEquivalent: "")
            optionsItem.image = Self.menuSymbol("slider.horizontal.3")
            optionsItem.submenu = controller.spotlightController.makeMenu()
            tools.insertItem(optionsItem, at: index + 1)
        }
        let toolsItem = NSMenuItem(title: L10n.t("Tools", "工具"), action: nil, keyEquivalent: "")
        toolsItem.image = Self.menuSymbol("wrench.and.screwdriver")
        toolsItem.submenu = tools
        tools.delegate = self
        menu.addItem(toolsItem)
        let clipboardItem = NSMenuItem(title: L10n.t("Clipboard", "剪貼簿"), action: nil, keyEquivalent: "")
        clipboardItem.image = Self.menuSymbol("doc.on.clipboard")
        clipboardItem.submenu = clipboardMenu.makeMenu()
        menu.addItem(clipboardItem)
        menu.addItem(.separator())

        let checkItem = NSMenuItem(title: L10n.t("Check & Test…", "總覽與測試…"),
                                   action: #selector(openCheckAndTest(_:)), keyEquivalent: "")
        checkItem.target = self
        checkItem.image = Self.menuSymbol("checkmark.shield")
        menu.addItem(checkItem)
        let settingsItem = NSMenuItem(title: L10n.t("Settings…", "設定…"),
                                      action: #selector(AppController.showSettings), keyEquivalent: ",")
        settingsItem.target = controller
        settingsItem.image = Self.menuSymbol("gearshape")
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: L10n.t("Quit TeachLens", "結束 TeachLens"), action: #selector(AppController.quit),
                                  keyEquivalent: "q")
        quitItem.target = controller
        quitItem.image = Self.menuSymbol("power")
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
        classStateChanged(classSession?.inClass ?? false)
        return item
    }

    /// Control+Option+Command+H: hide everything students can see at once, and
    /// bring it back on the second press. Captions keep listening, and a course
    /// mode chosen meanwhile shows up when the overlays come back.
    private func toggleHideOverlays(keystrokes: KeystrokeController, spotlight: SpotlightController,
                                    captions: CaptionController) {
        overlaysHidden.toggle()
        keystrokes.setHidden(overlaysHidden)
        spotlight.setSuspended(overlaysHidden)
        captions.setHidden(overlaysHidden)
        setPictureHidden?(overlaysHidden)
        if !overlaysHidden {
            GlassToast.shared.show(symbol: "eye", title: L10n.t("Overlays back", "已恢復畫面提示"))
        } else {
            let settings = UserDefaultsSettingsStore().load()
            let keys = HotkeyConflicts.displayString(keyCode: settings.hideOverlaysHotKeyCode,
                                                     modifiers: settings.hideOverlaysHotKeyModifiers)
            GlassToast.shared.show(symbol: "eye.slash", title: L10n.t("All overlays hidden", "已隱藏所有畫面提示"),
                                   message: L10n.t("Press \(keys) again to bring them back.", "再按 \(keys) 恢復。")
                                       + (captions.isRunning ? L10n.t(" Captions keep listening.", "字幕仍在收音。") : ""))
        }
    }

    /// When a recording ends with captions collected during it, offer the
    /// matching .srt right away instead of a trip to Settings.
    private func offerCaptionExport(_ captions: CaptionController?) {
        Task { @MainActor [weak captions] in
            // Let the save dialog and the caption bookkeeping settle first.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let captions, captions.hasCaptionsForLastRecording else { return }
            GlassToast.shared.show(
                symbol: "captions.bubble",
                title: L10n.t("Captions for this recording", "這段錄影有字幕"),
                message: L10n.t("Save them as an .srt file next to the video.", "可存成 .srt 字幕檔，與影片一起使用。"),
                action: GlassToast.Action(title: L10n.t("Export", "匯出")) { [weak captions] in
                    captions?.exportLastRecording()
                },
                duration: 8)
        }
    }

    @objc private func toggleClass(_ sender: NSMenuItem) {
        classSession?.toggle()
    }

    @objc private func saveClassRecord(_ sender: NSMenuItem) {
        classSession?.lastRecord?.save()
    }

    private func updateClassRecordItem() {
        classRecordItem?.isHidden = classSession?.lastRecord == nil
    }

    @objc private func openCheckAndTest(_ sender: NSMenuItem) {
        appController?.openSettingsPane("Check")
    }

    /// Menu title and menu-bar tint follow the class state: green while in class.
    private func classStateChanged(_ inClass: Bool) {
        classItem?.title = inClass ? L10n.t("End Class", "下課") : L10n.t("Start Class", "開始上課")
        classItem?.image = Self.menuSymbol(inClass ? "stop.circle" : "play.circle")
        updateRecordingIndicator()
        updateKeepAwake()
    }

    @objc private func toggleGraphicalTools(_ sender: NSMenuItem) {
        setGraphicalTools(sender.state != .on)
    }

    /// Shows or hides the floating toolbar and remembers the choice.
    func setGraphicalTools(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: GraphicalTools.preference)
        graphicalItem?.state = enabled ? .on : .off
        graphicalTools?.setVisible(enabled)
    }

    /// Menu icons are made once and reused across menu rebuilds (language
    /// changes rebuild the menu).
    private static var menuSymbolCache: [String: NSImage] = [:]

    static func menuSymbol(_ name: String?) -> NSImage? {
        guard let name else { return nil }
        if let cached = menuSymbolCache[name] { return cached }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        menuSymbolCache[name] = image
        return image
    }

    /// A single status-bar menu entry (or a separator when `action` is nil).
    struct StatusMenuEntry {
        let title: String
        let action: Selector?
        let keyEquivalent: String
        /// The SF Symbol shown beside the title; the same one Graphical Mode uses.
        let symbol: String?
        /// The name of its shortcut in `HotkeyConflicts`.
        let shortcut: String?

        var isSeparator: Bool { action == nil }

        static let separator = StatusMenuEntry(title: "", action: nil, keyEquivalent: "")

        init(title: String, action: Selector?, keyEquivalent: String, symbol: String? = nil, shortcut: String? = nil) {
            self.title = title
            self.action = action
            self.keyEquivalent = keyEquivalent
            self.symbol = symbol
            self.shortcut = shortcut
        }
    }

    /// The status-bar menu. It broadly follows the Windows ZoomIt tray order
    /// (Options first, then the modes, then Quit), with
    /// Panorama Capture as a macOS-only addition after Record and the Break
    /// Timer placed at the end of the mode group (below Panorama Capture).
    static func statusMenuEntries() -> [StatusMenuEntry] {
        [
            StatusMenuEntry(title: L10n.t("Settings…", "設定…"), action: #selector(AppController.showSettings), keyEquivalent: ",", symbol: "gearshape"),
            .separator,
            StatusMenuEntry(title: L10n.t("Draw", "畫筆"), action: #selector(AppController.activateDrawWithoutZoom), keyEquivalent: "", symbol: "pencil.tip", shortcut: "Draw"),
            StatusMenuEntry(title: L10n.t("Draw on Live Screen", "即時標註"), action: #selector(AppController.toggleLiveInk), keyEquivalent: "", symbol: "scribble.variable", shortcut: "Live Drawing"),
            StatusMenuEntry(title: L10n.t("Static Zoom", "靜態放大"), action: #selector(AppController.activateStaticZoom), keyEquivalent: "", symbol: "plus.magnifyingglass", shortcut: "Static Zoom"),
            StatusMenuEntry(title: L10n.t("Live Zoom", "即時放大"), action: #selector(AppController.activateLiveZoom), keyEquivalent: "", symbol: "dot.viewfinder", shortcut: "Live Zoom"),
            StatusMenuEntry(title: L10n.t("Screenshot", "截圖"), action: #selector(AppController.captureRegion), keyEquivalent: "", symbol: "camera.viewfinder", shortcut: "Snip"),
            StatusMenuEntry(title: L10n.t("Get Text and QR Codes", "擷取文字與 QR 碼"), action: #selector(AppController.recognizeText), keyEquivalent: "", symbol: "text.viewfinder", shortcut: "OCR Snip"),
            StatusMenuEntry(title: L10n.t("Record Screen", "錄製螢幕"), action: #selector(AppController.toggleRecording), keyEquivalent: "", symbol: "record.circle", shortcut: "Record Screen"),
            StatusMenuEntry(title: L10n.t("Panorama Capture", "長截圖"), action: #selector(AppController.startPanorama), keyEquivalent: "", symbol: "rectangle.split.1x2", shortcut: "Panorama"),
            StatusMenuEntry(title: L10n.t("Mirror Window", "鏡像視窗"), action: #selector(AppController.toggleDemoMirror), keyEquivalent: "", symbol: "rectangle.on.rectangle", shortcut: "DemoMirror"),
            StatusMenuEntry(title: L10n.t("Break Timer", "休息計時器"), action: #selector(AppController.toggleBreakTimer), keyEquivalent: "", symbol: "timer", shortcut: "Break Timer"),
            StatusMenuEntry(title: L10n.t("Show Keystrokes", "顯示按鍵"), action: #selector(AppController.toggleKeystrokes), keyEquivalent: "", symbol: "command", shortcut: "Show Keystrokes"),
            StatusMenuEntry(title: L10n.t("Spotlight", "聚光燈"), action: #selector(AppController.toggleSpotlight), keyEquivalent: "", symbol: "lightbulb", shortcut: "Spotlight"),
            StatusMenuEntry(title: L10n.t("Live Captions", "即時字幕"), action: #selector(AppController.toggleCaptions), keyEquivalent: "", symbol: "captions.bubble", shortcut: "Live Captions"),
            StatusMenuEntry(title: L10n.t("Whiteboard", "白板"), action: #selector(AppController.toggleWhiteboard), keyEquivalent: "", symbol: "rectangle.and.pencil.and.ellipsis", shortcut: "Whiteboard"),
            .separator,
            StatusMenuEntry(title: L10n.t("Quit TeachLens", "結束 TeachLens"), action: #selector(AppController.quit), keyEquivalent: "q", symbol: "power")
        ]
    }

    /// Loads the bundled black template version of the Windows ZoomIt icon and
    /// sizes it for the menu bar. As a template image it is tinted by the system
    /// (black on a light menu bar, white on a dark one).
    private static func menuBarIcon() -> NSImage? {
        guard let source = loadTeachLensIcon() else { return nil }
        return Self.menuBarImage(from: source)
    }

    /// The square point size of the menu-bar item's image slot.
    static let menuBarIconCanvas: CGFloat = 18
    /// The glyph is drawn smaller than the canvas so TeachLens's icon carries the
    /// same interior padding as system menu-bar icons; a full-bleed image made
    /// it look oversized and misaligned next to them.
    static let menuBarIconGlyph: CGFloat = 15

    /// Renders `source` centered inside a padded, square template image so it
    /// matches the size and vertical alignment of other menu-bar icons.
    static func menuBarImage(from source: NSImage) -> NSImage {
        let canvas = NSSize(width: menuBarIconCanvas, height: menuBarIconCanvas)
        let image = NSImage(size: canvas)
        image.lockFocus()
        let rect = NSRect(
            x: (canvas.width - menuBarIconGlyph) / 2,
            y: (canvas.height - menuBarIconGlyph) / 2,
            width: menuBarIconGlyph,
            height: menuBarIconGlyph
        )
        source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        image.isTemplate = true
        return image
    }

    private static func loadTeachLensIcon() -> NSImage? {
        TeachLensAppIcon.loadTemplateIcon()
    }
}

extension AppDelegate: NSMenuDelegate {
    /// The Tools submenu opens: show the shortcuts as they are set now. They are
    /// badges, not key equivalents: the global shortcut does the work, and a
    /// menu that also reacted to the keys would switch a tool twice.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        let keys = Dictionary(HotkeyConflicts.registeredShortcuts(app: UserDefaultsSettingsStore().load())
            .map { ($0.name, HotkeyConflicts.displayString(keyCode: $0.keyCode, modifiers: $0.modifiers)) },
            uniquingKeysWith: { first, _ in first })
        for (item, name) in toolShortcuts {
            item.badge = keys[name].map { NSMenuItemBadge(string: $0) }
            if item.action == #selector(AppController.toggleLiveInk) { item.state = LiveInk.isShowing ? .on : .off }
        }
    }
}
