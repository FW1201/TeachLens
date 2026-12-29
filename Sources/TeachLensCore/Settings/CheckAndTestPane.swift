import AppKit
import AVFoundation
import SwiftUI

/// Settings ▸ 總覽與測試 / Check & Test: which build this is, whether the
/// permissions are in place, and a button to try each feature without its
/// shortcut, with a visible result.
struct CheckAndTestPane: View {
    let controllers: TeachingControllers
    @ObservedObject private var center: TestCenter
    @State private var results: [String: String] = [:]
    @State private var copied = false
    @StateObject private var microphone = MicrophoneCheck()
    @State private var microphones = Microphones()

    /// Which microphone each feature uses right now.
    private struct Microphones {
        /// Nil when recordings leave the microphone out, or none is connected.
        var recording: AVCaptureDevice?
        var captions: AVCaptureDevice?
        var recordsVoice = false

        @MainActor static func current() -> Microphones {
            let settings = UserDefaultsSettingsStore().load()
            return Microphones(recording: settings.recordMicrophone ? AudioDevices.microphone(forID: settings.microphoneDeviceID) : nil,
                               captions: AVCaptureDevice.default(for: .audio), recordsVoice: settings.recordMicrophone)
        }

        /// The one to listen to: the recording's, or else the captions'.
        var tested: AVCaptureDevice? { recording ?? captions }
    }

    init(controllers: TeachingControllers) {
        self.controllers = controllers
        _center = ObservedObject(wrappedValue: controllers.testCenter)
    }

    var body: some View {
        Form {
            Section(L10n.t("This build", "這個版本")) {
                LabeledContent(L10n.t("Version", "版本"), value: "\(AppInfo.version) · \(AppInfo.commit)")
                LabeledContent(L10n.t("Build", "類型"), value: AppInfo.isDevBuild
                               ? L10n.t("Development (separate permissions)", "開發版（權限與正式版分開）")
                               : L10n.t("Release", "正式版"))
                HStack {
                    Button {
                        let text = center.diagnostics(keystrokes: controllers.keystrokes,
                                                      spotlight: controllers.spotlight,
                                                      captions: controllers.captions)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? L10n.t("Copied", "已複製") : L10n.t("Copy diagnostics", "複製診斷資訊"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    Button {
                        OnboardingController.shared?.show()
                    } label: {
                        Label(L10n.t("Open the welcome guide", "重新開啟新手引導"), systemImage: "sparkles")
                    }
                }
            }

            Section(L10n.t("Before class: permissions", "課前檢查：權限")) {
                ForEach(center.permissions) { check in
                    HStack(spacing: 10) {
                        Image(systemName: icon(for: check.state))
                            .foregroundStyle(color(for: check.state))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(check.title)
                            Text(check.purpose).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if check.state != .granted {
                            Button { center.fix(check) } label: { Label(L10n.t("Fix…", "修正…"), systemImage: "wrench.and.screwdriver") }
                        }
                    }
                }
                HStack {
                    Text(L10n.t("After allowing Screen Recording, Input Monitoring or Auto Typing, reopen TeachLens.",
                                "開啟「螢幕錄製」「輸入監控」或自動打字的權限後，請重新打開 TeachLens。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    RelaunchButton()
                }
            }

            microphoneSection

            Section(L10n.t("Try each feature (no shortcut needed)", "逐項測試（不用快捷鍵）")) {
                testRow("keys", L10n.t("Keystroke display demo", "按鍵顯示示範"),
                        L10n.t("Plays ⌘C, ⇧⌘4, ⌘Z ×3 on screen", "畫面播放 ⌘C、⇧⌘4、⌘Z ×3")) {
                    controllers.keystrokes.playDemo()
                }
                testRow("spot", L10n.t("Spotlight (5 seconds)", "聚光燈（5 秒）"), nil) {
                    let wasOn = controllers.spotlight.spotlightOn
                    controllers.spotlight.setSpotlight(true)
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        controllers.spotlight.setSpotlight(wasOn)
                    }
                }
                testRow("pulse", L10n.t("Find my cursor", "找游標光圈"), nil) {
                    controllers.spotlight.pulseNow()
                }
                testRow("caption", L10n.t("Sample caption", "字幕示範"),
                        L10n.t("No microphone needed", "不需要麥克風")) {
                    if !controllers.captions.showSample() {
                        results["caption"] = L10n.t("Stop live captions before the demo", "請先停止即時字幕再播放示範")
                    }
                }
                testRow("board", L10n.t("Open whiteboard", "打開白板"), nil) {
                    controllers.whiteboard.show()
                }
                testRow("zoom", L10n.t("Static zoom", "靜態放大"), L10n.t("Esc to exit", "按 Esc 離開")) {
                    controllers.run(.activateStaticZoom)
                }
                testRow("draw", L10n.t("Draw on screen", "畫筆"), L10n.t("Esc to exit", "按 Esc 離開")) {
                    controllers.run(.activateDrawWithoutZoom)
                }
                testRow("live", L10n.t("Live zoom", "即時放大"), L10n.t("Esc to exit", "按 Esc 離開")) {
                    controllers.run(.activateLiveZoom)
                }
                testRow("break", L10n.t("Break timer", "休息計時器"), L10n.t("Esc to exit", "按 Esc 離開")) {
                    controllers.run(.toggleBreakTimer)
                }
                testRow("snip", L10n.t("Snip a region", "截取區域"), L10n.t("Copies to the clipboard", "複製到剪貼簿")) {
                    controllers.run(.snipRegion(save: false))
                }
                testRow("text", L10n.t("Get text and QR codes", "擷取文字與 QR 碼"),
                        L10n.t("Drag over some text; it is copied", "框選有文字的地方，結果會複製到剪貼簿")) {
                    controllers.run(.snipOcr)
                }
                testRow("record", L10n.t("Record the screen", "錄製螢幕"), L10n.t("Press again to stop", "再按一次停止")) {
                    controllers.run(.toggleRecording(region: false))
                }
                testRow("countdown", L10n.t("Class countdown (15 seconds)", "課堂倒數（15 秒）"),
                        L10n.t("Orange for the last ten seconds, then a sound", "最後 10 秒變橘色，時間到有聲音")) {
                    ClassCountdown.shared.tryOut()
                }
                testRow("qr", L10n.t("Large QR code", "大型 QR 碼"),
                        L10n.t("Opens the TeachLens page; Esc to close", "內容是 TeachLens 網頁，按 Esc 關閉")) {
                    QRCodeWindow.shared.show(AppInfo.repositoryURL)
                }
            }

            Section(L10n.t("Course modes", "課程模式")) {
                Text(L10n.t("Trying Break starts a timer. Exit it separately with Esc.",
                            "試用「休息」會啟動計時器；請另外按 Esc 結束計時。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(CourseMode.builtIns) { mode in
                        Button(mode.name) {
                            controllers.courseModes.saveRestorePoint()
                            controllers.courseModes.choose(mode)
                            results["modes"] = "✓ " + mode.name
                        }
                    }
                }
                HStack {
                    Button {
                        if controllers.courseModes.hasRestorePoint {
                            controllers.courseModes.restoreTestState()
                            results["modes"] = L10n.t("Restored", "已還原")
                        } else {
                            results["modes"] = L10n.t("No previous test setup", "沒有可還原的試用設定")
                        }
                    } label: {
                        Label(L10n.t("Restore previous setup", "回到原本設定"), systemImage: "arrow.uturn.backward")
                    }
                    if let result = results["modes"] {
                        Text(result).foregroundStyle(.green).font(.caption)
                    }
                }
            }

            Section(L10n.t("Shortcut check", "快捷鍵接收測試")) {
                Text(L10n.t("Press any TeachLens shortcut (for example ⌃0). If nothing appears here, the shortcut did not reach TeachLens.",
                            "按任一 TeachLens 快捷鍵（例如 ⌃0）。這裡沒有出現名稱，代表快捷鍵沒有送到 TeachLens。"))
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent(L10n.t("Last received", "最後收到")) {
                    if let name = center.lastShortcut, let at = center.lastShortcutAt {
                        Text("\(name) · \(at.formatted(date: .omitted, time: .standard))").foregroundStyle(.green)
                    } else {
                        Text(L10n.t("Nothing yet", "尚未收到")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear {
            center.refreshPermissions()
            microphones = .current()
        }
        .onDisappear { microphone.stop() }
        // Closing the window doesn't always make a pane disappear.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow)?.styleMask.contains(.titled) == true { microphone.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .merge(with: NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: RunLoop.main)) { _ in
            microphone.stop()
            microphones = .current()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            center.refreshPermissions()
            microphones = .current()
        }
    }

    // MARK: Microphone

    private var microphoneSection: some View {
        Section(L10n.t("Before class: microphone", "課前檢查：麥克風")) {
            let none = L10n.t("No microphone connected", "沒有接麥克風")
            LabeledContent(L10n.t("Recording uses", "錄影使用"),
                           value: microphones.recordsVoice ? microphones.recording?.localizedName ?? none
                               : L10n.t("Off — turn it on in Record", "不錄麥克風，可在「錄影」開啟"))
            LabeledContent(L10n.t("Captions use", "字幕使用"), value: microphones.captions?.localizedName ?? none)
            HStack(spacing: 12) {
                SoundBar(value: microphone.bar)
                Button {
                    microphone.isListening ? microphone.stop() : listen()
                } label: {
                    Label(microphone.isListening ? L10n.t("Stop", "停止") : L10n.t("Try the Microphone", "試試麥克風"),
                          systemImage: microphone.isListening ? "stop.fill" : "mic")
                }
                .disabled(microphones.tested == nil)
            }
            Text(microphoneNote).font(.caption).foregroundStyle(microphone.result == .silent ? .orange : .secondary)
        }
    }

    private var microphoneNote: String {
        switch microphone.result {
        case .listening: return L10n.t("Say something. The bar should move with your voice.", "說句話，音量條應該會跟著動。")
        case .heard: return L10n.t("Your voice comes in.", "收得到你的聲音。")
        case .silent:
            return L10n.t("Nothing heard yet. Check the mute switch, or choose another microphone.",
                          "還沒聽到聲音。請檢查靜音鍵，或換一支麥克風。")
        case nil:
            let name = microphones.tested?.localizedName
            return name.map { L10n.t("Listens to “\($0)” for up to 30 seconds and saves nothing.", "會聽「\($0)」最多 30 秒，不會存下聲音。") }
                ?? L10n.t("Connect a microphone first.", "請先接上麥克風。")
        }
    }

    private func listen() {
        microphones = .current()
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphone.start(microphones.tested)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in
                Task { @MainActor in
                    center.refreshPermissions()
                    if granted { microphone.start(Microphones.current().tested) }
                }
            }
        default:
            if let check = center.permissions.first(where: { $0.id == "mic" }) { center.fix(check) }
        }
    }

    private func testRow(_ id: String, _ title: String, _ note: String?, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if let result = results[id] {
                Text(result).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                results[id] = nil
                action()
                // Dispatch is not proof that permissions were granted or that an
                // overlay appeared; invite the teacher to verify the result.
                if id != "caption" || results[id] != L10n.t("Stop live captions before the demo", "請先停止即時字幕再播放示範") {
                    results[id] = L10n.t("Requested — check the screen", "已送出操作，請確認畫面")
                }
            } label: {
                Label(L10n.t("Run", "立即測試"), systemImage: "play.fill")
            }
        }
    }

    private func icon(for state: PermissionCheck.State) -> String {
        switch state {
        case .granted: return "checkmark.circle.fill"
        case .missing: return "xmark.octagon.fill"
        case .notAsked: return "questionmark.circle"
        }
    }

    private func color(for state: PermissionCheck.State) -> Color {
        switch state {
        case .granted: return .green
        case .missing: return .red
        case .notAsked: return .orange
        }
    }
}

/// How loud the microphone is right now.
private struct SoundBar: View {
    let value: Double

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(value > 0.97 ? Color.orange : .green)
                    .frame(width: value > 0 ? max(space.size.height, space.size.width * value) : 0)
            }
        }
        .frame(height: 8)
        .animation(.linear(duration: 0.07), value: value)
        .accessibilityElement()
        .accessibilityLabel(L10n.t("Volume", "音量"))
        .accessibilityValue("\(Int(value * 100))%")
    }
}
