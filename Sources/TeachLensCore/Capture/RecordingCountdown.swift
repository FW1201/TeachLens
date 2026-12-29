import AppKit
import SwiftUI

/// How large the recorded picture is.
enum RecordingSize {
    /// `pixels`, or for a smaller file the largest size of the same shape that
    /// fits a Full HD picture, lying or standing. Never larger than the screen.
    static func fitted(width: Int, height: Int, fullHD: Bool) -> (width: Int, height: Int) {
        let long = Double(max(width, height)), short = Double(min(width, height))
        guard fullHD, short > 0 else { return (width, height) }
        let scale = min(1920 / long, 1080 / short)
        guard scale < 1 else { return (width, height) }
        // Video is stored in pairs of pixels.
        func even(_ value: Int) -> Int { max(2, Int((Double(value) * scale / 2).rounded()) * 2) }
        return (even(width), even(height))
    }
}

/// "3, 2, 1" in the middle of what will be recorded. Only the teacher sees it.
/// The 1 stays until the first picture is taken, so its going means "now".
@MainActor
final class RecordingCountdown {
    static let seconds = 3

    private let model = RecordingCountdownModel()
    private var panel: NSPanel?
    private var counting: Task<Bool, Never>?

    var isCounting: Bool { counting != nil }

    /// Counts down over `area` (screen coordinates). False when it was cancelled.
    func run(over area: CGRect) async -> Bool {
        model.left = Self.seconds
        show(over: area)
        let task = Task { @MainActor [model] in
            for left in stride(from: Self.seconds, to: 0, by: -1) {
                model.left = left
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return false }
            }
            return true
        }
        counting = task
        let finished = await task.value
        counting = nil
        if !finished { hide() }
        return finished
    }

    func cancel() {
        counting?.cancel()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(over area: CGRect) {
        let host = NSHostingView(rootView: RecordingCountdownView(model: model))
        let size = host.fittingSize
        let panel = NSPanel(contentRect: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                                width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        TeacherWindows.register(panel)
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

@MainActor
private final class RecordingCountdownModel: ObservableObject {
    @Published var left = RecordingCountdown.seconds
}

private struct RecordingCountdownView: View {
    @ObservedObject var model: RecordingCountdownModel

    var body: some View {
        VStack(spacing: 2) {
            Text("\(model.left)")
                .font(.system(size: 88, weight: .semibold, design: .rounded).monospacedDigit())
            Text(L10n.t("Press the shortcut again to cancel", "再按一次快捷鍵可取消"))
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 30).padding(.top, 14).padding(.bottom, 20)
        .chromeSurface(RoundedRectangle(cornerRadius: TeachLensChrome.panelCorner, style: .continuous))
        .padding(12)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("Recording starts in \(model.left)", "\(model.left) 秒後開始錄影"))
    }
}
