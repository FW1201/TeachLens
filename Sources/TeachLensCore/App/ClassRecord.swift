import AppKit

/// What a class leaves behind: the transcript and the whiteboard. Offered once
/// at the end of class, saved together in one folder.
@MainActor
final class ClassRecord {
    private let startedAt = Date()
    private let captions: CaptionController
    private let whiteboard: WhiteboardController
    private let transcriptMark: CaptionController.Mark
    private let pagesAtStart: [WhiteboardPage]

    init(captions: CaptionController, whiteboard: WhiteboardController) {
        self.captions = captions
        self.whiteboard = whiteboard
        transcriptMark = captions.mark()
        pagesAtStart = whiteboard.document.pages
    }

    private var transcript: String? {
        let segments = captions.transcript(since: transcriptMark)
        return segments.isEmpty ? nil : CaptionFormatter.plainText(segments)
    }

    /// The pages written on in this class; the whiteboard also keeps older ones.
    private var pages: [WhiteboardPage] {
        whiteboard.document.pages.filter { !$0.isEmpty && !pagesAtStart.contains($0) }
    }

    /// The question to ask; nil when the class left nothing.
    var summary: String? {
        switch (transcript != nil, !pages.isEmpty) {
        case (true, true): return L10n.t("Save the transcript and the whiteboard?", "要儲存逐字稿和白板嗎？")
        case (true, false): return L10n.t("Save the transcript?", "要儲存逐字稿嗎？")
        case (false, true): return L10n.t("Save the whiteboard?", "要儲存白板嗎？")
        case (false, false): return nil
        }
    }

    func save() {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let panel = NSSavePanel()
        panel.title = L10n.t("Save Class Record", "儲存課堂紀錄")
        panel.message = L10n.t("A folder with everything from this class is created.", "會建立一個資料夾，放這堂課的所有內容。")
        panel.nameFieldLabel = L10n.t("Folder name:", "資料夾名稱：")
        panel.nameFieldStringValue = L10n.t("Class", "課堂紀錄") + " " + stamp.string(from: startedAt)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            // The dialog has already asked before replacing something.
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let transcript {
                try transcript.write(to: folder.appendingPathComponent(L10n.t("Transcript", "逐字稿") + ".txt"),
                                     atomically: true, encoding: .utf8)
            }
            if !pages.isEmpty {
                var document = WhiteboardDocument()
                document.pages = pages
                try WhiteboardRenderer.pdfData(document)
                    .write(to: folder.appendingPathComponent(L10n.t("Whiteboard", "白板") + ".pdf"), options: .atomic)
            }
            GlassToast.shared.show(
                symbol: "checkmark.circle.fill", title: L10n.t("Class record saved", "課堂紀錄已儲存"),
                message: folder.lastPathComponent, tint: .green,
                action: GlassToast.Action(title: L10n.t("Show", "顯示")) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                })
        } catch {
            ExportFeedback.failed(error)
        }
    }
}
