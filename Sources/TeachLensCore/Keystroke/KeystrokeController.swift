import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Owns the keystroke feature: the event tap, the Keyviz-style state machine,
/// the click-through overlay panel and the status-menu submenu.
@MainActor
final class KeystrokeController: NSObject, NSMenuItemValidation {
    private let store: KeystrokeSettingsStore
    private(set) var settings: KeystrokeSettings
    private var engine: KeystrokeEngine
    private let model: KeystrokeOverlayModel
    private var tap: KeystrokeTap?
    private var panel: NSPanel?
    private var clicks: ClickEffectView?
    private var timer: Timer?
    /// The panel's screen in CoreGraphics global coordinates (top-left origin).
    private var screenFrame: CGRect = .zero
    private var didShowPermissionHint = false
    private var permissionRetryTimer: Timer?

    /// Called after the toggle hotkey changes so global hotkeys can re-register.
    var onHotkeyChange: (() -> Void)?
    /// Called after any setting changes (captions keep clear of the pills).
    var onSettingsChange: ((KeystrokeSettings) -> Void)?
    /// True while macOS secure input (a password field) is active: nothing is
    /// shown, so typed passwords can never reach the screen.
    private(set) var pausedForSecureInput = false
    /// Reports whether Control is the only key held (for the shortcut card).
    var onControlAlone: ((Bool) -> Void)?
    private var controlAlone = false
    /// While the keystroke display is off, this listens to the modifier keys
    /// alone so the hold-⌃ shortcut card still works.
    private lazy var modifierTap = KeystrokeTap(modifiersOnly: true) { [weak self] input in
        self?.handleModifiers(input)
    }
    /// Out of sight because of "hide all overlays". Not a setting: quitting
    /// while hidden must not leave the feature switched off.
    private(set) var hidden = false
    private var displayObservers: [NSObjectProtocol] = []
    /// While the Check & Test demo plays, held keys are made up and must not
    /// be compared with the real keyboard.
    private var demoEndsAt: TimeInterval = 0

    init(store: KeystrokeSettingsStore = KeystrokeSettingsStore()) {
        self.store = store
        let settings = store.load()
        self.settings = settings
        self.engine = KeystrokeEngine(config: settings.engineConfig)
        self.model = KeystrokeOverlayModel(settings: settings)
        super.init()
        self.tap = KeystrokeTap { [weak self] input in
            self?.handle(input)
        }
        self.tap?.onInterrupted = { [weak self] in self?.releaseStuckInput(heldFor: 0) }
        // A projector plugged in or a new resolution moves everything, so the
        // rings and pills are placed again on the screen as it is now.
        displayObservers = [PresentationDisplay.didChange, NSApplication.didChangeScreenParametersNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.panel != nil, let screen = PresentationDisplay.screen() else { return }
                    self.moveToScreen(screen)
                }
            }
        }
    }

    var isActive: Bool { tap?.isRunning ?? false }

    func start() {
        if settings.enabled {
            // At launch, rely on the system prompt only; a second modal alert
            // on top of it (and the first-launch Settings window) is noise.
            activate(promptForPermission: true, showHint: false)
        }
        updateModifierTap()
        // If Input Monitoring is granted while TeachLens is running, start
        // listening without requiring the menu toggle.
        let retry = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isActive else { return }
                let wanted = self.settings.enabled && !self.hidden
                guard wanted || !self.modifierTap.isRunning, InputMonitoringPermission.isGranted else { return }
                if wanted {
                    self.activate(promptForPermission: false, showHint: false)
                } else {
                    self.updateModifierTap()
                }
            }
        }
        retry.tolerance = 1
        RunLoop.main.add(retry, forMode: .common)
        permissionRetryTimer = retry
    }

    func stop() {
        deactivate()
        modifierTap.stop()
    }

    @objc func toggle() {
        if hidden, settings.enabled {
            setHidden(false)
        } else {
            update { $0.enabled.toggle() }
        }
    }

    /// Takes the keystrokes off the screen and back without touching the setting.
    func setHidden(_ value: Bool) {
        guard value != hidden else { return }
        hidden = value
        guard settings.enabled else { return }
        if value {
            deactivate()
        } else {
            activate(promptForPermission: false)
        }
    }

    /// The overlay's observable state, for the Settings pane.
    var observableModel: KeystrokeOverlayModel { model }

    func update(_ change: (inout KeystrokeSettings) -> Void) {
        let old = settings
        change(&settings)
        guard settings != old else { return }
        store.save(settings)
        engine.config = settings.engineConfig
        model.settings = settings
        publish()
        if old.enabled != settings.enabled {
            if settings.enabled {
                hidden = false
                didShowPermissionHint = false
                activate(promptForPermission: true)
            } else {
                deactivate()
            }
        }
        if old.toggleKeyCode != settings.toggleKeyCode || old.toggleModifiers != settings.toggleModifiers {
            onHotkeyChange?()
        }
        onSettingsChange?(settings)
    }

    // MARK: Activation

    private func activate(promptForPermission: Bool, showHint: Bool = true) {
        if !InputMonitoringPermission.isGranted && promptForPermission {
            InputMonitoringPermission.request()
        }
        guard let tap, tap.start() else {
            if showHint { showPermissionHintOnce() }
            return
        }
        updateModifierTap()
        ensurePanel()
        updateTimer()
        TeachingState.changed()
    }

    private func deactivate() {
        tap?.stop()
        timer?.invalidate()
        timer = nil
        engine.reset()
        setControlAlone(false)
        model.groups = []
        clicks?.clear()
        panel?.orderOut(nil)
        updateModifierTap()
        TeachingState.changed()
    }

    /// Runs the modifier listener only while the full one is off.
    private func updateModifierTap() {
        if isActive {
            modifierTap.stop()
        } else if InputMonitoringPermission.isGranted {
            modifierTap.start()
        }
    }

    private func handleModifiers(_ input: KeystrokeInput) {
        guard !isActive, let flags = input.flags else { return }
        setControlAlone(KeyCodeMap.modifiers(in: flags) == [KeyName.controlLeft])
    }

    private func showPermissionHintOnce() {
        guard !didShowPermissionHint else { return }
        didShowPermissionHint = true
        let alert = NSAlert()
        alert.messageText = L10n.t("Allow Input Monitoring to show keystrokes", "顯示按鍵需要「輸入監控」權限")
        alert.informativeText = L10n.t(
            "TeachLens only listens to which keys you press; it never changes or records your input. Turn on TeachLens in System Settings ▸ Privacy & Security ▸ Input Monitoring, then quit and reopen TeachLens.",
            "TeachLens 只會讀取你按了哪些鍵，不會修改或記錄輸入內容。請到「系統設定 ▸ 隱私權與安全性 ▸ 輸入監控」開啟 TeachLens，再結束並重新打開。"
        )
        alert.addButton(withTitle: L10n.t("Open Input Monitoring Settings…", "打開輸入監控設定…"))
        alert.addButton(withTitle: L10n.t("Not Now", "稍後"))
        if let icon = TeachLensAppIcon.standardIcon() {
            alert.icon = icon
        }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            InputMonitoringPermission.openSettings()
        }
    }

    // MARK: Test center

    /// The demo sequence used by Settings ▸ Check & Test: ⌘C, ⇧⌘4, ⌘Z ×3.
    /// Times are seconds from the start.
    static let demoSequence: [(TimeInterval, KeystrokeInput.Kind)] = [
        (0.0, .keyDown(name: KeyName.metaLeft)), (0.15, .keyDown(name: "KeyC")),
        (0.30, .keyUp(name: "KeyC")), (0.45, .keyUp(name: KeyName.metaLeft)),
        (1.4, .keyDown(name: KeyName.shiftLeft)), (1.5, .keyDown(name: KeyName.metaLeft)),
        (1.65, .keyDown(name: "Num4")), (1.8, .keyUp(name: "Num4")),
        (1.9, .keyUp(name: KeyName.metaLeft)), (1.95, .keyUp(name: KeyName.shiftLeft)),
        (3.0, .keyDown(name: KeyName.metaLeft)),
        (3.15, .keyDown(name: "KeyZ")), (3.25, .keyUp(name: "KeyZ")),
        (3.45, .keyDown(name: "KeyZ")), (3.55, .keyUp(name: "KeyZ")),
        (3.75, .keyDown(name: "KeyZ")), (3.85, .keyUp(name: "KeyZ")),
        (4.0, .keyUp(name: KeyName.metaLeft)),
    ]

    /// Plays the demo through the real HUD. Needs no Input Monitoring, so the
    /// HUD can be checked and screenshotted on any Mac.
    func playDemo() {
        ensurePanel()
        demoEndsAt = Self.now() + (Self.demoSequence.last?.0 ?? 0) + 0.5
        updateTimer()
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let x = Double(mouse.x), y = Double(primaryHeight - mouse.y)
        for (delay, kind) in Self.demoSequence {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                self?.handle(KeystrokeInput(kind: kind, x: x, y: y))
            }
        }
    }

    /// The display groups the demo produces, for self-tests.
    /// The combination on screen at the end of each step of the demo (a
    /// pause of more than half a second ends a step), for self-tests.
    static func demoGroups() -> [KeystrokeDisplayGroup] {
        var engine = KeystrokeEngine(config: KeystrokeEngineConfig())
        var shown: [KeystrokeDisplayGroup] = []
        for (index, step) in demoSequence.enumerated() {
            switch step.1 {
            case .keyDown(let name): engine.keyDown(name, at: step.0)
            case .keyUp(let name): engine.keyUp(name, at: step.0)
            default: break
            }
            let next = index + 1 < demoSequence.count ? demoSequence[index + 1].0 : .infinity
            if next - step.0 > 0.5, let group = engine.groups.last {
                shown.append(KeystrokeDisplayGroup.make(from: group))
            }
        }
        return shown
    }

    /// Ticks ten times a second while something is held or shown, and twice a
    /// second otherwise (only to notice password fields).
    private func updateTimer() {
        let busy = !engine.groups.isEmpty || !engine.pressedKeys.isEmpty || !model.groups.isEmpty || clicks?.isPressing == true
        if !busy, !isActive, Self.now() >= demoEndsAt {
            timer?.invalidate()
            timer = nil
            return
        }
        let interval: TimeInterval = busy ? 0.1 : 0.5
        if let timer, timer.isValid, timer.timeInterval == interval { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        timer.tolerance = busy ? 0.01 : 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        updateSecureInputPause()
        releaseStuckInput()
        updateControlAlone()
        if !pausedForSecureInput {
            engine.tick(at: Self.now())
            // Visibility also changes without the groups changing (a held modifier
            // crossing its show delay), so always re-check; publish() skips no-ops.
            if !engine.groups.isEmpty || !model.groups.isEmpty { publish() }
        }
        updateTimer()
    }

    /// Compares what the engine thinks is held with the real keyboard and
    /// mouse, and lets go of anything whose release was missed.
    private func releaseStuckInput(heldFor minimum: TimeInterval = 0.5) {
        guard Self.now() >= demoEndsAt else { return }
        let buttons = NSEvent.pressedMouseButtons
        if buttons == 0 { clicks?.releaseAll(heldFor: minimum) }
        guard !engine.pressedKeys.isEmpty else { return }
        engine.releaseStuckKeys(at: Self.now(), heldFor: minimum) { KeyCodeMap.isHeld($0, mouseButtons: buttons) }
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: Input

    /// Pauses the HUD while a password field has secure input on, and says
    /// so once when "Every key" is chosen (the case where it matters).
    private func updateSecureInputPause() {
        let secure = IsSecureEventInputEnabled()
        guard secure != pausedForSecureInput else { return }
        pausedForSecureInput = secure
        if secure {
            engine.reset()
            model.groups = []
            if settings.filter == .none {
                GlassToast.shared.show(symbol: "lock.fill",
                                       title: L10n.t("Password field — keystrokes paused", "密碼輸入中，已暫停顯示按鍵"),
                                       message: L10n.t("They come back when you leave the field.", "離開密碼欄位後會自動恢復。"))
            }
        }
    }

    private func handle(_ input: KeystrokeInput) {
        // Clicks give no password away, so their rings keep working while a
        // password field pauses the pills.
        showClick(input)
        if case .keyDown = input.kind { updateSecureInputPause() }
        if !pausedForSecureInput { showKeys(input) }
        updateTimer()
    }

    private func showKeys(_ input: KeystrokeInput) {
        let now = Self.now()
        let heldBefore = engine.pressedKeys
        switch input.kind {
        case .keyDown(let name):
            followPointer(x: input.x, y: input.y)
            // A modifier's own press already says which side it is.
            if !KeyName.modifiers.contains(name) { syncModifiers(input, at: now) }
            engine.keyDown(name, at: now)
        case .keyUp(let name):
            engine.keyUp(name, at: now)
        case .mouseDown(let button):
            syncModifiers(input, at: now)
            engine.mouseDown(button, x: input.x, y: input.y, at: now)
        case .mouseUp(let button):
            engine.mouseUp(button, at: now)
        case .mouseDragged:
            // Sent up to a thousand times a second; only the moment a press
            // turns into a drag changes anything.
            let wasDragging = engine.dragging
            engine.mouseMoved(x: input.x, y: input.y, at: now)
            if engine.dragging == wasDragging { return }
        case .scroll(let deltaY):
            syncModifiers(input, at: now)
            engine.scroll(deltaY: deltaY, at: now)
            if engine.pressedKeys == heldBefore { return }
        }
        updateControlAlone()
        publish()
    }

    /// Tells the shortcut card when ⌃ is held by itself, and when it no longer is.
    private func updateControlAlone() {
        guard isActive else { return }
        let pressed = engine.pressedKeys
        setControlAlone(pressed.count == 1 && (pressed[0] == KeyName.controlLeft || pressed[0] == KeyName.controlRight))
    }

    private func setControlAlone(_ alone: Bool) {
        guard alone != controlAlone else { return }
        controlAlone = alone
        onControlAlone?(alone)
    }

    private func syncModifiers(_ input: KeystrokeInput, at now: TimeInterval) {
        guard let flags = input.flags, now >= demoEndsAt else { return }
        engine.syncModifiers(KeyCodeMap.modifiers(in: flags), at: now)
    }

    private func publish() {
        let custom = settings.customShortcuts
        let groups = engine.visibleGroups(at: Self.now()).map { KeystrokeDisplayGroup.make(from: $0, custom: custom) }
        if groups != model.groups {
            model.groups = groups
        }
    }

    // MARK: Clicks

    private enum ClickTarget { case ordinary, canvas, tool }

    private func showClick(_ input: KeystrokeInput) {
        switch input.kind {
        case .mouseDown(let button):
            followPointer(x: input.x, y: input.y)
            // With a fixed shared screen, clicks on the other display are not shown.
            guard settings.showClickRipples, let clicks, screenFrame.contains(CGPoint(x: input.x, y: input.y)) else { return }
            let target = Self.clickTarget(x: input.x, y: input.y)
            if target == .tool { return }
            clicks.press(button, at: panelPoint(input),
                         color: button == KeyName.mouseLeft ? ClickEffectView.primaryColor : ClickEffectView.secondaryColor,
                         scale: CGFloat(min(max(settings.scale, 0.8), 2)), followsPointer: target == .ordinary)
        case .mouseDragged:
            guard let clicks, clicks.isPressing else { return }
            followPointer(x: input.x, y: input.y)
            clicks.move(to: panelPoint(input))
        case .mouseUp(let button):
            clicks?.release(button)
        case .keyDown, .keyUp, .scroll:
            break
        }
    }

    /// An event's position in the panel (bottom-left origin).
    private func panelPoint(_ input: KeystrokeInput) -> CGPoint {
        CGPoint(x: input.x - screenFrame.minX, y: screenFrame.maxY - input.y)
    }

    /// What a click lands on. TeachLens's own tools (the floating toolbar, the
    /// draw and zoom overlays, region selection) get no ring: students can't
    /// see the toolbar, and a ring around the pen would hide the stroke.
    private static func clickTarget(x: Double, y: Double) -> ClickTarget {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let point = NSPoint(x: x, y: primaryHeight - y)
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number) else { return .ordinary }
        if window.sharingType == .none || window.level.rawValue >= NSWindow.Level.screenSaver.rawValue { return .tool }
        let hit = window.contentView?.hitTest(window.convertPoint(fromScreen: point))
        return hit is WhiteboardCanvasView ? .canvas : .ordinary
    }

    // MARK: Panel

    /// The screen frame in CoreGraphics global coordinates (top-left origin).
    private static func cgFrame(of screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let f = screen.frame
        return CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
    }

    private func followPointer(x: Double, y: Double) {
        let point = CGPoint(x: x, y: y)
        if screenFrame.contains(point), panel != nil { return }
        // A chosen presentation display keeps the HUD where students look.
        if PresentationDisplay.fixedScreen != nil { return }
        guard let screen = NSScreen.screens.first(where: { Self.cgFrame(of: $0).contains(point) })
                ?? NSScreen.main else { return }
        moveToScreen(screen)
    }

    private func ensurePanel() {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.animationBehavior = .none
            // The pills (SwiftUI) and the click rings (Core Animation) share the
            // panel but not a view, so neither waits for the other.
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            let clicks = ClickEffectView(frame: content.bounds)
            let pills = NSHostingView(rootView: KeystrokeHUDView(model: model))
            for view: NSView in [pills, clicks] as [NSView] {
                view.frame = content.bounds
                view.autoresizingMask = [.width, .height]
                content.addSubview(view)
            }
            panel.contentView = content
            self.clicks = clicks
            self.panel = panel
        }
        if let screen = PresentationDisplay.screen() {
            moveToScreen(screen)
        }
        panel?.orderFrontRegardless()
    }

    private func moveToScreen(_ screen: NSScreen) {
        screenFrame = Self.cgFrame(of: screen)
        panel?.setFrame(screen.frame, display: true)
        panel?.orderFrontRegardless()
    }

    // MARK: Capture coordination

    /// The HUD window, to keep it out of zoom source captures.
    var windowNumberForCaptureExclusion: Int? {
        guard let panel, panel.isVisible else { return nil }
        return panel.windowNumber
    }

    private var cachedRecordingFrame: KeystrokeRecordingFrame?
    private var cachedRecordingKey: (groups: [KeystrokeDisplayGroup], settings: KeystrokeSettings, screen: CGRect)?

    /// Renders the current combinations for recordings made during live zoom,
    /// where the screen itself is not captured. Rendered with the opaque style (glass cannot be
    /// rasterized off-screen) and cached until the combinations change.
    func recordingFrame() -> KeystrokeRecordingFrame? {
        guard isActive, let panel, !model.groups.isEmpty else { return nil }
        let screen = panel.frame
        if let key = cachedRecordingKey, key.groups == model.groups, key.settings == settings, key.screen == screen {
            return cachedRecordingFrame
        }
        let s = CGFloat(min(max(settings.scale, 0.5), 3))
        let view = KeystrokeStackView(groups: model.groups, position: settings.position, scale: s, glass: .solid,
                                      showWindows: settings.windowsEquivalent, primary: settings.primaryPlatform)
            .padding(16 * s)
        let renderer = ImageRenderer(content: view)
        renderer.scale = panel.backingScaleFactor
        guard let image = renderer.cgImage else { return nil }
        let size = CGSize(
            width: CGFloat(image.width) / renderer.scale,
            height: CGFloat(image.height) / renderer.scale
        )
        let margin = CGFloat(settings.margin) - 16 * s
        let x: CGFloat
        switch settings.position {
        case .bottomLeft, .topLeft: x = screen.minX + margin
        case .bottomCenter, .topCenter: x = screen.midX - size.width / 2
        case .bottomRight, .topRight: x = screen.maxX - margin - size.width
        }
        let y = settings.position.isTop
            ? screen.maxY - margin - size.height
            : screen.minY + margin + CGFloat(settings.meetingInset)
        let frame = KeystrokeRecordingFrame(image: image, frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
        cachedRecordingFrame = frame
        cachedRecordingKey = (model.groups, settings, screen)
        return frame
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Keystrokes")
        func add(_ title: String, _ action: Selector, _ represented: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = represented
            menu.addItem(item)
        }
        add(L10n.t("Shortcuts Only", "只顯示快捷鍵"), #selector(toggleShortcutsOnly))
        add(L10n.t("Show Mouse Clicks", "顯示滑鼠點擊"), #selector(toggleMouseEvents))
        add(L10n.t("Click Ripples", "點擊漣漪"), #selector(toggleClickRipples))
        add(L10n.t("Keep History", "保留歷史"), #selector(toggleHistory))
        add(L10n.t("Windows Equivalents", "Windows 對照"), #selector(toggleWindowsEquivalent))
        menu.addItem(.separator())
        for platform in KeystrokePlatform.allCases {
            add(platform.title, #selector(setPrimaryPlatform(_:)), platform.rawValue)
        }
        menu.addItem(.separator())
        for position in KeystrokePosition.allCases {
            add(position.title, #selector(setPosition(_:)), position.rawValue)
        }
        menu.addItem(.separator())
        for glass in KeystrokeGlass.allCases {
            add(glass.title, #selector(setGlass(_:)), glass.rawValue)
        }
        menu.addItem(.separator())
        add(L10n.t("Larger", "放大"), #selector(increaseScale))
        add(L10n.t("Smaller", "縮小"), #selector(decreaseScale))
        return menu
    }

    @objc private func toggleShortcutsOnly() {
        if settings.filter != .none && !Self.confirmEveryKey() { return }
        update { $0.filter = $0.filter == .none ? .modifiers : .none }
    }

    /// Asks before showing every key: typed text becomes visible to everyone
    /// watching the screen.
    static func confirmEveryKey() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("Show every key you type?", "要顯示你打的每個字嗎？")
        alert.informativeText = L10n.t(
            "Everything you type, not just shortcuts, will appear on screen and in recordings. Turn it off before typing anything private while sharing your screen.",
            "不只快捷鍵，你打的每個字都會出現在畫面和錄影上。分享螢幕時要輸入私人內容前，請先切回「只顯示快捷鍵」。"
        )
        alert.addButton(withTitle: L10n.t("Show Every Key", "顯示每個鍵"))
        alert.addButton(withTitle: L10n.t("Cancel", "取消"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func toggleMouseEvents() {
        update { $0.showMouseEvents.toggle() }
    }

    @objc private func toggleClickRipples() {
        update { $0.showClickRipples.toggle() }
    }

    @objc func toggleWindowsEquivalent() {
        update { $0.windowsEquivalent.toggle() }
    }

    @objc private func setPrimaryPlatform(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let platform = KeystrokePlatform(rawValue: raw) else { return }
        update { $0.primaryPlatform = platform }
    }

    @objc private func toggleHistory() {
        update { $0.showHistory.toggle() }
        engine.clearGroups()
        publish()
    }

    @objc private func setPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let position = KeystrokePosition(rawValue: raw) else { return }
        update { $0.position = position }
    }

    @objc private func setGlass(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let glass = KeystrokeGlass(rawValue: raw) else { return }
        update { $0.glass = glass }
    }

    @objc private func increaseScale() {
        update { $0.scale = min(3, ($0.scale + 0.25)) }
    }

    @objc private func decreaseScale() {
        update { $0.scale = max(0.5, ($0.scale - 0.25)) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let raw = menuItem.representedObject as? String
        switch menuItem.action {
        case #selector(toggle):
            menuItem.state = settings.enabled ? .on : .off
        case #selector(toggleShortcutsOnly):
            menuItem.state = settings.filter == .none ? .off : .on
        case #selector(toggleMouseEvents):
            menuItem.state = settings.showMouseEvents ? .on : .off
        case #selector(toggleClickRipples):
            menuItem.state = settings.showClickRipples ? .on : .off
            // Ripples come from the same input listener as the keystroke pills.
            return settings.enabled
        case #selector(toggleHistory):
            menuItem.state = settings.showHistory ? .on : .off
        case #selector(toggleWindowsEquivalent):
            menuItem.state = settings.windowsEquivalent ? .on : .off
        case #selector(setPrimaryPlatform(_:)):
            menuItem.state = (menuItem.representedObject as? String) == settings.primaryPlatform.rawValue ? .on : .off
        case #selector(setPosition(_:)):
            menuItem.state = raw == settings.position.rawValue ? .on : .off
        case #selector(setGlass(_:)):
            menuItem.state = raw == settings.glass.rawValue ? .on : .off
        case #selector(increaseScale):
            return settings.scale < 3
        case #selector(decreaseScale):
            return settings.scale > 0.5
        default:
            break
        }
        return true
    }
}
