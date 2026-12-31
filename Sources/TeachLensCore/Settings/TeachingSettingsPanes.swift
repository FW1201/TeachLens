import AppKit
import SwiftUI

/// Settings ▸ 字幕 / Captions.
struct CaptionSettingsPane: View {
    let controller: CaptionController
    let loadAppSettings: () -> AppSettings
    @State private var draft = CaptionSettings()
    @State private var running = false
    @State private var hasTranscript = false
    @State private var onThisMac = true
    @State private var hasRecording = false
    @State private var didLoad = false
    @StateObject private var recorder = ShortcutRecorder()

    var body: some View {
        Form {
            Section {
                Toggle(L10n.t("Live captions", "即時字幕"), isOn: $running)
                Picker(L10n.t("Language", "語言"), selection: $draft.localeIdentifier) {
                    ForEach(CaptionSettings.languages, id: \.id) { Text($0.title).tag($0.id) }
                }
                Text(onThisMac
                     ? L10n.t("This language is recognized on this Mac; your voice stays here.",
                              "這個語言在這台 Mac 上辨識，聲音不會送出去。")
                     : L10n.t("This language needs Apple’s servers: while captions are on, your voice is sent to Apple.",
                              "這個語言要用 Apple 的伺服器辨識，字幕開啟時，你的聲音會送到 Apple。"))
                    .font(.caption).foregroundStyle(.secondary)
                if draft.localeIdentifier == CaptionSettings.mixed {
                    Text(L10n.t("Words appear as you speak; after each pause the sentence is checked again and corrected.",
                                "說話時先顯示文字；每次停頓後會重新核對整句，並修正其中的英文。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent(L10n.t("Text size", "字級")) {
                    HStack {
                        Slider(value: $draft.fontSize, in: 16...72, step: 2).frame(width: 180)
                        Text("\(Int(draft.fontSize)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Picker(L10n.t("Position", "位置"), selection: $draft.atTop) {
                    Text(L10n.t("Top of the screen", "螢幕上緣")).tag(true)
                    Text(L10n.t("Bottom of the screen", "螢幕下緣")).tag(false)
                }
                .pickerStyle(.segmented)
                LabeledContent(L10n.t("Shortcut", "快捷鍵")) {
                    ShortcutButton(recorder: recorder, keyCode: $draft.toggleKeyCode, modifiers: $draft.toggleModifiers)
                }
                if let conflict = HotkeyConflicts.conflict(
                    keyCode: draft.toggleKeyCode,
                    modifiers: draft.toggleModifiers,
                    app: loadAppSettings(),
                    ignoring: "Live Captions"
                ) {
                    Label(L10n.t("Also used by \(ShortcutCard.title(for: conflict)). Pick another shortcut.", "已被「\(ShortcutCard.title(for: conflict))」使用，請換一組。"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Text(L10n.t("Check names and terms before publishing a transcript.", "逐字稿發佈前，請校對人名與專有名詞。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.t("Transcript", "逐字稿")) {
                HStack {
                    Button { controller.exportSRT() } label: { Label(".srt", systemImage: "captions.bubble") }
                    Button { controller.exportVTT() } label: { Label(".vtt", systemImage: "globe") }
                    Button { controller.exportTXT() } label: { Label(".txt", systemImage: "doc.plaintext") }
                    Spacer()
                    Button(role: .destructive) { controller.clearTranscript() } label: { Label(L10n.t("Clear", "清除"), systemImage: "trash") }
                        .disabled(!hasTranscript)
                }
                Button {
                    controller.exportLastRecording()
                } label: {
                    Label(L10n.t("Export captions for the last recording (.srt)", "匯出上一段錄影的字幕（.srt）"),
                          systemImage: "record.circle")
                }
                .disabled(!hasRecording)
                Text(L10n.t("You choose where each file is saved; TeachLens then offers to show it in Finder.",
                            "每次匯出都會讓你選擇存放位置，存好後可直接在 Finder 中顯示。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear {
            follow()
            onThisMac = CaptionController.recognizesOnThisMac(draft.localeIdentifier)
            didLoad = true
        }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: TeachingState.didChange)) { _ in follow() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in follow() }
        .onChange(of: draft.localeIdentifier) { _, id in onThisMac = CaptionController.recognizesOnThisMac(id) }
        .onChange(of: draft) { _, value in
            guard didLoad, value != controller.settings else { return }
            controller.update { $0 = value }
            follow()
        }
        .onChange(of: running) { _, value in
            guard didLoad, value != controller.isShowing else { return }
            controller.toggle()
            // Without a permission the captions stay off, and so does the switch.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                follow()
            }
        }
    }

    /// Captions also change from the menu, a shortcut or a course mode; an old
    /// copy here must never overwrite that.
    private func follow() {
        if draft != controller.settings { draft = controller.settings }
        if running != controller.isShowing { running = controller.isShowing }
        if hasTranscript == controller.transcript.isEmpty { hasTranscript = !controller.transcript.isEmpty }
        if hasRecording != (controller.lastRecording != nil) { hasRecording = controller.lastRecording != nil }
    }
}

/// Settings ▸ 課程模式 / Course Modes.
struct CourseModeSettingsPane: View {
    let controller: CourseModeController
    @State private var modes: [CourseMode] = []
    @State private var current: String?

    var body: some View {
        Form {
            Section(L10n.t("Modes", "模式")) {
                ForEach(modes) { mode in
                    HStack {
                        Image(systemName: mode.symbol).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.name)
                            Text(summary(mode)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if mode.id == current {
                            Text(L10n.t("In use", "使用中")).font(.caption).foregroundStyle(.green)
                        }
                        Button {
                            controller.choose(mode)
                        } label: {
                            Label(L10n.t("Apply", "套用"), systemImage: "checkmark.circle")
                        }
                    }
                }
            }
            Section {
                HStack {
                    Button { controller.saveCurrent() } label: { Label(L10n.t("Save as mode…", "存成新模式…"), systemImage: "plus.square.on.square") }
                    Button { controller.importModes() } label: { Label(L10n.t("Import…", "匯入…"), systemImage: "square.and.arrow.down") }
                    Button { controller.exportModes() } label: { Label(L10n.t("Export…", "匯出…"), systemImage: "square.and.arrow.up") }
                        .disabled(!hasCustomModes)
                    Spacer()
                    Button(role: .destructive) { controller.removeCustomModes() } label: { Label(L10n.t("Remove…", "移除自訂…"), systemImage: "trash") }
                        .disabled(!hasCustomModes)
                }
                Text(L10n.t("Restoring a mode at launch never turns on the microphone or the break timer.",
                            "重開 TeachLens 時會回到上次的模式，但不會自動開麥克風或計時器。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear(perform: follow)
        .onReceive(NotificationCenter.default.publisher(for: TeachingState.didChange)) { _ in follow() }
    }

    private var hasCustomModes: Bool { modes.contains { !$0.isBuiltIn } }

    /// Modes are also chosen and saved from the menu and the toolbar.
    private func follow() {
        if modes != controller.allModes { modes = controller.allModes }
        if current != controller.currentModeID { current = controller.currentModeID }
    }

    private func summary(_ mode: CourseMode) -> String {
        var parts: [String] = []
        if mode.keystrokes {
            parts.append(mode.keystrokeFilter == .none ? L10n.t("every key", "每個鍵") : L10n.t("shortcuts", "快捷鍵"))
        }
        if mode.spotlight { parts.append(L10n.t("spotlight", "聚光燈")) }
        if mode.cursorHighlight { parts.append(L10n.t("cursor ring", "游標光圈")) }
        if mode.captions { parts.append(L10n.t("captions", "字幕")) }
        if mode.startBreakTimer { parts.append(L10n.t("break timer", "休息計時")) }
        return parts.isEmpty ? L10n.t("everything off", "全部關閉") : parts.joined(separator: " · ")
    }
}

/// Settings ▸ 白板 / Whiteboard.
struct WhiteboardSettingsPane: View {
    let controller: WhiteboardController
    let model: ToolSettingsModel

    var body: some View {
        Form {
            Section {
                HotKeyRow(model: model, title: L10n.t("Shortcut", "快捷鍵"), hotKey: .whiteboard)
                LabeledContent(L10n.t("Pages", "頁數"), value: "\(controller.pageCount)")
                Button { controller.show() } label: { Label(L10n.t("Open whiteboard", "打開白板"), systemImage: "rectangle.and.pencil.and.ellipsis") }
            }
            Section(L10n.t("Export", "匯出")) {
                HStack {
                    Button { controller.exportPDF() } label: { Label(L10n.t("All pages as PDF…", "全部頁面存成 PDF…"), systemImage: "doc.richtext") }
                    Button { controller.exportPNG() } label: { Label(L10n.t("Current page as PNG…", "本頁存成 PNG…"), systemImage: "photo") }
                }
                LabeledContent(L10n.t("Auto-saved to", "自動保存位置")) {
                    Button(controller.saveLocation.deletingLastPathComponent().lastPathComponent) {
                        NSWorkspace.shared.activateFileViewerSelecting([controller.saveLocation])
                    }
                    .buttonStyle(.link)
                }
                Text(L10n.t("Keys in the whiteboard: P pen · H highlighter · L laser · E eraser · V move · A arrow · O ellipse · T text · ← → pages · ⌘Z undo · ⇧⌘Z redo · ⌘V paste a picture or text.",
                            "白板中的按鍵：P 畫筆 · H 螢光筆 · L 雷射筆 · E 橡皮擦 · V 移動 · A 箭頭 · O 圓形 · T 文字 · ← → 換頁 · ⌘Z 復原 · ⇧⌘Z 重做 · ⌘V 貼上圖片或文字。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
