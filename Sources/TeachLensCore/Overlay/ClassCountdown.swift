import AppKit
import SwiftUI

/// "課堂倒數": a small Liquid Glass countdown in the top-right corner of the
/// shared screen, for activities such as a three-minute discussion. Unlike
/// the full-screen break timer it covers nothing; students see it. When time
/// is up it turns red, plays a sound, and leaves after a few seconds.
@MainActor
final class ClassCountdown {
    static let shared = ClassCountdown()
    static let presets: [Int] = [1, 3, 5]
    private static let lastKey = "classCountdownSeconds"
    private static let lastMinutesKey = "classCountdownMinutes" // before beta.9

    private let model = CountdownModel()
    private var panel: NSPanel?
    private var timer: Timer?
    private var endTime: Date?
    private var leaving: Task<Void, Never>?

    private(set) var isRunning = false {
        didSet { if isRunning != oldValue { TeachingState.changed() } }
    }
    var isPaused: Bool { model.paused }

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
        NSApp.activate(ignoringOtherApps: true)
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

    func stop() {
        guard isRunning else { return }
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
        NSSound(named: "Glass")?.play()
        leaving = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        let size = CountdownView.size
        if let screen = PresentationDisplay.screen() {
            let visible = screen.visibleFrame
            panel.setFrame(NSRect(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 16,
                                  width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
        withAnimation(TeachLensChrome.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
            model.visible = true
        }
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
}

private struct CountdownView: View {
    static let size = NSSize(width: 268, height: 84)

    @ObservedObject var model: CountdownModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.finished ? "bell.fill" : model.paused ? "pause.fill" : "timer")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(model.finished ? Color.red : model.paused ? Color.orange : Color.accentColor)
                .symbolEffect(.bounce, value: model.finished)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.finished ? L10n.t("Time's up", "時間到") : CountdownLength.text(model.remaining))
                    .font(.system(size: model.finished ? 22 : 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(model.finished ? Color.red : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(model.paused ? L10n.t("Paused", "已暫停") : L10n.t("Class countdown", "課堂倒數"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            controls
                // Quiet for the students until the teacher reaches for them.
                .opacity(hovering ? 1 : 0.45)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .chromeSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(6)
        .onHover { hovering = $0 }
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.92, anchor: .topTrailing)
        .animation(.easeOut(duration: 0.2), value: model.remaining)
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
