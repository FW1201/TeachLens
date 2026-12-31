import AppKit
import QuartzCore

/// Persisted spotlight and cursor-highlight preferences.
struct SpotlightSettings: Codable, Equatable, Sendable {
    /// Radius of the lit area around the pointer, in points.
    var radius: Double = 150
    /// Opacity of the dimmed area (0…0.9).
    var dimming: Double = 0.6
    /// Lit area shape: circle, or a wide rounded rectangle for lines of text.
    var shape: SpotlightShape = .circle
    /// A coloured ring that follows the pointer.
    var highlightEnabled = false
    var highlightDiameter: Double = 56
    var highlightColor: HighlightColor = .yellow
    /// Shaking the mouse briefly shows a large ring around the pointer.
    var shakeToFind = true
    /// Global toggle hotkey for the spotlight (default Control+Shift+0).
    var toggleKeyCode = 29
    var toggleModifiers: UInt = (1 << 18) | (1 << 17)

    init() {}

    private enum CodingKeys: String, CodingKey {
        case radius, dimming, shape, highlightEnabled, highlightDiameter, highlightColor, shakeToFind
        case toggleKeyCode, toggleModifiers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpotlightSettings()
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? d.radius
        dimming = try c.decodeIfPresent(Double.self, forKey: .dimming) ?? d.dimming
        shape = (try? c.decodeIfPresent(SpotlightShape.self, forKey: .shape)) ?? d.shape
        highlightEnabled = try c.decodeIfPresent(Bool.self, forKey: .highlightEnabled) ?? d.highlightEnabled
        highlightDiameter = try c.decodeIfPresent(Double.self, forKey: .highlightDiameter) ?? d.highlightDiameter
        highlightColor = (try? c.decodeIfPresent(HighlightColor.self, forKey: .highlightColor)) ?? d.highlightColor
        shakeToFind = try c.decodeIfPresent(Bool.self, forKey: .shakeToFind) ?? d.shakeToFind
        toggleKeyCode = try c.decodeIfPresent(Int.self, forKey: .toggleKeyCode) ?? d.toggleKeyCode
        toggleModifiers = try c.decodeIfPresent(UInt.self, forKey: .toggleModifiers) ?? d.toggleModifiers
    }

    static let radiusRange: ClosedRange<Double> = 60...500
    static let dimmingRange: ClosedRange<Double> = 0.2...0.9
}

enum SpotlightShape: String, Codable, CaseIterable, Sendable {
    case circle, bar

    var title: String { self == .circle ? L10n.t("Circle", "圓形") : L10n.t("Wide Bar", "寬條") }
}

enum HighlightColor: String, Codable, CaseIterable, Sendable {
    case yellow, cyan, pink, green

    var title: String {
        switch self {
        case .yellow: return L10n.t("Yellow", "黃")
        case .cyan: return L10n.t("Cyan", "青")
        case .pink: return L10n.t("Pink", "粉紅")
        case .green: return L10n.t("Green", "綠")
        }
    }

    var nsColor: NSColor {
        switch self {
        case .yellow: return NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.0, alpha: 1)
        case .cyan: return NSColor(calibratedRed: 0.0, green: 0.83, blue: 1.0, alpha: 1)
        case .pink: return NSColor(calibratedRed: 1.0, green: 0.3, blue: 0.62, alpha: 1)
        case .green: return NSColor(calibratedRed: 0.2, green: 0.9, blue: 0.45, alpha: 1)
        }
    }
}

struct SpotlightSettingsStore {
    static let defaultsKey = "spotlightSettings"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> SpotlightSettings {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let settings = try? JSONDecoder().decode(SpotlightSettings.self, from: data) else {
            return SpotlightSettings()
        }
        return settings
    }

    func save(_ settings: SpotlightSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// Detects a "shake" gesture: several quick, wide, level swings. Circling a
/// word, underlining it or moving to and fro while explaining is not a shake.
struct ShakeDetector: Sendable {
    var window: TimeInterval = 0.8
    var requiredReversals = 5
    var minimumSegment: Double = 60

    private var lastX: Double?
    private var direction = 0
    private var segmentStartX: Double = 0
    private var lastY: Double?
    /// Up and down travel since the last turn.
    private var climb: Double = 0
    private var reversals: [TimeInterval] = []
    private var lastTrigger: TimeInterval = -10

    /// Feeds a pointer sample; returns true when a shake is recognised.
    mutating func add(x: Double, y: Double = 0, at time: TimeInterval) -> Bool {
        defer { (lastX, lastY) = (x, y) }
        climb += abs(y - (lastY ?? y))
        guard let lastX else {
            segmentStartX = x
            return false
        }
        let dx = x - lastX
        guard abs(dx) > 0.5 else { return false }
        let newDirection = dx > 0 ? 1 : -1
        if newDirection != direction {
            let width = abs(lastX - segmentStartX)
            if direction != 0 && width >= minimumSegment && climb < width * 0.7 {
                reversals.append(time)
            }
            direction = newDirection
            segmentStartX = lastX
            climb = 0
        }
        reversals.removeAll { time - $0 > window }
        if reversals.count >= requiredReversals && time - lastTrigger > 1.0 {
            reversals.removeAll()
            lastTrigger = time
            return true
        }
        return false
    }
}

/// Dims the screen except around the pointer, draws an optional cursor ring
/// and a "find my cursor" pulse. Click-through; follows the pointer's screen.
///
/// Performance: every shape is drawn once and then only moved. While
/// something is visible a display link moves it, once per screen refresh
/// (120 times a second on ProMotion), and pauses as soon as the pointer rests.
@MainActor
final class SpotlightController: NSObject, NSMenuItemValidation {
    private let store: SpotlightSettingsStore
    private(set) var settings: SpotlightSettings
    private(set) var spotlightOn = false {
        didSet { if spotlightOn != oldValue { TeachingState.changed() } }
    }

    private var panel: NSPanel?
    /// The dimming: a tile with the lit hole, and four plain rectangles that
    /// cover the rest of the screen wherever the hole is. Moved as one.
    private let dimLayer = CALayer()
    private let holeLayer = CAShapeLayer()
    private let surroundLayers = (0..<4).map { _ in CALayer() }
    private let rimLayer = CAShapeLayer()
    private let haloLayer = CAShapeLayer()
    private let pulseLayer = CAShapeLayer()
    /// Moves the layers while something is on screen.
    private var displayLink: CADisplayLink?
    /// Samples the pointer for "shake to find" while nothing is on screen.
    private var shakeTimer: Timer?
    /// Notices that the pointer started moving again.
    private var wakeTimer: Timer?
    private var wakeMonitors: [Any] = []
    private var tracking = false
    private var lastMoveAt: TimeInterval = 0
    /// The pulse from a shake is on screen although nothing else is.
    private var pulsing = false
    private var pulseGeneration = 0
    private var screenObserver: NSObjectProtocol?
    private var lastPoint: NSPoint = .zero
    private var shake = ShakeDetector()
    private var escapeMonitors: [Any] = []
    /// Spotlight that is fading out: still drawn until the fade ends.
    private var fadingOut = false
    /// "Hide all overlays" (⌃⌥⌘H): the cursor halo and shake-to-find pause
    /// too, without changing the saved settings.
    private(set) var suspended = false

    func setSuspended(_ value: Bool) {
        guard value != suspended else { return }
        suspended = value
        refreshRunningState()
        if spotlightOn { TeachingState.changed() }
    }

    /// On and not hidden by "Hide overlays".
    var isShowing: Bool { spotlightOn && !suspended }

    var onHotkeyChange: (() -> Void)?
    /// The highlight ring moved (screen coordinates), in the same frame.
    var onRingMove: ((NSPoint) -> Void)?
    var showsRing: Bool { settings.highlightEnabled && !suspended }

    /// Live zoom covers the screen; the ring and the spotlight go above it.
    private static let ordinaryLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
    private static let zoomLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    var aboveLiveZoom = false {
        didSet { if aboveLiveZoom != oldValue { panel?.level = aboveLiveZoom ? Self.zoomLevel : Self.ordinaryLevel } }
    }

    init(store: SpotlightSettingsStore = SpotlightSettingsStore()) {
        self.store = store
        self.settings = store.load()
        super.init()
    }

    func start() {
        refreshRunningState()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel != nil else { return }
                self.moveToPointerScreen(force: true)
                self.refreshRunningState()
            }
        }
    }

    @objc func toggleSpotlight() {
        if suspended {
            // Hidden with everything else: show it again, on.
            setSuspended(false)
            setSpotlight(true)
        } else {
            setSpotlight(!spotlightOn)
        }
    }

    func setSpotlight(_ on: Bool) {
        guard on != spotlightOn else { return }
        spotlightOn = on
        if on {
            fadingOut = false
            refreshRunningState()
            fadeSpotlight(to: 1)
            installEscapeMonitor()
        } else {
            removeEscapeMonitor()
            // Fade the dimming out, then drop the panel if nothing else needs it.
            fadingOut = true
            fadeSpotlight(to: 0) { [weak self] in
                guard let self, !self.spotlightOn else { return }
                self.fadingOut = false
                self.refreshRunningState()
            }
        }
    }

    /// Fades the dimming and rim in or out (instant with Reduce Motion).
    private func fadeSpotlight(to opacity: Float, completion: (() -> Void)? = nil) {
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
        CATransaction.begin()
        CATransaction.setCompletionBlock { completion?() }
        if duration > 0 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = dimLayer.presentation()?.opacity ?? dimLayer.opacity
            fade.toValue = opacity
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            dimLayer.add(fade, forKey: "fade")
        }
        dimLayer.opacity = opacity
        CATransaction.commit()
    }

    /// Esc turns the spotlight off, whichever app is in front.
    private func installEscapeMonitor() {
        removeEscapeMonitor()
        let escape: UInt16 = 53
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == escape, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return }
            Task { @MainActor in self?.escapePressed() }
        }) { escapeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == escape, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return event }
            Task { @MainActor in self?.escapePressed() }
            return event
        }) { escapeMonitors.append(local) }
    }

    private func escapePressed() {
        // While hidden there is nothing to leave.
        guard !suspended, spotlightOn else { return }
        setSpotlight(false)
        // Esc was often meant for the app in front.
        GlassToast.shared.show(symbol: "flashlight.off.fill", title: L10n.t("Spotlight off", "聚光燈已關閉"), duration: 1.5)
    }

    private func removeEscapeMonitor() {
        escapeMonitors.forEach(NSEvent.removeMonitor)
        escapeMonitors = []
    }

    @objc func toggleHighlight() {
        update { $0.highlightEnabled.toggle() }
    }

    func update(_ change: (inout SpotlightSettings) -> Void) {
        let old = settings
        change(&settings)
        settings.radius = min(max(settings.radius, SpotlightSettings.radiusRange.lowerBound), SpotlightSettings.radiusRange.upperBound)
        settings.dimming = min(max(settings.dimming, SpotlightSettings.dimmingRange.lowerBound), SpotlightSettings.dimmingRange.upperBound)
        guard settings != old else { return }
        store.save(settings)
        TeachingState.changed()
        refreshRunningState()
        if old.toggleKeyCode != settings.toggleKeyCode || old.toggleModifiers != settings.toggleModifiers {
            onHotkeyChange?()
        }
    }

    // MARK: Running state

    /// Something is drawn around the pointer.
    private var showsSomething: Bool {
        !suspended && (spotlightOn || fadingOut || settings.highlightEnabled || pulsing)
    }

    private var isNeeded: Bool { showsSomething || (!suspended && settings.shakeToFind) }

    private func refreshRunningState() {
        if showsSomething {
            ensurePanel()
            moveToPointerScreen(force: false)
            applyStyle()
            updateLayers()
            panel?.orderFrontRegardless()
        } else {
            // Waiting for a shake needs no full-screen window.
            panel?.orderOut(nil)
        }
        stopTracking()
        if isNeeded {
            startWaiting()
            startTracking()
        } else {
            stopWaiting()
        }
    }

    // MARK: Following the pointer

    /// Watches for the pointer to start moving. The monitors react at once;
    /// the timer covers pointer moves over TeachLens's own windows, which
    /// monitors don't report.
    private func startWaiting() {
        stopWaiting()
        let timer = Timer(timeInterval: showsSomething ? 0.2 : 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.makeRoomForDialog()
                guard let self, !self.tracking, NSEvent.mouseLocation != self.lastPoint else { return }
                self.startTracking()
            }
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
        guard showsSomething else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.startTracking() }
        }) { wakeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.startTracking() }
            return event
        }) { wakeMonitors.append(local) }
    }

    /// TeachLens's own questions lie under the dimming and would be hard to read.
    private func makeRoomForDialog() {
        let opacity: CGFloat = NSApp.modalWindow == nil ? 1 : 0
        if let panel, panel.alphaValue != opacity { panel.alphaValue = opacity }
    }

    private func stopWaiting() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        wakeMonitors.forEach(NSEvent.removeMonitor)
        wakeMonitors = []
    }

    private func startTracking() {
        guard !tracking else { return }
        tracking = true
        lastMoveAt = ProcessInfo.processInfo.systemUptime
        if showsSomething, let view = panel?.contentView {
            if displayLink == nil {
                let link = view.displayLink(target: self, selector: #selector(displayFrame(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            displayLink?.isPaused = false
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerFrame() }
            }
            RunLoop.main.add(timer, forMode: .common)
            shakeTimer = timer
        }
        pointerFrame()
    }

    private func stopTracking() {
        tracking = false
        shakeTimer?.invalidate()
        shakeTimer = nil
        displayLink?.isPaused = true
    }

    @objc private func displayFrame(_ link: CADisplayLink) {
        pointerFrame()
    }

    /// One step of following the pointer; stops once it has rested a while.
    private func pointerFrame() {
        let now = ProcessInfo.processInfo.systemUptime
        let mouse = NSEvent.mouseLocation
        // Selecting, dragging and drawing also go to and fro.
        if NSEvent.pressedMouseButtons != 0 { shake = ShakeDetector() }
        if settings.shakeToFind, !suspended, shake.add(x: Double(mouse.x), y: Double(mouse.y), at: now) {
            pulseNow()
        }
        guard mouse != lastPoint else {
            if now - lastMoveAt > 0.5 { stopTracking() }
            return
        }
        lastPoint = mouse
        lastMoveAt = now
        if showsSomething {
            moveToPointerScreen(force: false)
            updateLayers()
        }
    }

    private func moveToPointerScreen(force: Bool) {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        guard force || !NSMouseInRect(mouse, panel.frame, false),
              let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              panel.frame != screen.frame else { return }
        panel.setFrame(screen.frame, display: false)
        applyScale()
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = NSPanel(
            contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 800, height: 600),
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
        // Below the zoom/draw overlay (screenSaver) so annotations stay bright,
        // above ordinary windows.
        // Two below screenSaver: the floating toolbar sits at screenSaver - 1,
        // above this dimming but below capture and selection overlays.
        panel.level = aboveLiveZoom ? Self.zoomLevel : Self.ordinaryLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none

        let view = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        let root = CALayer()
        view.layer = root
        for layer in [dimLayer, holeLayer, rimLayer, haloLayer, pulseLayer] + surroundLayers {
            layer.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(),
                             "transform": NSNull(), "backgroundColor": NSNull(), "fillColor": NSNull(), "hidden": NSNull()]
        }
        for layer in surroundLayers + [holeLayer, rimLayer] { dimLayer.addSublayer(layer) }
        for layer in [dimLayer, haloLayer, pulseLayer] { root.addSublayer(layer) }
        // The pieces don't overlap, so fading each one looks the same as
        // fading them together and needs no off-screen pass.
        dimLayer.allowsGroupOpacity = false
        holeLayer.fillRule = .evenOdd
        rimLayer.fillColor = NSColor.clear.cgColor
        haloLayer.lineWidth = 3
        pulseLayer.fillColor = NSColor.clear.cgColor
        pulseLayer.lineWidth = 6
        pulseLayer.opacity = 0
        // The spotlight fades in from nothing (see fadeSpotlight).
        dimLayer.opacity = 0
        panel.contentView = view
        self.panel = panel
        applyScale()
    }

    private func applyScale() {
        let scale = panel?.backingScaleFactor ?? 2
        for layer in [holeLayer, rimLayer, haloLayer, pulseLayer] { layer.contentsScale = scale }
    }

    /// Draws every shape around (0, 0); `updateLayers` then only moves them.
    private func applyStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dim = NSColor.black.withAlphaComponent(settings.dimming).cgColor
        let hole = Self.spotlightPath(center: .zero, radius: settings.radius, shape: settings.shape)
        let tile = Self.tileRect(around: hole.boundingBox)
        let path = CGMutablePath()
        path.addRect(tile)
        path.addPath(hole)
        holeLayer.path = path
        holeLayer.fillColor = dim
        for (layer, rect) in zip(surroundLayers, Self.surroundRects(tile: tile)) {
            layer.frame = rect
            layer.backgroundColor = dim
        }
        rimLayer.path = hole
        rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        rimLayer.lineWidth = 2

        let color = settings.highlightColor.nsColor
        let r = settings.highlightDiameter / 2
        haloLayer.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
        haloLayer.strokeColor = color.withAlphaComponent(0.95).cgColor
        haloLayer.fillColor = color.withAlphaComponent(0.22).cgColor
        pulseLayer.strokeColor = color.cgColor
        dimLayer.isHidden = !(spotlightOn || fadingOut)
        haloLayer.isHidden = !settings.highlightEnabled || suspended
        CATransaction.commit()
    }

    /// Moves the shapes to the pointer.
    private func updateLayers() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        lastPoint = mouse
        let p = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
        // The dimming is made of pieces; whole pixels keep them seamless.
        let scale = panel.backingScaleFactor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.position = CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
        haloLayer.position = p
        pulseLayer.position = p
        if showsRing { onRingMove?(mouse) }
        CATransaction.commit()
    }

    /// The square drawn with the hole in it: whole points, a little larger
    /// than the hole so its soft edge fits.
    static func tileRect(around hole: CGRect) -> CGRect {
        hole.insetBy(dx: -4, dy: -4).integral
    }

    /// Four rectangles around `tile` that reach past any screen edge.
    static func surroundRects(tile: CGRect, reach: CGFloat = 12_000) -> [CGRect] {
        [
            CGRect(x: -reach, y: tile.maxY, width: reach * 2, height: reach - tile.maxY),
            CGRect(x: -reach, y: -reach, width: reach * 2, height: reach + tile.minY),
            CGRect(x: -reach, y: tile.minY, width: reach + tile.minX, height: tile.height),
            CGRect(x: tile.maxX, y: tile.minY, width: reach - tile.maxX, height: tile.height),
        ]
    }

    static func spotlightPath(center: CGPoint, radius: Double, shape: SpotlightShape) -> CGPath {
        switch shape {
        case .circle:
            return CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
        case .bar:
            let width = radius * 4
            let height = radius * 0.9
            let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            return CGPath(roundedRect: rect, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        }
    }

    /// Shows the "find my cursor" pulse now (a shake, or Settings ▸ Check & Test).
    func pulseNow() {
        pulseGeneration += 1
        let generation = pulseGeneration
        if !showsSomething {
            // Nothing else is on screen: bring the panel up just for the pulse.
            pulsing = true
            refreshRunningState()
        } else {
            pulsing = true
        }
        runPulse()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.pulseGeneration == generation else { return }
            self.pulsing = false
            if !self.showsSomething { self.refreshRunningState() }
        }
    }

    private func runPulse() {
        let r: CGFloat = 70
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pulseLayer.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        pulseLayer.path = CGPath(ellipseIn: pulseLayer.bounds, transform: nil)
        CATransaction.commit()

        let scale = CABasicAnimation(keyPath: "transform.scale")
        // With Reduce Motion the ring only fades.
        scale.fromValue = TeachLensChrome.reduceMotion ? 1.0 : 3.0
        scale.toValue = TeachLensChrome.reduceMotion ? 1.0 : 0.6
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.15, 0.7, 1]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.9
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseLayer.add(group, forKey: "pulse")
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Spotlight")
        func add(_ title: String, _ action: Selector, _ represented: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = represented
            menu.addItem(item)
        }
        add(L10n.t("Cursor Highlight", "游標光圈"), #selector(toggleHighlight))
        add(L10n.t("Shake to Find Cursor", "搖動找游標"), #selector(toggleShake))
        menu.addItem(.separator())
        for shape in SpotlightShape.allCases {
            add(shape.title, #selector(setShape(_:)), shape.rawValue)
        }
        add(L10n.t("Larger Spotlight", "放大聚光燈"), #selector(largerSpotlight))
        add(L10n.t("Smaller Spotlight", "縮小聚光燈"), #selector(smallerSpotlight))
        add(L10n.t("Darker", "更暗"), #selector(darker))
        add(L10n.t("Lighter", "更亮"), #selector(lighter))
        menu.addItem(.separator())
        for color in HighlightColor.allCases {
            add(color.title, #selector(setColor(_:)), color.rawValue)
        }
        return menu
    }

    @objc private func toggleShake() { update { $0.shakeToFind.toggle() } }
    @objc private func largerSpotlight() { update { $0.radius += 30 } }
    @objc private func smallerSpotlight() { update { $0.radius -= 30 } }
    @objc private func darker() { update { $0.dimming += 0.1 } }
    @objc private func lighter() { update { $0.dimming -= 0.1 } }

    @objc private func setShape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shape = SpotlightShape(rawValue: raw) else { return }
        update { $0.shape = shape }
    }

    @objc private func setColor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let color = HighlightColor(rawValue: raw) else { return }
        update { $0.highlightColor = color }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let raw = menuItem.representedObject as? String
        switch menuItem.action {
        case #selector(toggleSpotlight):
            menuItem.state = isShowing ? .on : .off
        case #selector(toggleHighlight):
            menuItem.state = settings.highlightEnabled ? .on : .off
        case #selector(toggleShake):
            menuItem.state = settings.shakeToFind ? .on : .off
        case #selector(setShape(_:)):
            menuItem.state = raw == settings.shape.rawValue ? .on : .off
        case #selector(setColor(_:)):
            menuItem.state = raw == settings.highlightColor.rawValue ? .on : .off
        case #selector(largerSpotlight):
            return settings.radius < SpotlightSettings.radiusRange.upperBound
        case #selector(smallerSpotlight):
            return settings.radius > SpotlightSettings.radiusRange.lowerBound
        case #selector(darker):
            return settings.dimming < SpotlightSettings.dimmingRange.upperBound
        case #selector(lighter):
            return settings.dimming > SpotlightSettings.dimmingRange.lowerBound
        default:
            break
        }
        return true
    }
}
