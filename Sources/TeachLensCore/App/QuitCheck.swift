import AppKit

/// What quitting now would interrupt or lose, and the question about it.
enum QuitCheck {
    enum Concern: Equatable {
        case recording
        /// Sentences of the transcript that aren't in any file.
        case transcript(Int)
        case inClass

        var explanation: String {
            switch self {
            case .recording:
                return L10n.t("A recording is running. If you quit now, everything up to here is kept and TeachLens reminds you of it next time.",
                              "錄影還在進行。現在結束的話，到目前為止的內容會保留，下次打開 TeachLens 會提醒你。")
            case .transcript(let sentences):
                return L10n.t("The transcript has \(sentences) sentence(s) you haven’t saved. They are gone after quitting.",
                              "逐字稿還有 \(sentences) 句沒有存檔，結束後就會消失。")
            case .inClass:
                return L10n.t("A class is running. Your setup before class comes back.", "還在上課中。結束後會還原上課前的設定。")
            }
        }
    }

    /// What the first button does. The others are Cancel and, when something
    /// would be interrupted or lost, Quit Anyway.
    enum Offer: Equatable { case stopRecording, saveTranscript, endClass }

    static func concerns(recording: Bool, unsaved: Int, inClass: Bool) -> [Concern] {
        var found: [Concern] = []
        if recording { found.append(.recording) }
        if unsaved > 0 { found.append(.transcript(unsaved)) }
        if inClass { found.append(.inClass) }
        return found
    }

    static func offer(for concerns: [Concern]) -> Offer? {
        switch concerns.first {
        case .recording: return .stopRecording
        case .transcript: return .saveTranscript
        case .inClass: return .endClass
        case nil: return nil
        }
    }

    enum Answer: Equatable { case accept(Offer), quit, cancel }

    @MainActor
    static func ask(_ concerns: [Concern]) -> Answer {
        guard let offer = offer(for: concerns) else { return .quit }
        let alert = NSAlert()
        alert.messageText = L10n.t("Quit TeachLens?", "要結束 TeachLens 嗎？")
        alert.informativeText = concerns.map(\.explanation).joined(separator: "\n\n")
        switch offer {
        case .stopRecording: alert.addButton(withTitle: L10n.t("Stop and Save Video…", "停止並儲存影片…"))
        case .saveTranscript: alert.addButton(withTitle: L10n.t("Save and Quit…", "存檔並結束…"))
        case .endClass: alert.addButton(withTitle: L10n.t("End Class and Quit", "下課並結束"))
        }
        alert.addButton(withTitle: L10n.t("Cancel", "取消"))
        if offer != .endClass {
            alert.addButton(withTitle: L10n.t("Quit Anyway", "直接結束")).hasDestructiveAction = true
        }
        if let icon = TeachLensAppIcon.standardIcon() { alert.icon = icon }
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .accept(offer)
        case .alertThirdButtonReturn: return .quit
        default: return .cancel
        }
    }
}
