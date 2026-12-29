import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A large QR code in the middle of the screen, so students can open a link
/// with their phones. Unlike most TeachLens panels it is meant to be shared.
@MainActor
final class QRCodeWindow {
    static let shared = QRCodeWindow()
    /// More text than this makes a code too dense to scan off a projector.
    static let maximumLength = 600

    private var panel: QRPanel?

    /// Shows a QR code for the link (or text) on the clipboard.
    func showClipboard() {
        let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            GlassToast.shared.show(symbol: "qrcode", title: L10n.t("Copy a link first", "請先複製一個連結"), tint: .orange)
            return
        }
        show(RecognizedText.link(in: text) ?? text)
    }

    func show(_ text: String) {
        guard text.count <= Self.maximumLength, let code = Self.code(for: text) else {
            GlassToast.shared.show(symbol: "qrcode", title: L10n.t("This text is too long for a QR code", "文字太長，無法做成 QR 碼"),
                                   tint: .orange, duration: 3)
            return
        }
        close()
        let screen = PresentationDisplay.screen() ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let side = min(visible.width, visible.height) * 0.56
        let panel = QRPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        CaptureContent.screenshot.mark(panel)
        panel.onClose = { [weak self] in self?.close() }
        let view = FirstClickHostingView(rootView: QRCodeView(code: code, text: text, side: side) { [weak self] in self?.close() })
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        // Also after a click elsewhere, or a screenshot of the code.
        EscapeKey.shared.take(for: self) { [weak self] in self?.close() }
    }

    func close() {
        EscapeKey.shared.release(self)
        panel?.orderOut(nil)
        panel = nil
    }

    /// One pixel per module; the view enlarges it without blurring.
    static func code(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

private final class QRPanel: NSPanel {
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

private struct QRCodeView: View {
    let code: CGImage
    let text: String
    let side: CGFloat
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(decorative: code, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: side, height: side)
                .padding(18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel(L10n.t("QR code", "QR 碼"))
            Text(text)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: side)
        }
        .padding(24)
        .chromeSurface(RoundedRectangle(cornerRadius: TeachLensChrome.panelCorner, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(ChromeIconButtonStyle())
                .help(L10n.t("Close (Esc)", "關閉（Esc）"))
                .accessibilityLabel(L10n.t("Close", "關閉"))
                .padding(10)
        }
        .padding(20)
    }
}
