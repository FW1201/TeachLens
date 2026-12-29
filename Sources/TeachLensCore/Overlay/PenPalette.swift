import AppKit
import SwiftUI

/// The small tool strip at the left edge while drawing on the screen, for
/// teachers who don't know the letter keys (R, L, E …) by heart. It is a window
/// of its own, so its buttons never leave ink, and it is left out of recordings.
@MainActor
final class PenPalette {
    enum Action {
        case tool(AnnotationTool)
        case color(AnnotationColor)
        case width(CGFloat)
        /// Only on the live screen.
        case laser
        case undo, clear, leave
    }

    static let preference = "penPaletteEnabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: preference) as? Bool ?? true }

    static let tools: [AnnotationTool] = [.pen, .highlighter, .line, .arrow, .rectangle, .ellipse, .text]
    static let colors: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .pink, .white, .black]
    static let widths: [CGFloat] = [2, 5, 10, 20]

    /// The real pointer has to show while it is on the strip.
    var onPointerInside: ((Bool) -> Void)?
    var onAction: ((Action) -> Void)?

    private let model: PenPaletteModel
    private var panel: NSPanel?

    /// `isLive`: for the moving screen, with a laser pointer and without text.
    init(isLive: Bool = false) {
        model = PenPaletteModel(isLive: isLive)
    }

    func show(on screen: CGRect, tool: AnnotationTool, color: AnnotationColor, width: CGFloat, laser: Bool = false, stroking: Bool) {
        if model.tool != tool { model.tool = tool }
        if model.color != color { model.color = color }
        if model.width != width { model.width = width }
        if model.laser != laser { model.laser = laser }
        if model.stroking != stroking { model.stroking = stroking }
        if let panel, panel.isVisible { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 60, height: 440)
        panel.setFrame(CGRect(x: screen.minX + 8, y: screen.midY - size.height / 2, width: size.width, height: size.height),
                       display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        onPointerInside?(false)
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
        panel.animationBehavior = .none
        TeacherWindows.register(panel)
        let view = FirstClickHostingView(rootView: PenPaletteView(model: model) { [weak self] in self?.onAction?($0) })
        let container = PointerAreaView(content: view)
        container.onPointerInside = { [weak self] in self?.onPointerInside?($0) }
        panel.contentView = container
        return panel
    }
}

@MainActor
private final class PenPaletteModel: ObservableObject {
    let isLive: Bool
    @Published var laser = false
    @Published var tool: AnnotationTool = .pen
    @Published var color: AnnotationColor = .red
    @Published var width: CGFloat = AnnotationStyle.default.rootWidth
    @Published var stroking = false

    init(isLive: Bool) {
        self.isLive = isLive
    }
}

/// Reports the pointer coming and going even though its window is never key.
@MainActor
private final class PointerAreaView: NSView {
    var onPointerInside: ((Bool) -> Void)?

    init(content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.arrow.set()
        onPointerInside?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerInside?(false)
    }
}

private struct PenPaletteView: View {
    @ObservedObject var model: PenPaletteModel
    let run: (PenPalette.Action) -> Void

    var body: some View {
        VStack(spacing: 4) {
            if model.isLive {
                button("wand.and.rays", L10n.t("Laser Pointer (D) — you can still click the screen", "雷射筆（D），可以照常點按畫面"),
                       isOn: model.laser) { run(.laser) }
            }
            ForEach(PenPalette.tools.filter { !model.isLive || $0 != .text }, id: \.self) { tool in
                button(tool.symbol, tool.help, isOn: !model.laser && model.tool == tool) { run(.tool(tool)) }
            }
            ChromeDivider(vertical: false)
            LazyVGrid(columns: [GridItem(.fixed(18), spacing: 5), GridItem(.fixed(18))], spacing: 5) {
                ForEach(PenPalette.colors, id: \.self) { color in swatch(color) }
            }
            .frame(width: 41)
            ChromeDivider(vertical: false)
            LazyVGrid(columns: [GridItem(.fixed(18), spacing: 5), GridItem(.fixed(18))], spacing: 5) {
                ForEach(Array(PenPalette.widths.enumerated()), id: \.offset) { index, width in widthDot(width, index: index) }
            }
            .frame(width: 41)
            ChromeDivider(vertical: false)
            button("arrow.uturn.backward", L10n.t("Undo (⌘Z)", "復原（⌘Z）")) { run(.undo) }
            button("trash", L10n.t("Clear all (E) — Undo brings it back", "全部清除（E），按復原可救回")) { run(.clear) }
            button("xmark", L10n.t("Leave (Esc)", "離開（Esc）")) { run(.leave) }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 7)
        .chromeSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(8)
        // Out of the way while a stroke is being drawn.
        .opacity(model.stroking ? 0.25 : 1)
        .animation(.easeOut(duration: 0.15), value: model.stroking)
    }

    private func button(_ symbol: String, _ help: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(ChromeIconButtonStyle(isOn: isOn))
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func widthDot(_ width: CGFloat, index: Int) -> some View {
        let isOn = model.width == width
        let title = WhiteboardView.widthTitle(WhiteboardModel.widths[index])
        return Button { run(.width(width)) } label: {
            Circle()
                .fill(Color.primary)
                .frame(width: 4 + CGFloat(index) * 3, height: 4 + CGFloat(index) * 3)
                .frame(width: 18, height: 18)
                .overlay { if isOn { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(L10n.t("Line width: \(title)", "線條粗細：\(title)"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func swatch(_ color: AnnotationColor) -> some View {
        let isOn = model.color == color
        return Button { run(.color(color)) } label: {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .padding(isOn ? 3 : 0)
                .overlay { if isOn { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                .frame(width: 18, height: 18)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.displayName)
        .accessibilityLabel(color.displayName)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private extension AnnotationTool {
    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        }
    }

    var help: String {
        switch self {
        case .pen: L10n.t("Pen (F)", "畫筆（F）")
        case .highlighter: L10n.t("Highlighter (H)", "螢光筆（H）")
        case .line: L10n.t("Line (L, or hold ⇧)", "直線（L，或按住 ⇧）")
        case .arrow: L10n.t("Arrow (A, or hold ⌃⇧)", "箭頭（A，或按住 ⌃⇧）")
        case .rectangle: L10n.t("Box (hold ⌃)", "方框（或按住 ⌃）")
        case .ellipse: L10n.t("Ellipse (hold Tab)", "圓形（或按住 Tab）")
        case .text: L10n.t("Text (T)", "文字（T）")
        }
    }
}
