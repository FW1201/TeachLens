import AppKit
import SwiftUI

/// Where the class countdown sits: kept as the distance from the top-right
/// corner, so it lands in the same place on another screen. Free of AppKit
/// state so the self-tests can check it.
enum CountdownPlacement {
    static let margin: CGFloat = 16

    static func frame(size: CGSize, offset: CGSize, in visible: CGRect) -> CGRect {
        let x = visible.maxX - offset.width - size.width
        let y = visible.maxY - offset.height - size.height
        return CGRect(x: max(visible.minX, min(x, visible.maxX - size.width)),
                      y: max(visible.minY, min(y, visible.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    static func offset(of frame: CGRect, in visible: CGRect) -> CGSize {
        CGSize(width: max(0, visible.maxX - frame.maxX), height: max(0, visible.maxY - frame.maxY))
    }
}

/// How large students see the countdown.
enum CountdownSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    static let key = "classCountdownSize"

    static var current: CountdownSize {
        UserDefaults.standard.string(forKey: key).flatMap(CountdownSize.init(rawValue:)) ?? .small
    }

    var id: String { rawValue }

    var scale: CGFloat {
        switch self {
        case .small: return 1
        case .medium: return 1.5
        case .large: return 2.25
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

/// "課堂倒數": a small Liquid Glass countdown in the top-right corner of the
/// shared screen, for activities such as a three-minute discussion. Unlike
/// the full-screen break timer it covers nothing; students see it. The last
/// ten seconds are orange; when time is up it turns red, plays a sound, and
/// leaves after a few seconds. It can be dragged anywhere.
@MainActor
final class ClassCountdown {
    static let shared = ClassCountdown()
    static let presets: [Int] = [1, 3, 5]
    private static let lastKey = "classCountdownSeconds"
    private static let lastMinutesKey = "classCountdownMinutes" // before beta.9
    private static let positionKey = "classCountdownPosition"
    /// From here on the time is shown in orange.
    nonisolated static let lastSeconds = 10

    private let model = CountdownModel()
    private var panel: NSPanel?
    private var timer: Timer?
    private var endTime: Date?
    private var leaving: Task<Void, Never>?

    private(set) var isRunning = false {
        didSet { if isRunning != oldValue { TeachingState.changed() } }
    }
    var isPaused: Bool { model.paused }
    var isFinished: Bool { model.finished }

    /// Control+Shift+T: start with the last length, or stop.
    func toggle() {
        isRunning ? stop() : start(seconds: lastLength)
    }

    private var lastLength: Int {
        let defaults = UserDefaults.standard
        let seconds = defaults.integer(forKey: Self.lastKey)
        if seconds > 0 { return seconds }
        let minutes = defaults.integer(forKey: Self.lastMinutesKey)
        return minutes > 0 ? minutes * 60 : 180
    }

    func start(seconds: Int) {
        UserDefaults.standard.set(seconds, forKey: Self.lastKey)
        run(seconds)
        show()
    }

    /// Fifteen seconds for Check & Test. The usual length stays as it was.
    func tryOut() {
        run(15)
        show()
    }

    /// Asks for any other length, then starts.
    func startCustom() {
        let alert = NSAlert()
        alert.messageText = L10n.t("Class countdown", "課堂倒數")
        alert.informativeText = L10n.t("Minutes, or minutes:seconds — for example 8 or 2:30.", "輸入分鐘，或「分:秒」，例如 8 或 2:30。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
        field.stringValue = CountdownLength.text(lastLength)
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.t("Start", "開始"))
        alert.addButton(withTitle: L10n.t("Cancel", "取消"))
        alert.window.initialFirstResponder = field
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let seconds = CountdownLength.seconds(from: field.stringValue) else { return NSSound.beep() }
        start(seconds: seconds)
    }

    func addMinute() {
        guard isRunning else { return }
        if model.finished {
            run(60)
        } else if model.paused {
            model.remaining = min(model.remaining + 60, CountdownLength.maximum)
        } else if let endTime {
            self.endTime = min(endTime.addingTimeInterval(60), Date().addingTimeInterval(TimeInterval(CountdownLength.maximum)))
            update()
        }
    }

    func togglePause() {
        guard isRunning, !model.finished else { return }
        if model.paused {
            run(model.remaining)
        } else {
            update()
            guard !model.finished else { return }
            stopTimer()
            model.paused = true
        }
        TeachingState.changed()
    }

    /// The teacher stops the countdown. A slip of the shortcut shouldn't cost
    /// the class its time, so the notice can bring it back.
    func stop() {
        guard isRunning else { return }
        let left = model.finished ? 0 : model.remaining
        let paused = model.paused
        leave()
        guard left > 0 else { return }
        GlassToast.shared.show(
            symbol: "timer", title: L10n.t("Countdown stopped", "已停止課堂倒數"),
            message: L10n.t("\(CountdownLength.text(left)) left", "還剩 \(CountdownLength.text(left))"),
            action: GlassToast.Action(title: L10n.t("Bring Back", "恢復")) { [weak self] in
                guard let self, !self.isRunning else { return }
                self.run(left)
                if paused { self.togglePause() }
                self.show()
            })
    }

    private func leave() {
        stopTimer()
        isRunning = false
        withAnimation(.easeIn(duration: 0.2)) { model.visible = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !self.isRunning else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func run(_ seconds: Int) {
        stopTimer()
        endTime = Date().addingTimeInterval(TimeInterval(seconds))
        model.finished = false
        model.paused = false
        isRunning = true
        update()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        leaving?.cancel()
        leaving = nil
        timer?.invalidate()
        timer = nil
        endTime = nil
    }

    private func update() {
        guard let endTime else { return }
        let remaining = max(0, Int(ceil(endTime.timeIntervalSinceNow)))
        if model.remaining != remaining { model.remaining = remaining }
        guard remaining == 0, !model.finished else { return }
        stopTimer()
        model.finished = true
        TeachingState.changed()
        NSSound(named: "Glass")?.play()
        leaving = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.leave()
        }
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        if let screen = PresentationDisplay.screen() { place(in: screen.visibleFrame) }
        panel.orderFrontRegardless()
        withAnimation(TeachLensChrome.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
            model.visible = true
        }
    }

    // MARK: Size and position

    private func place(in visible: CGRect) {
        let size = CountdownSize.current
        if model.scale != size.scale { model.scale = size.scale }
        let saved = UserDefaults.standard.dictionary(forKey: Self.positionKey)
        let offset = CGSize(width: saved?["right"] as? Double ?? CountdownPlacement.margin,
                            height: saved?["top"] as? Double ?? CountdownPlacement.margin)
        panel?.setFrame(CountdownPlacement.frame(size: CountdownView.size(scale: size.scale), offset: offset, in: visible),
                        display: true)
    }

    func setSize(_ size: CountdownSize) {
        UserDefaults.standard.set(size.rawValue, forKey: CountdownSize.key)
        if let visible = currentScreen?.visibleFrame { place(in: visible) }
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.positionKey)
        if let visible = currentScreen?.visibleFrame { place(in: visible) }
    }

    private var currentScreen: NSScreen? {
        guard let panel, panel.isVisible else { return nil }
        return panel.screen ?? PresentationDisplay.screen()
    }

    private var dragOffset: NSPoint?

    fileprivate func drag() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let grip = dragOffset ?? NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
        dragOffset = grip
        panel.setFrameOrigin(NSPoint(x: mouse.x - grip.x, y: mouse.y - grip.y))
    }

    fileprivate func endDrag() {
        guard dragOffset != nil, let panel, let visible = currentScreen?.visibleFrame else { return }
        dragOffset = nil
        let offset = CountdownPlacement.offset(of: panel.frame, in: visible)
        UserDefaults.standard.set(["right": Double(offset.width), "top": Double(offset.height)], forKey: Self.positionKey)
        place(in: visible)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Students should see the countdown in shared screens and recordings.
        panel.sharingType = .readOnly
        CaptureContent.screenshot.mark(panel)
        panel.contentView = FirstClickHostingView(rootView: CountdownView(model: model))
        self.panel = panel
        return panel
    }
}

@MainActor
private final class CountdownModel: ObservableObject {
    @Published var remaining = 0
    @Published var finished = false
    @Published var paused = false
    @Published var visible = false
    @Published var scale: CGFloat = 1

    var isEnding: Bool { !finished && remaining <= ClassCountdown.lastSeconds }
}

private struct CountdownView: View {
    static func size(scale: CGFloat) -> NSSize { NSSize(width: 292 * scale, height: 90 * scale) }

    @ObservedObject var model: CountdownModel
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timeColor: Color {
        model.finished ? .red : model.isEnding ? .orange : .primary
    }

    var body: some View {
        let scale = model.scale
        HStack(spacing: 10 * scale) {
            Image(systemName: model.finished ? "bell.fill" : model.paused ? "pause.fill" : "timer")
                .font(.system(size: 18 * scale, weight: .semibold))
                .foregroundStyle(model.finished ? Color.red : model.paused || model.isEnding ? Color.orange : Color.accentColor)
                .symbolEffect(.bounce, value: model.finished && !reduceMotion)
                .frame(width: 22 * scale)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.finished ? L10n.t("Time's up", "時間到") : CountdownLength.text(model.remaining))
                    .font(.system(size: (model.finished ? 26 : 36) * scale, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .foregroundStyle(timeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(model.paused ? L10n.t("Paused", "已暫停") : L10n.t("Class countdown", "課堂倒數"))
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            controls
                // Quiet for the students until the teacher reaches for them.
                .opacity(hovering ? 1 : 0.45)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .padding(.leading, 14 * scale)
        .padding(.trailing, 8 * scale)
        .padding(.vertical, 8 * scale)
        .chromeSurface(RoundedRectangle(cornerRadius: TeachLensChrome.panelCorner * scale, style: .continuous))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { _ in ClassCountdown.shared.drag() }
            .onEnded { _ in ClassCountdown.shared.endDrag() })
        .contextMenu {
            ForEach(CountdownSize.allCases) { size in
                MenuChoice(size.title, isOn: size.scale == scale) { ClassCountdown.shared.setSize(size) }
            }
            Divider()
            Button(L10n.t("Back to the Top-Right Corner", "回到右上角")) { ClassCountdown.shared.resetPosition() }
        }
        .padding(6 * scale)
        .environment(\.chromeIconScale, scale > 1 ? 1.2 : 1)
        .onHover { hovering = $0 }
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible || reduceMotion ? 1 : 0.92, anchor: .topTrailing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.remaining)
        .accessibilityElement(children: .contain)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            button("goforward.60", L10n.t("One more minute", "加 1 分鐘")) { ClassCountdown.shared.addMinute() }
            if !model.finished {
                button(model.paused ? "play.fill" : "pause.fill",
                       model.paused ? L10n.t("Go on", "繼續") : L10n.t("Pause", "暫停")) { ClassCountdown.shared.togglePause() }
            }
            button("xmark", L10n.t("Stop countdown", "停止倒數")) { ClassCountdown.shared.stop() }
        }
    }

    private func button(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(ChromeIconButtonStyle())
            .help(title)
            .accessibilityLabel(title)
    }
}
