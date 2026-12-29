import AppKit
import SwiftUI

/// The one notice style TeachLens uses for its own feedback (mode changes,
/// class start/end, exports, privacy pauses): a Liquid Glass capsule at the
/// top centre of the screen under the pointer that fades after a moment.
/// Notices are for the teacher, so TeachLens leaves them out of its recordings.
@MainActor
final class GlassToast {
    static let shared = GlassToast()

    struct Action {
        let title: String
        let handler: @MainActor () -> Void
    }

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private let model = GlassToastModel()
    private var queue = NoticeQueue()
    private var actions: [UUID: @MainActor () -> Void] = [:]

    /// Shows a notice. With an action the notice stays longer and takes clicks.
    /// A notice with a button that is covered by a newer one comes back after it.
    func show(symbol: String, title: String, message: String? = nil, tint: Color = .accentColor,
              action: Action? = nil, duration: TimeInterval? = nil) {
        let content = GlassToastContent(symbol: symbol, title: title, message: message, tint: tint,
                                        actionTitle: action?.title)
        let notice = NoticeQueue.Notice(content: content, duration: duration ?? (action == nil ? 2.0 : 5.0))
        actions[notice.id] = action?.handler
        queue.show(notice, at: Date().timeIntervalSinceReferenceDate)
        actions = actions.filter { queue.contains($0.key) }
        present(notice)
        // For teachers who use VoiceOver.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: [title, message].compactMap { $0 }.joined(separator: "。"),
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }

    private func present(_ notice: NoticeQueue.Notice) {
        model.content = notice.content
        let action = actions[notice.id]
        model.action = { [weak self] in
            // First, so a notice the action shows doesn't bring this one back.
            self?.finish(notice)
            action?()
        }
        let panel = self.panel ?? makePanel()
        panel.ignoresMouseEvents = action == nil
        let size = Self.size(of: model.content)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 12,
                                  width: size.width, height: size.height), display: true)
        }
        withAnimation(TeachLensChrome.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
            model.visible = true
        }
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(notice.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finish(notice)
        }
    }

    /// The notice is over: bring back one it covered, or go away.
    private func finish(_ notice: NoticeQueue.Notice) {
        guard queue.current?.id == notice.id else { return }
        if let next = queue.next(at: Date().timeIntervalSinceReferenceDate) {
            present(next)
        } else {
            fade()
        }
    }

    func hide() {
        queue = NoticeQueue()
        fade()
    }

    /// Ends the notice with this title, for example when the work it reports is done.
    func hide(titled title: String) {
        queue.drop(titled: title)
        if let current = queue.current, current.content.title == title { finish(current) }
    }

    /// The room a notice takes: as wide as its text on one line, up to the
    /// limit in the view, and as high as the text is at that width.
    static func size(of content: GlassToastContent) -> NSSize {
        let model = GlassToastModel()
        model.content = content
        let view = GlassToastView(model: model)
        let width = NSHostingView(rootView: view).fittingSize.width.rounded(.up)
        let fitting = NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: width, height: 400))
        return NSSize(width: width, height: fitting.height.rounded(.up))
    }

    private func fade() {
        hideTask?.cancel()
        withAnimation(.easeIn(duration: 0.2)) { model.visible = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 72),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        TeacherWindows.register(panel)
        let view = FirstClickHostingView(rootView: GlassToastView(model: model))
        // Otherwise the window grows to the height the text would have in its
        // narrowest column: the notice hangs low and blocks clicks around it.
        view.sizingOptions = []
        panel.contentView = view
        self.panel = panel
        return panel
    }
}

struct GlassToastContent: Equatable {
    var symbol: String
    var title: String
    var message: String?
    var tint: Color
    var actionTitle: String?
}

/// The notice on screen and those it covered. Plain feedback is only worth
/// showing now; a notice with a button is an offer the teacher may still want.
struct NoticeQueue {
    struct Notice: Equatable {
        let id = UUID()
        var content: GlassToastContent
        var duration: TimeInterval

        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    private(set) var current: Notice?
    private(set) var covered: [Notice] = []
    private var shownAt: TimeInterval = 0
    /// A notice that comes back stays at least this long.
    static let minimumReturn: TimeInterval = 4

    mutating func show(_ notice: Notice, at now: TimeInterval) {
        drop(titled: notice.content.title)
        if var old = current, old.content.actionTitle != nil, old.content.title != notice.content.title {
            old.duration = max(Self.minimumReturn, old.duration - (now - shownAt))
            covered = Array((covered + [old]).suffix(3))
        }
        current = notice
        shownAt = now
    }

    /// Ends the current notice and returns the one to bring back, if any.
    mutating func next(at now: TimeInterval) -> Notice? {
        current = covered.popLast()
        shownAt = now
        return current
    }

    /// Forgets a covered notice.
    mutating func drop(titled title: String) {
        covered.removeAll { $0.content.title == title }
    }

    func contains(_ id: UUID) -> Bool { current?.id == id || covered.contains { $0.id == id } }
}

@MainActor
final class GlassToastModel: ObservableObject {
    @Published var content = GlassToastContent(symbol: "info.circle", title: "", message: nil, tint: .accentColor,
                                               actionTitle: nil)
    @Published var visible = false
    var action: @MainActor () -> Void = {}
}

struct GlassToastView: View {
    @ObservedObject var model: GlassToastModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let content = model.content
        HStack(spacing: 12) {
            Image(systemName: content.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(content.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                if let message = content.message {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            if let actionTitle = content.actionTitle {
                Button(actionTitle) { model.action() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .teachLensButtons()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .chromeSurface(Capsule())
        .padding(14)
        .opacity(model.visible ? 1 : 0)
        .offset(y: model.visible || reduceMotion ? 0 : -10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
