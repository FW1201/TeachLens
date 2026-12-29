import AppKit

/// Feedback after saving a file: a notice with "Show", or an alert when it failed.
@MainActor
enum ExportFeedback {
    static func saved(_ url: URL, title: String? = nil) {
        GlassToast.shared.show(
            symbol: "checkmark.circle.fill", title: title ?? L10n.t("Saved", "已儲存"),
            message: url.lastPathComponent, tint: .green,
            action: GlassToast.Action(title: L10n.t("Show", "顯示")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
    }

    static func failed(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("Couldn’t save the file", "無法儲存檔案")
        alert.informativeText = error.localizedDescription
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        alert.runModal()
    }
}
