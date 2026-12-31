import SwiftUI

/// The "Spotlight" pane in Settings (standard SwiftUI controls).
struct SpotlightSettingsPane: View {
    let controller: SpotlightController
    let loadAppSettings: () -> AppSettings

    @State private var draft = SpotlightSettings()
    @State private var spotlightOn = false
    @State private var didLoad = false
    @StateObject private var recorder = ShortcutRecorder()

    var body: some View {
        Form {
            Section {
                Toggle(L10n.t("Spotlight around the pointer", "游標聚光燈"), isOn: $spotlightOn)
                Picker(L10n.t("Shape", "形狀"), selection: $draft.shape) {
                    ForEach(SpotlightShape.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                slider(L10n.t("Size", "大小"), "\(Int(draft.radius)) pt") {
                    Slider(value: $draft.radius, in: SpotlightSettings.radiusRange, step: 10)
                }
                slider(L10n.t("Dimming", "暗度"), "\(Int((draft.dimming * 100).rounded()))%") {
                    Slider(value: $draft.dimming, in: SpotlightSettings.dimmingRange, step: 0.05)
                }
                LabeledContent(L10n.t("Shortcut", "快捷鍵")) {
                    ShortcutButton(recorder: recorder, keyCode: $draft.toggleKeyCode, modifiers: $draft.toggleModifiers)
                }
                if let conflict = HotkeyConflicts.conflict(
                    keyCode: draft.toggleKeyCode,
                    modifiers: draft.toggleModifiers,
                    app: loadAppSettings(),
                    ignoring: "Spotlight"
                ) {
                    Label(L10n.t("Also used by \(ShortcutCard.title(for: conflict)). Pick another shortcut.", "已被「\(ShortcutCard.title(for: conflict))」使用，請換一組。"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                Toggle(L10n.t("Cursor highlight ring", "游標光圈"), isOn: $draft.highlightEnabled)
                Picker(L10n.t("Ring color at rest", "平時的顏色"), selection: $draft.highlightColor) {
                    ForEach(HighlightColor.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                slider(L10n.t("Ring size", "光圈大小"), "\(Int(draft.highlightDiameter)) pt") {
                    Slider(value: $draft.highlightDiameter, in: 30...120, step: 2)
                }
                Text(L10n.t("The ring turns blue while you hold the left button and red for the right one.",
                            "按住左鍵時光圈變藍色，按住右鍵時變紅色。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear {
            follow()
            didLoad = true
        }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: TeachingState.didChange)) { _ in follow() }
        .onChange(of: draft) { _, newValue in
            guard didLoad, newValue != controller.settings else { return }
            controller.update { $0 = newValue }
            follow()
        }
        .onChange(of: spotlightOn) { _, newValue in
            guard didLoad, newValue != controller.isShowing else { return }
            controller.toggleSpotlight()
        }
    }

    /// The menu, a shortcut or a course mode change the spotlight too; an old
    /// copy here must never overwrite that.
    private func follow() {
        if draft != controller.settings { draft = controller.settings }
        if spotlightOn != controller.isShowing { spotlightOn = controller.isShowing }
    }

    private func slider(_ title: String, _ value: String, @ViewBuilder _ slider: () -> some View) -> some View {
        LabeledContent(title) {
            HStack {
                slider().frame(width: 180)
                Text(value).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 52, alignment: .trailing)
            }
        }
    }
}
