import AppKit
import SwiftUI

/// Geometry for the floating launcher and its upward tool column. Kept free of
/// AppKit state so the self-tests can check it.
enum GraphicalToolsLayout {
    /// Icon (30) plus a 10 pt glass rim on each side: snug around the icons.
    static let width: CGFloat = 50
    static let collapsedHeight: CGFloat = 56
    /// Default dock distance from the screen corner.
    static let margin: CGFloat = 24
    /// Panel padding (3 on each side), the gap between column and launcher,
    /// and the column's own vertical padding and row spacing.
    static let panelPadding: CGFloat = 6
    static let columnGap: CGFloat = 5
    static let columnPadding: CGFloat = 20
    static let rowSpacing: CGFloat = 10
    /// The "left out of recordings" marker row under the tools.
    static let markerHeight: CGFloat = 24

    static func width(scale: CGFloat) -> CGFloat { width * scale }
    static func collapsedHeight(scale: CGFloat) -> CGFloat { panelPadding + 50 * scale }

    /// Height the column needs for `items` icon rows (tools plus More) and the
    /// marker, so the glass column fits its content with no empty space.
    static func columnHeight(items: Int, scale: CGFloat) -> CGFloat {
        let rows = CGFloat(max(1, items))
        return columnPadding + rows * TeachLensChrome.iconHeight * scale + (rows - 1) * rowSpacing
            + rowSpacing + markerHeight * scale
    }

    /// Default dock: bottom-right corner of the visible frame.
    static func defaultOrigin(in bounds: CGRect, scale: CGFloat = 1) -> CGPoint {
        CGPoint(x: bounds.maxX - width(scale: scale) - margin, y: bounds.minY + margin)
    }

    /// Keeps the launcher fully on screen; it may go to every edge and corner.
    static func clampedOrigin(_ origin: CGPoint, in bounds: CGRect, scale: CGFloat = 1) -> CGPoint {
        CGPoint(x: max(bounds.minX, min(origin.x, bounds.maxX - width(scale: scale))),
                y: max(bounds.minY, min(origin.y, bounds.maxY - collapsedHeight(scale: scale))))
    }

    /// Near the top the column opens below the launcher, where there is more room.
    static func opensDown(originY: CGFloat, in bounds: CGRect, items: Int, scale: CGFloat) -> Bool {
        let above = bounds.maxY - originY
        let below = originY + collapsedHeight(scale: scale) - bounds.minY
        return above < openHeight(items: items, scale: scale) && below > above
    }

    static func openHeight(items: Int, scale: CGFloat) -> CGFloat {
        collapsedHeight(scale: scale) + columnGap + columnHeight(items: items, scale: scale)
    }

    /// The screen a dragged launcher belongs to: the one nearest its middle.
    static func nearest(to point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.indices.min { distance(point, frames[$0]) < distance(point, frames[$1]) }
    }

    private static func distance(_ point: CGPoint, _ frame: CGRect) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }

    /// Where the launcher goes when its size changes: a toolbar docked on the
    /// right half of the screen keeps its right edge (so Large does not grow
    /// into the screen edge), one on the left keeps its left edge.
    static func resizedOrigin(from frame: CGRect, toScale scale: CGFloat, in bounds: CGRect) -> CGPoint {
        let newWidth = width(scale: scale)
        let x = frame.midX > bounds.midX ? frame.maxX - newWidth : frame.minX
        return clampedOrigin(CGPoint(x: x, y: frame.minY), in: bounds, scale: scale)
    }

    /// Height of the panel when the column is open: just enough for the
    /// column, growing upward from the launcher; on a short screen it is
    /// capped and the column scrolls.
    static func expandedHeight(originY: CGFloat, in bounds: CGRect,
                               items: Int = ToolbarTool.defaultPinned.count + 1, scale: CGFloat = 1) -> CGFloat {
        max(collapsedHeight(scale: scale), min(openHeight(items: items, scale: scale), bounds.maxY - originY))
    }

    /// The panel around a launcher at `origin`, which stays where it is when
    /// the column opens above or below it.
    static func panelFrame(origin: CGPoint, in bounds: CGRect, items: Int, scale: CGFloat, open: Bool, down: Bool) -> CGRect {
        let closed = collapsedHeight(scale: scale)
        let top = origin.y + closed
        let height = !open ? closed
            : down ? max(closed, min(openHeight(items: items, scale: scale), top - bounds.minY))
            : expandedHeight(originY: origin.y, in: bounds, items: items, scale: scale)
        return CGRect(x: origin.x, y: open && down ? top - height : origin.y, width: width(scale: scale), height: height)
    }
}

/// The floating toolbar's size: Small, Medium (standard) or Large buttons.
enum ToolbarSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    var id: String { rawValue }

    var scale: CGFloat {
        switch self {
        case .small: return 0.85
        case .medium: return 1
        case .large: return 1.3
        }
    }

    var title: String {
        switch self {
        case .small: return L10n.t("Small", "小")
        case .medium: return L10n.t("Medium", "中")
        case .large: return L10n.t("Large", "大")
        }
    }
}

/// Every tool the floating toolbar can carry. The toolbar shows the pinned
/// ones (six by default) and keeps the rest in "More".
enum ToolbarTool: String, CaseIterable, Identifiable, Sendable {
    // Listed from the launcher upward.
    case courseModes, keystrokes, spotlight, zoom, draw, liveDraw, whiteboard, captions, breakTimer, screenshot, clipboard, record

    var id: String { rawValue }

    static let defaultPinned: [ToolbarTool] = [.courseModes, .keystrokes, .spotlight, .draw, .whiteboard, .record]

    var title: String {
        switch self {
        case .courseModes: return L10n.t("Course Modes", "課程模式")
        case .keystrokes: return L10n.t("Keystrokes", "按鍵顯示")
        case .spotlight: return L10n.t("Spotlight", "聚光燈")
        case .zoom: return L10n.t("Zoom", "放大")
        case .draw: return L10n.t("Draw", "畫筆")
        case .liveDraw: return L10n.t("Draw on Live Screen", "即時標註")
        case .whiteboard: return L10n.t("Whiteboard", "白板")
        case .captions: return L10n.t("Captions", "字幕")
        case .breakTimer: return L10n.t("Timers", "計時")
        case .screenshot: return L10n.t("Screenshot", "截圖")
        case .clipboard: return L10n.t("Clipboard", "剪貼簿")
        case .record: return L10n.t("Record", "錄影")
        }
    }

    var symbol: String {
        switch self {
        case .courseModes: return "square.stack"
        case .keystrokes: return "command"
        case .spotlight: return "lightbulb"
        case .zoom: return "magnifyingglass"
        case .draw: return "pencil.tip"
        case .liveDraw: return "scribble.variable"
        case .whiteboard: return "rectangle.and.pencil.and.ellipsis"
        case .captions: return "captions.bubble"
        case .breakTimer: return "timer"
        case .screenshot: return "camera.viewfinder"
        case .clipboard: return "doc.on.clipboard"
        case .record: return "record.circle"
        }
    }

    /// Colour of the status dot on the launcher while the tool is on.
    var dotColor: Color {
        switch self {
        case .keystrokes: return .blue
        case .spotlight: return .yellow
        case .captions: return .purple
        case .whiteboard: return .green
        case .liveDraw: return .orange
        case .record: return .red
        default: return .gray
        }
    }
}

/// The optional floating round launcher ("Graphical Mode"). Clicking it opens a
/// single vertical column of tool icons directly above it.
@MainActor
final class GraphicalTools: ObservableObject {
    static let preference = "graphicalToolsEnabled"
    static let pinnedKey = "graphicalToolsPinned"
    static let sizeKey = "graphicalToolsSize"
    private static let positionKey = "graphicalToolsPosition"

    @Published private(set) var expanded = false
    @Published var recording = false {
        didSet {
            if !recording { recordingPaused = false }
            refreshState()
            // The open column has one icon more while recording (Pause).
            if recording != oldValue { place(at: launcherOrigin) }
        }
    }
    @Published var recordingPaused = false
    /// The teacher's picture is switched on.
    @Published private(set) var includesPicture = false
    /// How long the class has been going on; nil outside a class.
    @Published var classMinutes: Int?
    @Published private(set) var countdown: Countdown = .off

    enum Countdown { case off, running, paused, finished }

    /// Which toggle tools are currently on. Follows `TeachingState.didChange`,
    /// so the status dots also change when a shortcut is used elsewhere.
    @Published private(set) var activeTools: Set<ToolbarTool> = []
    @Published private(set) var currentCourseModeID: String?
    @Published private(set) var pinned: [ToolbarTool]
    @Published private(set) var size: ToolbarSize
    /// True after a few idle seconds: the launcher fades back so it doesn't
    /// distract while teaching.
    @Published private(set) var idle = false

    private let teaching: TeachingControllers
    private var panel: ToolsPanel?
    private var dragOffset: NSPoint?
    private var dragStart: NSPoint?
    private var lastDragEnded = Date.distantPast
    private var enabled = false
    private var captureActive = false
    private var outsideClickMonitor: Any?
    private var stateObserver: NSObjectProtocol?
    private var refreshPending = false
    private var idleTask: Task<Void, Never>?
    /// The panel's frame is tall while the column is open or animating closed;
    /// `expanded` drives what the view shows.
    private var panelTall = false
    /// Bottom-left corner of the launcher; the open panel may reach below it.
    private var launcherOrigin = NSPoint.zero
    @Published private(set) var opensDown = false

    static let idleDelay: TimeInterval = 5

    /// The column slides up from the launcher; with Reduce Motion it fades.
    private static var openAnimation: Animation {
        TeachLensChrome.reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.86)
    }
    private static let closeDuration: TimeInterval = 0.18

    init(teaching: TeachingControllers) {
        self.teaching = teaching
        let saved = UserDefaults.standard.stringArray(forKey: Self.pinnedKey)?.compactMap(ToolbarTool.init(rawValue:))
        self.pinned = (saved?.isEmpty == false ? saved : nil) ?? ToolbarTool.defaultPinned
        self.size = UserDefaults.standard.string(forKey: Self.sizeKey).flatMap(ToolbarSize.init(rawValue:)) ?? .medium
        stateObserver = NotificationCenter.default.addObserver(
            forName: TeachingState.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stateChanged() }
        }
    }

    /// Reads the state once everything that changes together (a course mode, a
    /// closing window) has finished changing.
    private func stateChanged() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPending = false
                self.refreshState()
            }
        }
    }

    fileprivate func setSize(_ newSize: ToolbarSize) {
        guard newSize != size else { return }
        let oldScale = size.scale
        size = newSize
        UserDefaults.standard.set(newSize.rawValue, forKey: Self.sizeKey)
        guard let bounds = bounds(at: launcherOrigin, scale: oldScale) else { return }
        let frame = NSRect(origin: launcherOrigin, size: NSSize(width: GraphicalToolsLayout.width(scale: oldScale),
                                                                height: GraphicalToolsLayout.collapsedHeight(scale: oldScale)))
        place(at: GraphicalToolsLayout.resizedOrigin(from: frame, toScale: newSize.scale, in: bounds))
    }

    /// Icon rows in the open column: the pinned tools plus More, and Pause
    /// below Stop during a recording.
    fileprivate var columnItems: Int { pinned.count + 1 + (recording && pinned.contains(.record) ? 1 : 0) }

    // MARK: Pinned tools

    /// Pinned tools in their fixed order (from the launcher upward).
    var pinnedInOrder: [ToolbarTool] { ToolbarTool.allCases.filter { pinned.contains($0) } }
    var unpinned: [ToolbarTool] { ToolbarTool.allCases.filter { !pinned.contains($0) } }

    fileprivate func togglePinned(_ tool: ToolbarTool) {
        if pinned.contains(tool) {
            guard pinned.count > 1 else { return }
            pinned.removeAll { $0 == tool }
        } else {
            pinned.append(tool)
        }
        UserDefaults.standard.set(pinned.map(\.rawValue), forKey: Self.pinnedKey)
        place(at: launcherOrigin)
    }

    fileprivate func resetPinned() {
        pinned = ToolbarTool.defaultPinned
        UserDefaults.standard.removeObject(forKey: Self.pinnedKey)
        place(at: launcherOrigin)
    }

    fileprivate func togglePicture() {
        let store = UserDefaultsSettingsStore()
        var settings = store.load()
        settings.webcamEnabled.toggle()
        store.save(settings)
        includesPicture = settings.webcamEnabled
        NotificationCenter.default.post(name: WebcamOverlayController.didSwitch, object: nil)
    }

    // MARK: Shortcuts

    /// Shortcuts for the tooltips, read once each time the column opens rather
    /// than on every redraw (reading Settings decodes many defaults keys).
    private var shortcutCache: [ToolbarTool: String] = [:]

    private func refreshShortcuts() {
        var cache: [ToolbarTool: String] = [:]
        for tool in ToolbarTool.allCases {
            if let text = readShortcut(for: tool) { cache[tool] = text }
        }
        shortcutCache = cache
    }

    func shortcut(for tool: ToolbarTool) -> String? { shortcutCache[tool] }

    /// The tool's current global shortcut, read from Settings, e.g. "⌃4".
    private func readShortcut(for tool: ToolbarTool) -> String? {
        let app = UserDefaultsSettingsStore().load()
        func text(_ code: Int, _ modifiers: UInt) -> String? {
            code == 0 ? nil : HotkeyConflicts.displayString(keyCode: code, modifiers: modifiers)
        }
        switch tool {
        case .keystrokes: return text(teaching.keystrokes.settings.toggleKeyCode, teaching.keystrokes.settings.toggleModifiers)
        case .spotlight: return text(teaching.spotlight.settings.toggleKeyCode, teaching.spotlight.settings.toggleModifiers)
        case .captions: return text(teaching.captions.settings.toggleKeyCode, teaching.captions.settings.toggleModifiers)
        case .zoom: return text(app.hotKeyCode, app.hotKeyModifiers)
        case .draw: return text(app.drawHotKeyCode, app.drawHotKeyModifiers)
        case .liveDraw: return text(app.liveInkHotKeyCode, app.liveInkHotKeyModifiers)
        case .breakTimer: return text(app.countdownHotKeyCode, app.countdownHotKeyModifiers)
        case .screenshot: return text(app.snipHotKeyCode, app.snipHotKeyModifiers)
        case .record: return text(app.recordHotKeyCode, app.recordHotKeyModifiers)
        case .whiteboard: return text(app.whiteboardHotKeyCode, app.whiteboardHotKeyModifiers)
        case .courseModes, .clipboard: return nil
        }
    }

    /// Tooltip text: the name plus its shortcut, so teachers learn them.
    func help(for tool: ToolbarTool, state: String? = nil) -> String {
        var text = tool.title
        if let state { text += L10n.t(" (\(state))", "（\(state)）") }
        if let shortcut = shortcut(for: tool) { text += "  \(shortcut)" }
        return text
    }

    // MARK: Visibility

    func setVisible(_ visible: Bool) {
        enabled = visible
        updateVisibility()
    }

    /// Hides the launcher while zoom, drawing, typing, the break timer or a
    /// region selection is on screen, and brings it back afterwards.
    func setCaptureActive(_ active: Bool) {
        guard captureActive != active else { return }
        captureActive = active
        updateVisibility()
    }

    func screenConfigurationChanged() {
        guard let panel, panel.isVisible else { return }
        place(at: launcherOrigin)
    }

    /// Re-renders the labels after the app language changes.
    func languageChanged() {
        objectWillChange.send()
    }

    private func updateVisibility() {
        guard enabled, !captureActive else {
            collapse()
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? makePanel()
        let saved = UserDefaults.standard.dictionary(forKey: Self.positionKey)
        if let x = saved?["x"] as? Double, let y = saved?["y"] as? Double {
            place(at: NSPoint(x: x, y: y))
        } else if let bounds = NSScreen.main?.visibleFrame {
            place(at: GraphicalToolsLayout.defaultOrigin(in: bounds, scale: size.scale))
        }
        refreshState()
        panel.orderFrontRegardless()
        scheduleIdle()
    }

    private func makePanel() -> ToolsPanel {
        let window = ToolsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        // Above the spotlight's dimming (screenSaver - 2), so the button that
        // turns it off is never darkened, and below selection and capture
        // overlays (screenSaver), which must stay on top.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        TeacherWindows.register(window)
        window.setAccessibilityLabel(L10n.t("TeachLens Floating Toolbar", "TeachLens 圖形工具列"))
        window.contentView = FirstClickHostingView(rootView: GraphicalToolsView(tools: self))
        window.onDismiss = { [weak self] in self?.collapse() }
        panel = window
        return window
    }

    /// The whole of the screen nearest a launcher at `origin`, without the notch.
    private func bounds(at origin: NSPoint, scale: CGFloat) -> NSRect? {
        let areas = NSScreen.screens.map { screen in
            var area = screen.frame
            area.size.height -= screen.safeAreaInsets.top
            return area
        }
        let middle = CGPoint(x: origin.x + GraphicalToolsLayout.width(scale: scale) / 2,
                             y: origin.y + GraphicalToolsLayout.collapsedHeight(scale: scale) / 2)
        return GraphicalToolsLayout.nearest(to: middle, in: areas).map { areas[$0] }
    }

    private func place(at origin: NSPoint) {
        let scale = size.scale
        guard let panel, let bounds = bounds(at: origin, scale: scale) else { return }
        launcherOrigin = GraphicalToolsLayout.clampedOrigin(origin, in: bounds, scale: scale)
        // Decided while closed, so the open column doesn't jump to the other side.
        if !panelTall {
            let down = GraphicalToolsLayout.opensDown(originY: launcherOrigin.y, in: bounds, items: columnItems, scale: scale)
            if down != opensDown { opensDown = down }
        }
        // Open: exactly as tall as the column needs, so there is no empty glass.
        panel.setFrame(GraphicalToolsLayout.panelFrame(origin: launcherOrigin, in: bounds, items: columnItems, scale: scale,
                                                       open: panelTall, down: opensDown), display: true)
    }

    // MARK: Idle fade

    fileprivate func pointerInside(_ inside: Bool) {
        if inside {
            idleTask?.cancel()
            if idle { withAnimation(.easeOut(duration: 0.2)) { idle = false } }
        } else {
            scheduleIdle()
        }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleDelay * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.expanded else { return }
            withAnimation(.easeInOut(duration: 0.6)) { self.idle = true }
        }
    }

    // MARK: Dragging

    fileprivate func moveLauncher() {
        guard !expanded, panel != nil else { return }
        let mouse = NSEvent.mouseLocation
        if dragOffset == nil {
            dragOffset = NSPoint(x: mouse.x - launcherOrigin.x, y: mouse.y - launcherOrigin.y)
            dragStart = launcherOrigin
        }
        if let dragOffset {
            place(at: NSPoint(x: mouse.x - dragOffset.x, y: mouse.y - dragOffset.y))
        }
    }

    fileprivate func finishMovingLauncher() {
        guard dragOffset != nil else { return }
        if launcherMoved { lastDragEnded = Date() }
        dragOffset = nil
        dragStart = nil
        UserDefaults.standard.set(["x": Double(launcherOrigin.x), "y": Double(launcherOrigin.y)],
                                  forKey: Self.positionKey)
    }

    /// A hand rarely keeps still during a click; only a real move counts as
    /// dragging the launcher.
    private var launcherMoved: Bool {
        guard let dragStart else { return false }
        return hypot(launcherOrigin.x - dragStart.x, launcherOrigin.y - dragStart.y) > 8
    }

    // MARK: Expand / collapse

    fileprivate func toggleExpanded() {
        // A drag ends with a mouse-up over the button; don't treat it as a click.
        if launcherMoved || Date().timeIntervalSince(lastDragEnded) < 0.3 { return }
        if expanded {
            collapse()
        } else {
            expand()
        }
    }

    private func expand() {
        guard let panel else { return }
        refreshState()
        refreshShortcuts()
        idleTask?.cancel()
        idle = false
        // Grow the window first so the column has room to animate into.
        panelTall = true
        place(at: launcherOrigin)
        withAnimation(Self.openAnimation) { expanded = true }
        // The keyboard stays with the app beneath, so typing goes on; only
        // VoiceOver needs it here.
        if panel.canBecomeKey { panel.makeKey() } else { EscapeKey.shared.take(for: self) { [weak self] in self?.collapse() } }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.collapse() }
            }
        }
    }

    fileprivate func collapse() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        EscapeKey.shared.release(self)
        guard expanded else { return }
        withAnimation(.easeIn(duration: Self.closeDuration)) { expanded = false }
        scheduleIdle()
        // Shrink the window once the column has finished leaving, unless it was
        // opened again meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.expanded, self.panelTall else { return }
                self.panelTall = false
                self.place(at: self.launcherOrigin)
            }
        }
    }

    // MARK: Commands and live state

    /// On/off tools leave the column open, so two can be switched in one go.
    fileprivate func run(_ command: AppCommand, keepsOpen: Bool = false) {
        if !keepsOpen { collapse() }
        teaching.run(command)
        scheduleRefresh()
    }

    fileprivate func collapseForMenu() {
        collapse()
    }

    fileprivate func apply(_ mode: CourseMode) {
        collapse()
        teaching.courseModes.choose(mode)
        scheduleRefresh()
    }

    /// Toggles such as captions start asynchronously, so read the state again
    /// after they have had a moment to settle.
    private func scheduleRefresh() {
        refreshState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.refreshState() }
        }
    }

    func refreshState() {
        let picture = UserDefaultsSettingsStore().includesPicture
        if picture != includesPicture { includesPicture = picture }
        var active: Set<ToolbarTool> = []
        if teaching.keystrokes.isActive { active.insert(.keystrokes) }
        if teaching.spotlight.isShowing { active.insert(.spotlight) }
        if teaching.captions.isShowing { active.insert(.captions) }
        if teaching.whiteboard.isVisible { active.insert(.whiteboard) }
        if LiveInk.isShowing { active.insert(.liveDraw) }
        if recording { active.insert(.record) }
        if active != activeTools { activeTools = active }
        let modeID = teaching.courseModes.currentModeID
        if modeID != currentCourseModeID { currentCourseModeID = modeID }
        let clock = ClassCountdown.shared
        let state: Countdown = !clock.isRunning ? .off : clock.isFinished ? .finished : clock.isPaused ? .paused : .running
        if state != countdown { countdown = state }
    }

    fileprivate var courseModes: [CourseMode] { teaching.courseModes.allModes }
}

// MARK: - Views

private struct GraphicalToolsView: View {
    @ObservedObject var tools: GraphicalTools
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 5) {
            if tools.expanded, !tools.opensDown { column.transition(transition(from: .bottom, .bottom)) }
            launcher
                .frame(height: 50 * tools.size.scale)
                .opacity(tools.idle && !tools.expanded ? 0.4 : 1)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5)
                        .onChanged { _ in tools.moveLauncher() }
                        .onEnded { _ in tools.finishMovingLauncher() }
                )
            if tools.expanded, tools.opensDown { column.transition(transition(from: .top, .top)) }
        }
        .padding(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: tools.opensDown ? .top : .bottom)
        .environment(\.chromeIconScale, tools.size.scale)
        // Otherwise VoiceOver gives the launcher the frame of the whole column.
        .accessibilityElement(children: .contain)
        .contentShape(Rectangle())
        .onHover { tools.pointerInside($0) }
        .onExitCommand { tools.collapse() }
    }

    // MARK: Column

    private func transition(from edge: Edge, _ anchor: UnitPoint) -> AnyTransition {
        reduceMotion ? .opacity
            : .move(edge: edge).combined(with: .opacity).combined(with: .scale(scale: 0.92, anchor: anchor))
    }

    private var column: some View {
        // Never taller than its content: no empty glass above the icons.
        let content = GraphicalToolsLayout.columnHeight(items: tools.columnItems, scale: tools.size.scale)
        return list
            .frame(maxHeight: content)
            .chromeSurface(RoundedRectangle(cornerRadius: TeachLensChrome.panelCorner * tools.size.scale, style: .continuous))
    }

    /// Top to bottom: More, then the pinned tools reading down toward the
    /// launcher, then the "left out of recordings" marker. Icons arrive from
    /// the launcher upward.
    private var list: some View {
        let pinned = tools.pinnedInOrder
        return ScrollView {
            VStack(spacing: GraphicalToolsLayout.rowSpacing) {
                moreMenu.staggered(pinned.count + 1)
                ForEach(Array(pinned.reversed().enumerated()), id: \.element) { index, tool in
                    toolView(tool).staggered(pinned.count - index)
                }
                Image(systemName: "eye.slash")
                    .font(.system(size: 12 * tools.size.scale, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: GraphicalToolsLayout.markerHeight * tools.size.scale)
                    .contentShape(Rectangle())
                    .help(L10n.t("For you only: left out of TeachLens recordings and mirroring. On newer macOS versions a meeting app that shares the whole screen may still show it.",
                                 "只給老師看：TeachLens 的錄影與鏡像不會錄到它。較新的 macOS 上，會議軟體分享「整個螢幕」時仍可能看得到。"))
                    .accessibilityLabel(L10n.t("Left out of recordings", "不會錄進影片"))
                    .staggered(0)
            }
            .padding(.vertical, GraphicalToolsLayout.columnPadding / 2)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func toolView(_ tool: ToolbarTool) -> some View {
        switch tool {
        case .courseModes:
            menu(tool) { courseModeItems }
        case .keystrokes:
            toggleButton(tool, .toggleKeystrokes)
        case .spotlight:
            toggleButton(tool, .toggleSpotlight)
        case .captions:
            toggleButton(tool, .toggleCaptions)
        case .whiteboard:
            toggleButton(tool, .toggleWhiteboard)
        case .draw:
            actionButton(tool, .activateDrawWithoutZoom)
        case .liveDraw:
            toggleButton(tool, .toggleLiveInk, keepsOpen: false)
        case .breakTimer:
            menu(tool) { timerItems }
        case .zoom:
            menu(tool) { zoomItems }
        case .screenshot:
            menu(tool) { screenshotItems }
        case .clipboard:
            menu(tool) { clipboardItems }
        case .record:
            if tools.recording {
                VStack(spacing: GraphicalToolsLayout.rowSpacing) {
                    recordingButton("stop.circle.fill", L10n.t("Stop Recording", "停止錄影"), .red, .toggleRecording(region: false))
                    recordingButton(pauseSymbol, pauseTitle, .orange, .togglePauseRecording)
                }
            } else {
                menu(tool) { recordItems }
            }
        }
    }

    private var pauseTitle: String {
        tools.recordingPaused ? L10n.t("Resume Recording", "繼續錄影") : L10n.t("Pause Recording", "暫停錄影")
    }
    private var pauseSymbol: String { tools.recordingPaused ? "play.circle.fill" : "pause.circle.fill" }

    private func recordingButton(_ symbol: String, _ title: String, _ tint: Color, _ command: AppCommand) -> some View {
        Button { tools.run(command) } label: { Image(systemName: symbol) }
            .buttonStyle(ChromeIconButtonStyle(isOn: true, tint: tint))
            .toolTip(title, tools)
            .accessibilityLabel(title)
    }

    // MARK: Menu contents (shared by pinned icons and "More")

    @ViewBuilder private var courseModeItems: some View {
        ForEach(tools.courseModes) { mode in
            MenuChoice(mode.name, mode.symbol, isOn: mode.id == tools.currentCourseModeID) { tools.apply(mode) }
        }
    }

    @ViewBuilder private var timerItems: some View {
        if tools.countdown != .off {
            countdownItem(L10n.t("One More Minute", "加 1 分鐘"), "goforward.60") { $0.addMinute() }
            if tools.countdown == .paused {
                countdownItem(L10n.t("Resume Countdown", "繼續倒數"), "play.fill") { $0.togglePause() }
            } else if tools.countdown == .running {
                countdownItem(L10n.t("Pause Countdown", "暫停倒數"), "pause.fill") { $0.togglePause() }
            }
            countdownItem(L10n.t("Stop Countdown", "停止倒數"), "xmark") { $0.stop() }
            Divider()
        }
        ForEach(ClassCountdown.presets, id: \.self) { minutes in
            countdownItem(L10n.t("Countdown \(minutes) min", "課堂倒數 \(minutes) 分鐘"), "timer") { $0.start(seconds: minutes * 60) }
        }
        countdownItem(L10n.t("Other Length…", "自訂時間…"), "slider.horizontal.3") { $0.startCustom() }
        Divider()
        item(L10n.t("Full-Screen Break", "全螢幕休息"), "cup.and.saucer", .toggleBreakTimer)
    }

    private func countdownItem(_ title: String, _ symbol: String, _ action: @escaping (ClassCountdown) -> Void) -> some View {
        Button {
            tools.collapseForMenu()
            action(ClassCountdown.shared)
        } label: {
            Label(title, systemImage: symbol)
        }
    }

    @ViewBuilder private var clipboardItems: some View {
        ClipboardMenuItems(entries: ClipboardMenu.entries()) { tools.collapseForMenu() }
    }

    @ViewBuilder private var zoomItems: some View {
        item(L10n.t("Static Zoom", "靜態放大"), "plus.magnifyingglass", .activateStaticZoom)
        item(L10n.t("Live Zoom", "即時放大"), "dot.viewfinder", .activateLiveZoom)
    }

    @ViewBuilder private var screenshotItems: some View {
        item(L10n.t("Copy Region", "複製區域"), "doc.on.clipboard", .snipRegion(save: false))
        item(L10n.t("Save Region", "儲存區域"), "square.and.arrow.down", .snipRegion(save: true))
        Divider()
        item(L10n.t("Get Text and QR Codes", "擷取文字與 QR 碼"), "text.viewfinder", .snipOcr)
        Toggle(L10n.t("Join Lines into Paragraphs", "文字自動合併成段落"),
               isOn: Binding(get: { OcrService.joinsLines }, set: { OcrService.joinsLines = $0 }))
    }

    @ViewBuilder private var recordItems: some View {
        item(L10n.t("Entire Screen", "全螢幕"), "display", .toggleRecording(region: false))
        item(L10n.t("Region", "區域"), "rectangle.dashed", .toggleRecording(region: true))
        Divider()
        MenuChoice(L10n.t("Show My Picture", "顯示我的頭像"), isOn: tools.includesPicture) { tools.togglePicture() }
    }

    /// An unpinned tool as a "More" entry.
    @ViewBuilder
    private func moreEntry(_ tool: ToolbarTool) -> some View {
        switch tool {
        case .courseModes:
            Menu { courseModeItems } label: { Label(tool.title, systemImage: tool.symbol) }
        case .zoom:
            Menu { zoomItems } label: { Label(tool.title, systemImage: tool.symbol) }
        case .screenshot:
            Menu { screenshotItems } label: { Label(tool.title, systemImage: tool.symbol) }
        case .record:
            if tools.recording {
                item(L10n.t("Stop Recording", "停止錄影"), "stop.circle.fill", .toggleRecording(region: false))
                item(pauseTitle, pauseSymbol, .togglePauseRecording)
            } else {
                Menu { recordItems } label: { Label(tool.title, systemImage: tool.symbol) }
            }
        case .clipboard:
            Menu { clipboardItems } label: { Label(tool.title, systemImage: tool.symbol) }
        case .keystrokes: item(tool.title, tool.symbol, .toggleKeystrokes)
        case .spotlight: item(tool.title, tool.symbol, .toggleSpotlight)
        case .captions: item(tool.title, tool.symbol, .toggleCaptions)
        case .whiteboard: item(tool.title, tool.symbol, .toggleWhiteboard)
        case .draw: item(tool.title, tool.symbol, .activateDrawWithoutZoom)
        case .liveDraw: item(tool.title, tool.symbol, .toggleLiveInk)
        case .breakTimer:
            Menu { timerItems } label: { Label(tool.title, systemImage: tool.symbol) }
        }
    }

    private var moreMenu: some View {
        Menu {
            if !tools.unpinned.isEmpty {
                Section(L10n.t("Other tools", "其他工具")) {
                    ForEach(tools.unpinned) { tool in moreEntry(tool) }
                }
            }
            Section(L10n.t("Capture and demo", "擷取與示範")) {
                item(L10n.t("Copy Panorama", "複製長截圖"), "rectangle.split.1x2", .startPanorama(save: false))
                item(L10n.t("Save Panorama", "儲存長截圖"), "square.and.arrow.down", .startPanorama(save: true))
                #if !TEACHLENS_APP_STORE
                item(L10n.t("Auto Typing", "自動打字"), "keyboard", .startDemoType)
                #endif
                item(L10n.t("Mirror Window", "鏡像視窗"), "rectangle.on.rectangle",
                     .toggleDemoMirror(scope: .screen))
            }
            Menu {
                ForEach(ToolbarTool.allCases) { tool in
                    MenuChoice(tool.title, tool.symbol, isOn: tools.pinned.contains(tool)) { tools.togglePinned(tool) }
                }
                Divider()
                Section(L10n.t("Button size", "按鈕大小")) {
                    ForEach(ToolbarSize.allCases) { option in
                        MenuChoice(option.title, isOn: option == tools.size) { tools.setSize(option) }
                    }
                }
                Divider()
                Button { tools.resetPinned() } label: {
                    Label(L10n.t("Back to the default six", "回復預設六項"), systemImage: "arrow.counterclockwise")
                }
            } label: {
                Label(L10n.t("Customize Toolbar", "自訂工具列"), systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .chromeIconMenu()
        .toolTip(L10n.t("More tools", "更多工具"), tools)
        .accessibilityLabel(L10n.t("More tools", "更多工具"))
    }

    // MARK: Building blocks

    private func toggleButton(_ tool: ToolbarTool, _ command: AppCommand, keepsOpen: Bool = true) -> some View {
        let on = tools.activeTools.contains(tool)
        let state = on ? L10n.t("On", "開啟") : L10n.t("Off", "關閉")
        return Button { tools.run(command, keepsOpen: keepsOpen) } label: { Image(systemName: tool.symbol) }
            .buttonStyle(ChromeIconButtonStyle(isOn: on))
            .toolTip(tools.help(for: tool, state: state), tools)
            .accessibilityLabel(tool.title)
            .accessibilityValue(state)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func actionButton(_ tool: ToolbarTool, _ command: AppCommand) -> some View {
        Button { tools.run(command) } label: { Image(systemName: tool.symbol) }
            .buttonStyle(ChromeIconButtonStyle())
            .toolTip(tools.help(for: tool), tools)
            .accessibilityLabel(tool.title)
    }

    private func menu<Content: View>(_ tool: ToolbarTool, @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            Image(systemName: tool.symbol)
        }
        .chromeIconMenu()
        .toolTip(tools.help(for: tool), tools)
        .accessibilityLabel(tool.title)
    }

    private func item(_ title: String, _ systemName: String, _ command: AppCommand) -> some View {
        Button { tools.run(command) } label: { Label(title, systemImage: systemName) }
    }

    // MARK: Launcher

    static let maxDots = 4

    /// A status dot per tool that is on; with more than four, how many there are.
    private var statusDots: some View {
        let on = ToolbarTool.allCases.filter { tools.activeTools.contains($0) }
        return HStack(spacing: 3) {
            if on.count > Self.maxDots {
                Text("\(on.count)")
                    .font(.system(size: 8 * tools.size.scale, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
            } else {
                ForEach(on) { tool in
                    Circle().fill(tool.dotColor).frame(width: 4, height: 4)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: tools.activeTools)
    }

    /// In class the closed launcher shows how long the class has been going on;
    /// it turns red during a recording, like the sign it stands in for.
    @ViewBuilder private func launcherSign(_ symbol: String) -> some View {
        let scale = tools.size.scale
        if let minutes = tools.classMinutes, !tools.expanded {
            HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                Text("\(minutes)").font(.system(size: 14 * scale, weight: .semibold, design: .rounded).monospacedDigit())
                Text(L10n.t("m", "分")).font(.system(size: 9 * scale, weight: .medium))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 16 * scale, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
        }
    }

    @ViewBuilder private var launcher: some View {
        let title = tools.expanded
            ? L10n.t("Close Toolbar", "收合工具列")
            : tools.classMinutes.map { L10n.t("Open Toolbar · in class for \($0) min", "展開工具列 · 已上課 \($0) 分") }
                ?? L10n.t("Open Toolbar", "展開工具列")
        let symbol = tools.expanded ? (tools.opensDown ? "chevron.up" : "chevron.down") : (tools.recording ? "record.circle.fill" : "square.grid.2x2")
        let onNames = ToolbarTool.allCases.filter { tools.activeTools.contains($0) }.map(\.title)
        let control = Button { tools.toggleExpanded() } label: {
            launcherSign(symbol)
                .foregroundStyle(tools.recording && !tools.expanded ? Color.red : Color.primary)
                .frame(width: 36 * tools.size.scale, height: 36 * tools.size.scale)
                .overlay(alignment: .bottom) {
                    if !tools.expanded { statusDots.offset(y: -3) }
                }
                .contentShape(Circle())
        }
        .toolTip(title, tools)
        .accessibilityLabel(title)
        .accessibilityValue([tools.classMinutes.map { L10n.t("In class for \($0) min", "已上課 \($0) 分") },
                             onNames.isEmpty ? nil : L10n.t("On: ", "開啟中：") + onNames.joined(separator: L10n.t(", ", "、"))]
            .compactMap { $0 }.joined(separator: L10n.t("; ", "；")))
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            control.buttonStyle(.glass).buttonBorderShape(.circle).glassBase(Circle())
        } else {
            control.buttonStyle(.plain).chromeSurface(Circle())
        }
        #else
        control.buttonStyle(.plain).chromeSurface(Circle())
        #endif
    }
}

// MARK: - Panel

private final class ToolsPanel: NSPanel {
    var onDismiss: (() -> Void)?

    override var canBecomeKey: Bool { NSWorkspace.shared.isVoiceOverEnabled }
    override var canBecomeMain: Bool { false }
    // It may cover the menu bar and the Dock.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    override func resignKey() {
        super.resignKey()
        onDismiss?()
    }
}

private extension View {
    /// macOS draws tooltips in windows of its own, which would be in the film.
    func toolTip(_ text: String, _ tools: GraphicalTools) -> some View {
        help(tools.recording ? "" : text)
    }
}
