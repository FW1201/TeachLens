import AppKit
import SwiftUI

/// The shared look of TeachLens's floating controls (Graphical Mode, the
/// whiteboard toolbars): 30 × 28 icon buttons on a Liquid Glass surface on
/// macOS 26, a regular material before that, and an opaque surface when
/// "Reduce transparency" is on.
enum TeachLensChrome {
    static let iconWidth: CGFloat = 30
    static let iconHeight: CGFloat = 28
    static let iconCorner: CGFloat = 8
    /// Corners of floating panels, and of cards inside a window.
    static let panelCorner: CGFloat = 22
    static let cardCorner: CGFloat = 16

    static var liquidGlassAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    @MainActor static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// Hosts SwiftUI controls that act on the first click even while another app
/// is in front. Without this, macOS spends that click on focusing the window,
/// so floating buttons seem to need two.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Scales the chrome icon buttons (the floating toolbar's Small / Medium /
/// Large setting). 1 is the standard 30 × 28 button.
private struct ChromeIconScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var chromeIconScale: CGFloat {
        get { self[ChromeIconScaleKey.self] }
        set { self[ChromeIconScaleKey.self] = newValue }
    }
}

/// An icon button: hover and pressed feedback, plus a tinted fill when the
/// tool it controls is on.
struct ChromeIconButtonStyle: ButtonStyle {
    var isOn = false
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        ChromeIconBody(label: configuration.label, isPressed: configuration.isPressed, isOn: isOn, tint: tint)
    }
}

private struct ChromeIconBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let isOn: Bool
    let tint: Color
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.chromeIconScale) private var scale

    var body: some View {
        let corner = TeachLensChrome.iconCorner * scale
        label
            // "Aa" and not the word macOS puts in its place in Chinese.
            .environment(\.locale, Locale(identifier: "en"))
            .font(.system(size: 14 * scale, weight: .medium))
            .foregroundStyle(isOn ? tint : Color.primary)
            .frame(width: TeachLensChrome.iconWidth * scale, height: TeachLensChrome.iconHeight * scale)
            .background(
                RoundedRectangle(cornerRadius: corner)
                    .fill(isOn ? tint.opacity(0.22) : Color.primary.opacity(hovering && isEnabled ? 0.09 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: corner))
            .scaleEffect(isPressed ? 0.9 : 1)
            .opacity(isEnabled ? 1 : 0.35)
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.15), value: isOn)
            .onHover { hovering = $0 }
    }
}

extension View {
    /// An icon menu that looks like the icon buttons next to it.
    func chromeIconMenu() -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(ChromeIconButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
    }

    /// Dark Liquid Glass for the white text students read (keystrokes, captions).
    /// A tint alone leaves the glass almost white over a white slide, so the
    /// dark part is a layer of its own (measured over white: 1.3:1 before, 5:1 now).
    @ViewBuilder
    func darkGlass<S: Shape>(_ shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            background(shape.fill(Color.black.opacity(0.58)))
                .glassEffect(.regular, in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            background(shape.fill(Color.black.opacity(0.75)))
        }
        #else
        background(shape.fill(Color.black.opacity(0.75)))
        #endif
    }

    /// A thin layer of the window colour behind clear glass. Without it the
    /// glass takes on a dark slide in light mode (or a white one in dark mode)
    /// and the icons all but disappear (measured: 4.3:1 before and 10.6:1 now,
    /// in dark mode 2.1:1 before and 5.2:1 now).
    func glassBase<S: Shape>(_ shape: S) -> some View {
        background(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.5)))
    }

    /// The floating surface behind a row or column of icon buttons.
    func chromeSurface<S: Shape>(_ shape: S) -> some View {
        modifier(ChromeSurface(shape: shape))
    }
}

private struct ChromeSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.15), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        } else if TeachLensChrome.liquidGlassAvailable {
            glass(content)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
    }

    @ViewBuilder
    private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassBase(shape).glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
        #else
        content.background(.regularMaterial, in: shape)
        #endif
    }
}

/// The translucent backdrop behind every TeachLens window (Settings, whiteboard,
/// welcome guide, video editor), so the windows match the floating glass.
/// macOS makes it opaque when "Reduce transparency" is on.
final class WindowBackdrop: NSVisualEffectView {
    init() {
        super.init(frame: .zero)
        material = .underWindowBackground
        blendingMode = .behindWindow
        state = .active
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Clicks go to the window, as they would on a plain background.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Puts the backdrop under `view`'s other subviews.
    static func install(in view: NSView) {
        let backdrop = WindowBackdrop()
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdrop, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }
}

private struct WindowBackdropView: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowBackdrop { WindowBackdrop() }
    func updateNSView(_ view: WindowBackdrop, context: Context) {}
}

extension NSWindow {
    /// Lets the backdrop run up behind the title bar.
    func useTeachLensChrome() {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
    }
}

extension NSButton {
    /// A push button with the same rounded ends as the SwiftUI ones.
    func useTeachLensShape() {
        bezelStyle = .rounded
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { borderShape = .capsule }
        #endif
    }
}

extension View {
    func windowBackdrop() -> some View {
        background(WindowBackdropView().ignoresSafeArea())
    }

    /// Text buttons have round ends everywhere, like the glass bars.
    func teachLensButtons() -> some View {
        buttonBorderShape(.capsule)
    }
}

/// A color to pick, the same in the whiteboard bar and the pen palette.
struct ChromeSwatch: View {
    let color: Color
    let isOn: Bool

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
            .padding(isOn ? 3.5 : 1)
            .overlay { if isOn { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
            .frame(width: 20, height: 20)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.15), value: isOn)
    }
}

/// A line width to pick, `step` 0 (fine) to 3 (extra bold).
struct ChromeWidthDot: View {
    let step: Int

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 5 + CGFloat(step) * 3))
            .foregroundStyle(Color.primary)
            .frame(width: 20, height: 20)
            .contentShape(Circle())
    }
}

/// Fades and lifts an item in shortly after its container appears, `index`
/// steps after the first, so a column of icons arrives in order instead of
/// all at once. With Reduce Motion the item is simply there.
struct StaggeredAppearance: ViewModifier {
    let index: Int
    var step: Double = 0.018
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 6)
            .onAppear {
                guard !shown, !reduceMotion else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85).delay(Double(index) * step)) {
                    shown = true
                }
            }
    }
}

extension View {
    func staggered(_ index: Int) -> some View { modifier(StaggeredAppearance(index: index)) }
}

/// A thin vertical or horizontal rule between groups of icon buttons.
struct ChromeDivider: View {
    var vertical = true

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: vertical ? 1 : 22, height: vertical ? 18 : 1)
            .padding(vertical ? .horizontal : .vertical, 3)
    }
}

/// A menu entry with the system's own checkmark. Drawing one as the icon stopped
/// working in macOS 27, which hides the icons in menus.
struct MenuChoice: View {
    let title: String
    let symbol: String?
    let isOn: Bool
    let choose: () -> Void

    init(_ title: String, _ symbol: String? = nil, isOn: Bool, choose: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.choose = choose
    }

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in choose() })) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
    }
}
