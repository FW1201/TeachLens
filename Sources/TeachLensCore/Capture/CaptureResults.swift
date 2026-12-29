import AppKit
import ImageIO
import SwiftUI

/// What happens to a finished screenshot or recognised text: it is copied (or
/// saved), kept in "Recent Captures" until TeachLens quits, and shown on a
/// small card with the next steps.
@MainActor
final class CaptureResults: ObservableObject {
    static let shared = CaptureResults()
    static let limit = 20

    struct Item: Identifiable {
        enum Content {
            /// Stored compressed, so twenty screenshots stay small in memory.
            case picture(png: Data, scale: CGFloat)
            case text(String)
        }

        let id = UUID()
        let date = Date()
        let content: Content
        let thumbnail: NSImage?
        var pixelSize: CGSize?
    }

    /// Newest first. Only TeachLens's own captures, never the clipboard at large.
    @Published private(set) var items: [Item] = []

    /// Puts a picture or a text on the whiteboard. Set by AppDelegate.
    var addPictureToWhiteboard: ((CGImage) -> Void)?
    var addTextToWhiteboard: ((String) -> Void)?

    private var settingsStore: SettingsStore?
    private var access: UserSelectedResourceAccess?
    private let card = CaptureCard()

    func configure(settingsStore: SettingsStore, access: UserSelectedResourceAccess) {
        self.settingsStore = settingsStore
        self.access = access
    }

    // MARK: New captures

    /// Copies a screenshot. `scale` is its pixels per point. While the screen
    /// is zoomed the pointer is hidden, so a plain notice replaces the card.
    func copy(_ image: CGImage, scale: CGFloat, transcript: String = "", showsCard: Bool = true) {
        ImageExporter.copyToPasteboard(image, scale: scale, transcript: transcript)
        let item = remember(image, scale: scale)
        let title = L10n.t("Copied — paste with ⌘V", "已複製，按 ⌘V 貼上")
        if showsCard, let item {
            card.show(.picture(image, scale: scale, thumbnail: item.thumbnail), title: title)
        } else {
            GlassToast.shared.show(symbol: "doc.on.clipboard", title: title, tint: .green)
        }
    }

    /// Saves a screenshot the way Settings says: straight into the chosen
    /// folder, or through a Save dialog. `aroundDialog` lets a full-screen
    /// overlay step aside while the dialog is open.
    func save(_ image: CGImage, scale: CGFloat, aroundDialog: (() -> Void) -> Void = { $0() }) {
        guard let settingsStore, let access else { return }
        let settings = settingsStore.load()
        if settings.copySnipToClipboardOnSave { ImageExporter.copyToPasteboard(image, scale: scale) }
        remember(image, scale: scale)
        var saved: URL?
        if settings.saveSnipToDirectory {
            saved = ImageExporter.writeToDirectory(image, scale: scale, directoryPath: settings.snipSaveDirectory,
                                                   userSelectedResourceAccess: access)
        }
        if saved == nil {
            aroundDialog { saved = ImageExporter.presentSavePanel(for: image, scale: scale) }
        }
        guard let url = saved else { return }
        GlassToast.shared.show(
            symbol: "checkmark.circle.fill", title: L10n.t("Screenshot saved", "截圖已儲存"),
            message: url.lastPathComponent, tint: .green,
            action: GlassToast.Action(title: L10n.t("Show", "顯示")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
    }

    /// Copies the text and QR codes found in a screenshot.
    func recognizeText(in image: CGImage, showsCard: Bool = true) {
        Task { @MainActor in
            let text = await OcrService.recognize(image)
            guard !text.isEmpty else {
                GlassToast.shared.show(symbol: "text.viewfinder", title: L10n.t("No text found", "沒有找到文字"),
                                       message: L10n.t("Try a larger region, or zoom in first.", "試試框大一點，或先放大再擷取。"),
                                       tint: .orange, duration: 3)
                return
            }
            copyText(text, showsCard: showsCard)
        }
    }

    func copyText(_ text: String, showsCard: Bool = true) {
        Self.setClipboard(text)
        remember(text)
        let title = L10n.t("Text copied — paste with ⌘V", "文字已複製，按 ⌘V 貼上")
        if showsCard {
            card.show(.text(text), title: title)
        } else {
            GlassToast.shared.show(symbol: "text.viewfinder", title: title,
                                   message: RecognizedText.menuTitle(text, limit: 40), tint: .green, duration: 3)
        }
    }

    // MARK: Recent captures

    func copyAgain(_ item: Item) {
        switch item.content {
        case .picture(let png, let scale):
            guard let image = Self.image(from: png) else { return NSSound.beep() }
            ImageExporter.copyToPasteboard(image, scale: scale)
        case .text(let text):
            Self.setClipboard(text)
        }
        GlassToast.shared.show(symbol: "doc.on.clipboard", title: L10n.t("Copied — paste with ⌘V", "已複製，按 ⌘V 貼上"),
                               tint: .green)
    }

    func forgetAll() {
        items = []
        card.hide()
    }

    static func setClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @discardableResult
    private func remember(_ image: CGImage, scale: CGFloat) -> Item? {
        guard let png = ImageExporter.pngData(image, scale: scale) else { return nil }
        let item = Item(content: .picture(png: png, scale: scale), thumbnail: Self.thumbnail(of: image),
                        pixelSize: CGSize(width: image.width, height: image.height))
        insert(item)
        return item
    }

    private func remember(_ text: String) {
        items.removeAll {
            if case .text(let old) = $0.content { return old == text }
            return false
        }
        insert(Item(content: .text(text), thumbnail: nil))
    }

    private func insert(_ item: Item) {
        items.insert(item, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    private static func image(from png: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A copy small enough for the card, drawn once.
    private static func thumbnail(of image: CGImage) -> NSImage? {
        let limit = CGSize(width: 480, height: 280)
        let ratio = min(1, limit.width / CGFloat(image.width), limit.height / CGFloat(image.height))
        let width = max(1, Int(CGFloat(image.width) * ratio)), height = max(1, Int(CGFloat(image.height) * ratio))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: width / 2, height: height / 2))
    }
}

// MARK: - Card

/// The card at the bottom left after a capture. It leaves by itself unless the
/// pointer rests on it, and is left out of recordings.
@MainActor
private final class CaptureCard {
    enum Content {
        case picture(CGImage, scale: CGFloat, thumbnail: NSImage?)
        case text(String)
    }

    @MainActor
    final class Model: ObservableObject {
        @Published var title = ""
        @Published var content: Content = .text("")
        @Published var visible = false
        var hide: () -> Void = {}
        var hovering: (Bool) -> Void = { _ in }
    }

    static let duration: TimeInterval = 6

    private let model = Model()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(_ content: Content, title: String) {
        model.title = title
        model.content = content
        model.hide = { [weak self] in self?.hide() }
        model.hovering = { [weak self] inside in
            if inside { self?.hideTask?.cancel() } else { self?.scheduleHide() }
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 300, height: 220)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(NSRect(x: visible.minX + 10, y: visible.minY + 10, width: size.width, height: size.height),
                           display: true)
        }
        panel.orderFrontRegardless()
        withAnimation(TeachLensChrome.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
            model.visible = true
        }
        scheduleHide()
    }

    func hide() {
        hideTask?.cancel()
        withAnimation(.easeIn(duration: 0.18)) { model.visible = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
            // Let go of a full-size screenshot.
            self.model.content = .text("")
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 220),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        TeacherWindows.register(panel)
        panel.contentView = FirstClickHostingView(rootView: CaptureCardView(model: model))
        return panel
    }
}

private struct CaptureCardView: View {
    @ObservedObject var model: CaptureCard.Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 244

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(model.title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                Button { model.hide() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(ChromeIconButtonStyle())
                .environment(\.chromeIconScale, 0.8)
                .accessibilityLabel(L10n.t("Close", "關閉"))
            }
            preview
            HStack(spacing: 6) { actions }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .teachLensButtons()
        }
        .frame(width: Self.width)
        .padding(14)
        .chromeSurface(RoundedRectangle(cornerRadius: TeachLensChrome.panelCorner, style: .continuous))
        .padding(14)
        .onHover { model.hovering($0) }
        .opacity(model.visible ? 1 : 0)
        .offset(y: model.visible || reduceMotion ? 0 : 12)
    }

    @ViewBuilder private var preview: some View {
        switch model.content {
        case .picture(_, _, let thumbnail):
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: Self.width, maxHeight: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    .frame(maxWidth: .infinity)
            }
        case .text(let text):
            Text(text)
                .font(.system(size: 12))
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var actions: some View {
        switch model.content {
        case .picture(let image, let scale, _):
            button(L10n.t("Save…", "儲存…")) { CaptureResults.shared.save(image, scale: scale) }
            button(L10n.t("Get Text", "擷取文字")) { CaptureResults.shared.recognizeText(in: image) }
            button(L10n.t("Whiteboard", "放到白板")) { CaptureResults.shared.addPictureToWhiteboard?(image) }
        case .text(let text):
            if text.contains("\n") {
                button(L10n.t("Join Lines", "合併成段落")) {
                    CaptureResults.shared.copyText(RecognizedText.joined(text))
                }
            }
            if let link = RecognizedText.link(in: text) {
                button("QR") { QRCodeWindow.shared.show(link) }
            }
            button(L10n.t("Whiteboard", "放到白板")) { CaptureResults.shared.addTextToWhiteboard?(text) }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title) {
            model.hide()
            action()
        }
    }
}
