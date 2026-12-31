import AppKit
import AVFoundation
import Speech
import SwiftUI
import UniformTypeIdentifiers

struct CaptionSettings: Codable, Equatable, Sendable {
    var localeIdentifier = "zh-TW"
    var fontSize: Double = 30
    var atTop = false
    var toggleKeyCode = 8          // kVK_ANSI_C
    var toggleModifiers: UInt = (1 << 18) | (1 << 17) // Control+Shift

    /// Chinese with English words and sentences in between.
    static let mixed = "zh-TW+en-US"
    static var canMix: Bool { if #available(macOS 26.0, *) { true } else { false } }

    static let languages: [(id: String, title: String)] = (canMix ? [(mixed, "中文＋English（混合）")] : []) + [
        ("zh-TW", "中文（台灣）"), ("zh-CN", "中文（简体）"), ("en-US", "English (US)"),
        ("en-GB", "English (UK)"), ("ja-JP", "日本語"), ("ko-KR", "한국어"),
    ]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case localeIdentifier, fontSize, atTop, toggleKeyCode, toggleModifiers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionSettings()
        localeIdentifier = try c.decodeIfPresent(String.self, forKey: .localeIdentifier) ?? d.localeIdentifier
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        atTop = try c.decodeIfPresent(Bool.self, forKey: .atTop) ?? d.atTop
        toggleKeyCode = try c.decodeIfPresent(Int.self, forKey: .toggleKeyCode) ?? d.toggleKeyCode
        toggleModifiers = try c.decodeIfPresent(UInt.self, forKey: .toggleModifiers) ?? d.toggleModifiers
    }
}

struct CaptionSettingsStore {
    static let defaultsKey = "captionSettings"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> CaptionSettings {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let settings = try? JSONDecoder().decode(CaptionSettings.self, from: data) else { return CaptionSettings() }
        return settings
    }

    func save(_ settings: CaptionSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// Notices speech that recognition gives no words for, which happens when
/// macOS's recognizer gets stuck without an error.
struct VoiceWatch: Sendable {
    private var pause = PauseDetector()
    private var voiced: TimeInterval = 0
    /// Seconds of speech to wait for. Noise is no speech, so it doubles each
    /// time starting over didn't help.
    private(set) var patience: TimeInterval = 6

    var isUnheard: Bool { voiced >= patience }

    mutating func add(level: Double, duration: TimeInterval) {
        pause.add(level: level, duration: duration)
        if pause.quietFor == 0 { voiced += duration }
    }

    mutating func heardWords() {
        voiced = 0
        patience = 6
    }

    mutating func startedOver() {
        voiced = 0
        patience = min(patience * 2, 96)
    }
}

/// Feeds microphone buffers to the current recognition request from the
/// audio thread.
final class CaptionAudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var sink: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var lastBufferAt: TimeInterval = 0
    private var voice = VoiceWatch()

    func setRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        self.request = request
    }

    /// The recognizer for two languages takes the sound instead of a request.
    func setSink(_ sink: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        self.sink = sink
    }

    /// When the microphone last delivered sound (system uptime).
    var heardAt: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return lastBufferAt
    }

    /// Someone has been speaking for a while and no words came.
    var isUnheard: Bool {
        lock.lock(); defer { lock.unlock() }
        return voice.isUnheard
    }

    func heardWords() {
        lock.lock(); defer { lock.unlock() }
        voice.heardWords()
    }

    func startedOver() {
        lock.lock(); defer { lock.unlock() }
        voice.startedOver()
    }

    func resetVoice() {
        lock.lock(); defer { lock.unlock() }
        voice = VoiceWatch()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        lastBufferAt = ProcessInfo.processInfo.systemUptime
        // Not while the languages are still loading.
        if request != nil || sink != nil {
            voice.add(level: SentenceAudio.level(buffer), duration: Double(buffer.frameLength) / buffer.format.sampleRate)
        }
        request?.append(buffer)
        sink?(buffer)
    }

    /// Built outside any actor so the audio thread never trips an isolation check.
    nonisolated static func tapBlock(_ feed: CaptionAudioFeed) -> AVAudioNodeTapBlock {
        { buffer, _ in feed.append(buffer) }
    }
}

@MainActor
final class CaptionOverlayModel: ObservableObject {
    @Published var text = ""
    @Published var fontSize: Double = 30
    @Published var atTop = false
    @Published var status: String?
    /// Microphone state for the status light, and the recognition language.
    @Published var listening = false
    @Published var language = "中"
    /// Distance from the screen edges, moved so captions never sit on top of
    /// the keystroke pills or a video call's control bar.
    @Published var topPadding: CGFloat = 48
    @Published var bottomPadding: CGFloat = 110
}

/// Live captions from the microphone (on-device speech recognition when the
/// language supports it) and a timestamped transcript for export.
@MainActor
final class CaptionController: NSObject, NSMenuItemValidation {
    private let store: CaptionSettingsStore
    private(set) var settings: CaptionSettings
    private(set) var isRunning = false {
        didSet { if isRunning != oldValue { TeachingState.changed() } }
    }

    private let model = CaptionOverlayModel()
    private var panel: NSPanel?
    /// What was said in the current sentence; the overlay shows its last lines.
    private var speech = "" {
        didSet { if speech != oldValue { showSpeech() } }
    }
    private var textMeasure: CaptionTextMeasure?
    private var displayObservers: [NSObjectProtocol] = []

    private var audioEngine: AVAudioEngine?
    private var audioObserver: NSObjectProtocol?
    private var audioStartedAt: TimeInterval = 0
    private var audioPacer = RetryPacer()
    private var audioRestart: Task<Void, Never>?
    private let feed = CaptionAudioFeed()
    private var requestStartedAt: TimeInterval = 0
    private var requestPacer = RetryPacer()
    private var requestRetry: Task<Void, Never>?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    /// The BilingualRecognizer, which needs macOS 26.
    private var bilingual: AnyObject?
    /// The last sentence, while the careful second pass may still improve it.
    private var unrefined: (index: Int, session: Int, text: String)?
    /// Captions were asked for and wait for a permission.
    private var startGeneration = 0
    private(set) var isStarting = false
    private var requestGeneration = 0
    private var tracker = CaptionSentenceTracker()
    private var timer: Timer?
    /// Time zero of the transcript; set again only while the transcript is empty.
    private var sessionStart: TimeInterval = 0 { didSet { sessionCount += 1 } }
    private(set) var sessionCount = 0
    private var lastShownAt: TimeInterval = 0
    private var sampleGeneration = 0

    /// "Hide overlays" took the captions off the screen; they keep listening.
    private(set) var hidden = false
    /// Students can see the captions.
    var isShowing: Bool { isRunning && !hidden }

    private(set) var transcript: [CaptionSegment] = [] {
        didSet { if transcript.isEmpty != oldValue.isEmpty { TeachingState.changed() } }
    }
    /// The sentences that were exported or saved with a class record.
    private var saved = IndexSet()

    /// A recording, in system uptime, so it stays right when the transcript
    /// starts over.
    struct RecordedSpan: Equatable {
        var start: TimeInterval
        var end: TimeInterval = .infinity
        var pauses: [ClosedRange<TimeInterval>] = []
        var pausedAt: TimeInterval?

        mutating func setPaused(_ paused: Bool, at time: TimeInterval) {
            if paused {
                if pausedAt == nil { pausedAt = time }
            } else if let from = pausedAt {
                pauses.append(from...max(from, time))
                pausedAt = nil
            }
        }

        mutating func finish(at time: TimeInterval) {
            setPaused(false, at: time)
            end = time
        }
    }

    private var recording: RecordedSpan?
    private(set) var lastRecording: RecordedSpan?

    var onHotkeyChange: (() -> Void)?

    init(store: CaptionSettingsStore = CaptionSettingsStore()) {
        self.store = store
        self.settings = store.load()
        super.init()
        model.fontSize = settings.fontSize
        model.atTop = settings.atTop
        model.language = Self.shortLanguage(settings.localeIdentifier)
        // Captions move along when another display is chosen for sharing or a
        // projector is plugged in.
        displayObservers = [PresentationDisplay.didChange, NSApplication.didChangeScreenParametersNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.panel?.isVisible == true else { return }
                    self.placePanel()
                }
            }
        }
    }

    /// A one- or two-character label for the caption chip: 中, EN, 日, 한.
    static func shortLanguage(_ id: String) -> String {
        if id == CaptionSettings.mixed { return "中EN" }
        if id.hasPrefix("zh") { return "中" }
        if id.hasPrefix("ja") { return "日" }
        if id.hasPrefix("ko") { return "한" }
        return String(id.prefix(2)).uppercased()
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func update(_ change: (inout CaptionSettings) -> Void) {
        let old = settings
        change(&settings)
        settings.fontSize = min(max(settings.fontSize, 16), 72)
        guard settings != old else { return }
        store.save(settings)
        TeachingState.changed()
        model.language = Self.shortLanguage(settings.localeIdentifier)
        model.fontSize = settings.fontSize
        model.atTop = settings.atTop
        if old.fontSize != settings.fontSize { showSpeech() }
        if old.localeIdentifier != settings.localeIdentifier && isRunning {
            stop()
            start()
        }
        if old.toggleKeyCode != settings.toggleKeyCode || old.toggleModifiers != settings.toggleModifiers {
            onHotkeyChange?()
        }
    }

    // MARK: Start / stop

    /// The teacher's own switch: captions that are hidden come back.
    @objc func toggle() {
        if hidden {
            setHidden(false)
            if !isRunning, !isStarting {
                announcesStart = true
                start()
            }
        } else if isRunning || isStarting {
            stop()
            GlassToast.shared.show(symbol: "captions.bubble", title: L10n.t("Captions off", "字幕已關閉"), duration: 1.5)
        } else {
            announcesStart = true
            start()
        }
    }

    /// Captions show nothing until someone speaks, so the teacher is told.
    private var announcesStart = false

    private func announceStart() {
        guard announcesStart else { return }
        announcesStart = false
        GlassToast.shared.show(
            symbol: "captions.bubble.fill", title: L10n.t("Captions on", "字幕已開啟"),
            message: settings.atTop ? L10n.t("Listening · top of the screen", "正在聆聽 · 顯示在螢幕上緣")
                : L10n.t("Listening · bottom of the screen", "正在聆聽 · 顯示在螢幕下緣"),
            tint: .green, duration: 2.5)
    }

    /// For course modes and classes. `explain` says whether a missing
    /// permission may open a dialog.
    func setEnabled(_ on: Bool, explain: Bool = true) {
        if on != (isRunning || isStarting) { on ? start(explain: explain) : stop() }
    }

    /// Takes the captions off the screen and back. The microphone stays on, so
    /// the transcript has no gap.
    func setHidden(_ value: Bool) {
        guard value != hidden else { return }
        hidden = value
        if value {
            panel?.orderOut(nil)
        } else if isRunning {
            ensurePanel()
        }
        if isRunning { TeachingState.changed() }
    }

    func start(explain: Bool = true) {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        startGeneration += 1
        let generation = startGeneration
        requestPermissions { [weak self] granted in
            // Switched off again while macOS was asking.
            guard let self, self.isStarting, self.startGeneration == generation else { return }
            self.isStarting = false
            guard granted else {
                if explain { self.showPermissionAlert() }
                return
            }
            self.beginSession()
        }
    }

    func stop() {
        isStarting = false
        guard isRunning else { return }
        flushSentence(force: true)
        finishBilingualSentence(stopping: true)
        stopBilingual()
        isRunning = false
        model.listening = false
        timer?.invalidate()
        timer = nil
        audioRestart?.cancel()
        audioRestart = nil
        requestRetry?.cancel()
        requestRetry = nil
        task?.cancel()
        task = nil
        feed.setRequest(nil)
        stopAudio()
        speech = ""
        model.status = nil
        panel?.orderOut(nil)
    }

    // MARK: Microphone

    /// Starts listening with a fresh audio engine, which picks up the input
    /// device macOS uses now. False when there is none or it won't start.
    private func startAudio() -> Bool {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // Installing a tap without an input device would end the app.
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: CaptionAudioFeed.tapBlock(feed))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return false
        }
        audioEngine = engine
        audioStartedAt = Self.now()
        audioObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restartAudio(after: Self.now() - self.audioStartedAt)
            }
        }
        return true
    }

    private func stopAudio() {
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine = nil
    }

    /// Plugging in a headset, or a call taking the microphone, stops the audio
    /// engine. Start again with the new device once the change has settled.
    private func restartAudio(after lifetime: TimeInterval) {
        guard isRunning else { return }
        model.listening = false
        audioRestart?.cancel()
        let delay = max(0.3, audioPacer.failed(after: lifetime))
        audioRestart = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.stopAudio()
            self.flushSentence(force: true)
            if self.startAudio() {
                self.model.listening = true
                self.model.status = nil
                self.startRequest()
            } else if self.audioPacer.failures < 6 {
                self.restartAudio(after: 0)
            } else {
                self.stop()
                self.showProblem(L10n.t("The microphone couldn’t start.", "麥克風無法啟動。"))
            }
        }
    }

    /// Shows why captions didn't start, then leaves by itself.
    private func showProblem(_ message: String) {
        guard !hidden else {
            GlassToast.shared.show(symbol: "captions.bubble", title: L10n.t("Captions didn’t start", "字幕沒有啟動"),
                                   message: message, tint: .orange, duration: 5)
            return
        }
        sampleGeneration += 1
        let generation = sampleGeneration
        speech = ""
        model.status = message
        ensurePanel()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !self.isRunning, self.sampleGeneration == generation else { return }
            self.model.status = nil
            self.panel?.orderOut(nil)
        }
    }

    private func requestPermissions(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let speechOK: @Sendable (Bool) -> Void = { micGranted in
            guard micGranted else {
                Task { @MainActor in completion(false) }
                return
            }
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                let granted = status == .authorized
                Task { @MainActor in completion(granted) }
            }
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            speechOK(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in speechOK(granted) }
        default:
            completion(false)
        }
    }

    private func showPermissionAlert() {
        // The page of what is missing; the microphone is needed first.
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
        let name = microphone ? L10n.t("Microphone", "麥克風") : L10n.t("Speech Recognition", "語音辨識")
        let alert = NSAlert()
        alert.messageText = L10n.t("Captions need \(name) access", "字幕需要「\(name)」權限")
        alert.informativeText = L10n.t(
            "Turn on TeachLens in System Settings ▸ Privacy & Security ▸ \(name), then try again.",
            "請到「系統設定 ▸ 隱私權與安全性 ▸ \(name)」開啟 TeachLens，再重試一次。"
        )
        alert.addButton(withTitle: L10n.t("Open Settings…", "打開系統設定…"))
        alert.addButton(withTitle: L10n.t("Not Now", "稍後"))
        FocusReturn.takeFocus()
        guard alert.runModal() == .alertFirstButtonReturn else { return FocusReturn.giveBack() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?"
            + (microphone ? "Privacy_Microphone" : "Privacy_SpeechRecognition")) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Otherwise Apple's servers do it, and the voice leaves this Mac.
    static func recognizesOnThisMac(_ localeIdentifier: String) -> Bool {
        SFSpeechRecognizer(locale: locale(localeIdentifier))?.supportsOnDeviceRecognition ?? false
    }

    private var isMixed: Bool { settings.localeIdentifier == CaptionSettings.mixed && CaptionSettings.canMix }

    /// The language for macOS's ordinary recognizer.
    private static func locale(_ identifier: String) -> Locale {
        Locale(identifier: identifier == CaptionSettings.mixed ? "zh-TW" : identifier)
    }

    private func beginSession() {
        // Permission prompts take a while; a second press may have got here first.
        guard !isRunning else { return }
        let locale = Self.locale(settings.localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            showProblem(L10n.t("Speech recognition isn’t available for this language.", "這個語言目前無法使用語音辨識。"))
            return
        }
        self.recognizer = recognizer

        audioPacer = RetryPacer()
        requestPacer = RetryPacer()
        feed.resetVoice()
        guard startAudio() else {
            showProblem(L10n.t("The microphone couldn’t start.", "麥克風無法啟動。"))
            return
        }

        if transcript.isEmpty { sessionStart = Self.now() }
        isRunning = true
        model.listening = true
        model.status = nil
        speech = ""
        ensurePanel()
        tracker.pause = isMixed ? 2.5 : 1.2
        startRequest()
        announceStart()

        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func startRequest() {
        guard isRunning, let recognizer else { return }
        requestRetry?.cancel()
        requestRetry = nil
        requestStartedAt = Self.now()
        if #available(macOS 26.0, *), isMixed { return startBilingual() }
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.addsPunctuation = true
        request.contextualStrings = SpokenNames.all
        feed.setRequest(request)
        requestGeneration += 1
        task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(for: self, generation: requestGeneration))
    }

    // MARK: Two languages

    @available(macOS 26.0, *)
    private func startBilingual() {
        // It keeps running from sentence to sentence.
        guard bilingual == nil else { return finishBilingualSentence() }
        requestGeneration += 1
        let generation = requestGeneration
        let recognizer = BilingualRecognizer(
            onText: { [weak self] in self?.handle(text: $0, isFinal: false, failed: false, generation: generation) },
            onFailure: { [weak self] in
                guard let self, generation == self.requestGeneration else { return }
                self.stopBilingual()
                self.handle(text: nil, isFinal: false, failed: true, generation: generation)
            })
        bilingual = recognizer
        recognizer.start(onDownload: {
            GlassToast.shared.show(symbol: "arrow.down.circle", title: L10n.t("Getting the languages ready", "正在準備語音模型"),
                                   message: L10n.t("macOS downloads them once; captions start by themselves.",
                                                   "macOS 只需下載一次，完成後字幕會自動開始。"), duration: 5)
        }, onReady: { [weak self] in
            guard let self, self.isRunning, generation == self.requestGeneration else { return }
            self.feed.setSink($0)
        })
    }

    /// The careful second pass replaces the last sentence, in the transcript
    /// and on screen if it is still there.
    private func finishBilingualSentence(stopping: Bool = false) {
        guard #available(macOS 26.0, *), let recognizer = bilingual as? BilingualRecognizer else { return }
        let target = unrefined
        unrefined = nil
        recognizer.finishSentence(stopping: stopping) { [weak self] text in
            guard let self, let target else { return }
            self.refine(target.index, session: target.session, from: target.text, to: text)
        }
    }

    func refine(_ index: Int, session: Int, from old: String, to new: String) {
        // Much shorter means the second pass missed something.
        guard session == sessionCount, transcript.indices.contains(index), transcript[index].text == old,
              new != old, new.count * 2 >= old.count else { return }
        transcript[index].text = new
        if isRunning, speech == old {
            speech = new
            lastShownAt = Self.now()
        }
    }

    private func stopBilingual() {
        feed.setSink(nil)
        if #available(macOS 26.0, *) { (bilingual as? BilingualRecognizer)?.stop() }
        bilingual = nil
        unrefined = nil
    }

    private var bilingualSentenceEnded: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return (bilingual as? BilingualRecognizer)?.sentenceEnded ?? false
    }

    /// Built outside the actor: Speech calls it on its own queue.
    nonisolated private static func resultHandler(
        for controller: CaptionController,
        generation: Int
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak controller] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                controller?.handle(text: text, isFinal: isFinal, failed: failed, generation: generation)
            }
        }
    }

    private func handle(text: String?, isFinal: Bool, failed: Bool, generation: Int) {
        guard isRunning, generation == requestGeneration else { return }
        let now = Self.now() - sessionStart
        if let text {
            if text != tracker.text { feed.heardWords() }
            tracker.partial(text, at: now)
            speech = text
            lastShownAt = Self.now()
            if !failed { recognitionIsHealthy() }
        }
        guard isFinal || failed else { return }
        flushSentence(force: true)
        let delay = failed && !isFinal ? requestPacer.failed(after: Self.now() - requestStartedAt) : 0
        if delay > 0 {
            retryRequest(after: delay)
        } else {
            recognitionIsHealthy()
            startRequest()
        }
    }

    /// Recognition that fails again and again is tried at growing intervals,
    /// and the teacher is told.
    private func retryRequest(after delay: TimeInterval) {
        // Ignore anything the failed request still sends.
        requestGeneration += 1
        feed.setRequest(nil)
        if requestPacer.isTroubled {
            model.status = L10n.t("Speech recognition was interrupted. Trying again…", "語音辨識中斷，正在重試…")
        }
        requestRetry?.cancel()
        requestRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.startRequest()
        }
    }

    private func recognitionIsHealthy() {
        requestPacer.succeeded()
        if model.status != nil { model.status = nil }
    }

    private func tick() {
        guard isRunning else { return }
        if flushSentence(force: bilingualSentenceEnded) {
            startRequest()
        }
        // A call can leave the microphone running without any sound arriving.
        if model.listening, Self.now() - max(feed.heardAt, audioStartedAt) > 3 {
            restartAudio(after: Self.now() - audioStartedAt)
        }
        if feed.isUnheard, model.listening, requestRetry == nil {
            feed.startedOver()
            startOver()
        }
        if requestPacer.isTroubled, requestRetry == nil, Self.now() - requestStartedAt > RetryPacer.healthy {
            recognitionIsHealthy()
        }
        if !speech.isEmpty, Self.now() - lastShownAt > 4 {
            speech = ""
        }
    }

    /// A fresh recognizer, with the microphone left on.
    private func startOver() {
        flushSentence(force: true)
        finishBilingualSentence(stopping: true)
        stopBilingual()
        startRequest()
    }

    @discardableResult
    private func flushSentence(force: Bool) -> Bool {
        guard let segment = tracker.finishIfDue(at: Self.now() - sessionStart, force: force) else { return false }
        add(segment)
        if bilingual != nil { unrefined = (transcript.count - 1, sessionCount, segment.text) }
        return true
    }

    func add(_ segment: CaptionSegment) {
        transcript.append(segment)
        if transcript.count == 1 { TeachingState.changed() }
    }

    /// Shows the last two lines of the sentence at the current text size.
    private func showSpeech() {
        guard !speech.isEmpty else {
            if !model.text.isEmpty { model.text = "" }
            return
        }
        if textMeasure?.fontSize != settings.fontSize { textMeasure = CaptionTextMeasure(fontSize: settings.fontSize) }
        guard let textMeasure else { return }
        let screenWidth = panel?.frame.width ?? 0
        let width = CaptionOverlayView.textWidth(screenWidth: screenWidth > 0 ? screenWidth : 1280)
        let text = CaptionLines(maximumWidth: width, width: textMeasure.width).last(2, of: speech)
        if model.text != text { model.text = text }
    }

    // MARK: Recording sync

    /// True when captions were recognised during the last recording.
    var hasCaptionsForLastRecording: Bool {
        lastRecording.map { !captions(in: $0, from: transcript).isEmpty } ?? false
    }

    func recordingStateChanged(_ isRecording: Bool) {
        if isRecording {
            recording = RecordedSpan(start: Self.now())
        } else if var span = recording {
            span.finish(at: Self.now())
            lastRecording = span
            recording = nil
        }
    }

    func recordingPauseChanged(_ paused: Bool) {
        recording?.setPaused(paused, at: Self.now())
    }

    /// What was said during a recording, timed like its video.
    private func captions(in span: RecordedSpan, from segments: [CaptionSegment]) -> [CaptionSegment] {
        CaptionFormatter.slice(segments, from: span.start - sessionStart, to: span.end - sessionStart,
                               without: span.pauses.map { $0.lowerBound - sessionStart...$0.upperBound - sessionStart })
    }

    // MARK: Overlay

    /// Shows a sample caption without the microphone (Settings ▸ Check & Test).
    @discardableResult
    func showSample() -> Bool {
        // Do not replace real speech with demo text during a live lesson.
        guard !isRunning else { return false }
        sampleGeneration += 1
        let generation = sampleGeneration
        ensurePanel(evenIfHidden: true)
        model.status = nil
        speech = L10n.t("This is a sample caption. Live captions appear here while you speak.",
                            "這是字幕示範。開啟即時字幕後，你說的話會顯示在這裡。")
        lastShownAt = Self.now()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !self.isRunning, self.sampleGeneration == generation else { return }
            self.speech = ""
            self.panel?.orderOut(nil)
        }
        return true
    }

    /// Keeps captions clear of the keystroke HUD: `keystrokes` is how far the
    /// pills reach from their edge, `meetingInset` the room kept for a call's
    /// control bar.
    func avoid(keystrokes settings: KeystrokeSettings) {
        let reach = CGFloat(settings.occupiedHeight)
        let meeting = CGFloat(settings.avoidMeetingBar ? KeystrokeSettings.meetingBarHeight : 0)
        let pillsAtTop = settings.enabled && settings.position.isTop
        let pillsAtBottom = settings.enabled && !settings.position.isTop
        model.topPadding = max(48, pillsAtTop ? reach + 16 : 0)
        model.bottomPadding = max(110 + meeting, pillsAtBottom ? reach + 16 : 0)
    }

    private func ensurePanel(evenIfHidden: Bool = false) {
        if panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let hosting = NSHostingView(rootView: CaptionOverlayView(model: model))
            hosting.autoresizingMask = [.width, .height]
            // Otherwise the panel shrinks to its content while there is no text,
            // and the next caption is squeezed into a strip at the left edge.
            hosting.sizingOptions = []
            panel.contentView = hosting
            self.panel = panel
        }
        placePanel()
        if !hidden || evenIfHidden { panel?.orderFrontRegardless() }
    }

    private func placePanel() {
        guard let screen = PresentationDisplay.screen() else { return }
        panel?.setFrame(screen.frame, display: true)
        showSpeech()
    }

    // MARK: Export

    /// False when nothing was written.
    @discardableResult
    private func export(_ format: String, segments: [CaptionSegment], name: String, saving indexes: IndexSet) -> Bool {
        guard !segments.isEmpty else {
            let alert = NSAlert()
            alert.messageText = L10n.t("No captions yet", "還沒有字幕內容")
            alert.informativeText = L10n.t("Turn on live captions and speak, then export again.",
                                           "請先開啟即時字幕並說話，再匯出。")
            FocusReturn.takeFocus()
            defer { FocusReturn.giveBack() }
            alert.runModal()
            return false
        }
        let session = sessionCount
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).\(format)"
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .plainText]
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let body: String
        switch format {
        case "srt": body = CaptionFormatter.srt(segments)
        case "vtt": body = CaptionFormatter.vtt(segments)
        default: body = CaptionFormatter.plainText(segments)
        }
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            if session == sessionCount { saved.formUnion(indexes) }
            ExportFeedback.saved(url)
            return true
        } catch {
            ExportFeedback.failed(error)
            return false
        }
    }

    /// Sentences that would be gone after quitting, the one being spoken now
    /// included.
    func unsavedSentences() -> Int {
        currentTranscript().indices.filter { !saved.contains($0) }.count
    }

    private func currentTranscript() -> [CaptionSegment] {
        if isRunning { flushSentence(force: true); startRequest() }
        return transcript
    }

    /// A moment in the transcript, to read later what was said since.
    struct Mark {
        fileprivate let time: TimeInterval
        fileprivate let session: Int
    }

    func mark() -> Mark {
        Mark(time: transcript.isEmpty && !isRunning ? 0 : Self.now() - sessionStart, session: sessionCount)
    }

    /// A part of the transcript that can be saved on its own.
    struct Excerpt {
        let segments: [CaptionSegment]
        fileprivate let indexes: IndexSet
        fileprivate let session: Int
    }

    /// Everything said since `mark`, timed from there. A transcript started or
    /// cleared since then belongs to it as a whole.
    func transcript(since mark: Mark) -> Excerpt {
        let all = currentTranscript()
        let origin = mark.session == sessionCount ? mark.time : 0
        return Excerpt(segments: CaptionFormatter.slice(all, from: origin),
                       indexes: IndexSet(all.indices.filter { all[$0].end > origin }), session: sessionCount)
    }

    func markSaved(_ excerpt: Excerpt) {
        if excerpt.session == sessionCount { saved.formUnion(excerpt.indexes) }
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        // Without it the year follows the Mac's calendar (115 in the Minguo one).
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f.string(from: Date())
    }

    /// The whole transcript. False when it wasn't saved.
    @discardableResult
    func exportTranscript(_ format: String) -> Bool {
        let all = currentTranscript()
        return export(format, segments: all, name: "TeachLens Transcript \(Self.dateStamp())", saving: IndexSet(all.indices))
    }

    @objc func exportSRT() { exportTranscript("srt") }
    @objc func exportVTT() { exportTranscript("vtt") }
    @objc func exportTXT() { exportTranscript("txt") }

    @objc func exportLastRecording() {
        guard let span = lastRecording else { return }
        let all = currentTranscript(), end = span.end - sessionStart
        export("srt", segments: captions(in: span, from: all), name: "TeachLens Recording \(Self.dateStamp())",
               saving: IndexSet(all.indices.filter { all[$0].end > span.start - sessionStart && all[$0].start < end }))
    }

    @objc func clearTranscript() {
        guard !transcript.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("Clear the transcript?", "要清除逐字稿嗎？")
        alert.informativeText = L10n.t(
            "\(transcript.count) sentences will be deleted, with the captions for the last recording. This can’t be undone. Files you exported stay.",
            "會刪除 \(transcript.count) 句，上一段錄影的字幕也會一起刪除，無法復原。已匯出的檔案不受影響。"
        )
        let clear = alert.addButton(withTitle: L10n.t("Clear", "清除"))
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        alert.addButton(withTitle: L10n.t("Cancel", "取消")).keyEquivalent = "\r"
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        eraseTranscript()
    }

    /// Starts the transcript over at zero. The sentence being spoken goes too:
    /// its time belongs to the old transcript.
    func eraseTranscript() {
        transcript = []
        saved = IndexSet()
        lastRecording = nil
        tracker.reset()
        speech = ""
        sessionStart = Self.now()
        startRequest()
        TeachingState.changed()
    }

    @objc private func setLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        update { $0.localeIdentifier = id }
    }

    @objc private func larger() { update { $0.fontSize += 4 } }
    @objc private func smaller() { update { $0.fontSize -= 4 } }
    @objc private func moveToTop() { move(toTop: true) }
    @objc private func moveToBottom() { move(toTop: false) }

    /// Shows a sample when nothing is on screen, so the new place can be seen.
    private func move(toTop: Bool) {
        update { $0.atTop = toTop }
        showSample()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ represented: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = represented
            menu.addItem(item)
        }
        for language in CaptionSettings.languages {
            add(language.title, #selector(setLanguage(_:)), language.id)
        }
        menu.addItem(.separator())
        add(L10n.t("Larger Text", "放大字幕"), #selector(larger))
        add(L10n.t("Smaller Text", "縮小字幕"), #selector(smaller))
        menu.addItem(.separator())
        add(L10n.t("Top of the Screen", "螢幕上緣"), #selector(moveToTop))
        add(L10n.t("Bottom of the Screen", "螢幕下緣"), #selector(moveToBottom))
        menu.addItem(.separator())
        add(L10n.t("Export Transcript (.srt)…", "匯出逐字稿（.srt）…"), #selector(exportSRT))
        add(L10n.t("Export Transcript (.vtt)…", "匯出逐字稿（.vtt）…"), #selector(exportVTT))
        add(L10n.t("Export Transcript (.txt)…", "匯出逐字稿（.txt）…"), #selector(exportTXT))
        add(L10n.t("Export Captions for Last Recording (.srt)…", "匯出上一段錄影的字幕（.srt）…"), #selector(exportLastRecording))
        add(L10n.t("Clear Transcript…", "清除逐字稿…"), #selector(clearTranscript))
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggle):
            menuItem.state = isShowing ? .on : .off
        case #selector(setLanguage(_:)):
            menuItem.state = (menuItem.representedObject as? String) == settings.localeIdentifier ? .on : .off
        case #selector(moveToTop):
            menuItem.state = settings.atTop ? .on : .off
        case #selector(moveToBottom):
            menuItem.state = settings.atTop ? .off : .on
        case #selector(exportLastRecording):
            return lastRecording != nil
        case #selector(clearTranscript):
            return !transcript.isEmpty
        default:
            break
        }
        return true
    }
}

/// Measures caption text in the font it is shown in. Used on the main thread.
final class CaptionTextMeasure {
    let fontSize: Double
    private let font: NSFont
    private var widths: [String: CGFloat] = [:]

    init(fontSize: Double) {
        self.fontSize = fontSize
        let system = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        font = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? system
    }

    func width(_ text: String) -> CGFloat {
        if let known = widths[text] { return known }
        let width = NSString(string: text).size(withAttributes: [.font: font]).width
        if widths.count > 4000 { widths.removeAll() }
        widths[text] = width
        return width
    }
}

struct CaptionOverlayView: View {
    @ObservedObject var model: CaptionOverlayModel

    private static let sideSpace: CGFloat = 80
    private static let maximumWidth: CGFloat = 1100
    private static let padding: CGFloat = 20
    private static let spacing: CGFloat = 12
    private static let statusWidth: CGFloat = 24

    /// Room for one line of text on a screen this wide.
    static func textWidth(screenWidth: CGFloat) -> CGFloat {
        let caption = min(maximumWidth, screenWidth - sideSpace * 2)
        // Slightly less than there is, so a line never wraps by itself.
        return max(100, (caption - padding * 2 - spacing - statusWidth) * 0.98)
    }

    var body: some View {
        VStack {
            if model.atTop {
                caption
                Spacer()
            } else {
                Spacer()
                caption
            }
        }
        .padding(.horizontal, Self.sideSpace)
        .padding(.top, model.topPadding)
        .padding(.bottom, model.bottomPadding)
        .animation(.easeOut(duration: 0.25), value: model.bottomPadding)
        // Fades captions in and out; new words appear at once.
        .animation(.easeOut(duration: 0.2), value: model.text.isEmpty && model.status == nil)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var caption: some View {
        let text = model.status ?? model.text
        if !text.isEmpty {
            HStack(alignment: .center, spacing: Self.spacing) {
                // Status light (green: listening, orange: problem) and language.
                VStack(spacing: 4) {
                    Circle()
                        .fill(model.status != nil ? Color.orange : (model.listening ? Color.green : Color.gray))
                        .frame(width: 8, height: 8)
                    Text(model.language)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(width: Self.statusWidth)
                .accessibilityHidden(true)
                Text(text)
                    .font(.system(size: model.fontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.head)
            }
            .padding(.horizontal, Self.padding)
            .padding(.vertical, 12)
            .modifier(CaptionBackground())
            .frame(maxWidth: Self.maximumWidth)
            .transition(.opacity)
        }
    }
}

/// Captions sit on dark glass (Liquid Glass on macOS 26) so they match the
/// keystroke pills and stay legible over video; opaque with Reduce Transparency.
private struct CaptionBackground: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if reduceTransparency || !KeystrokeGlassSupport.isLiquidGlassAvailable {
            content.background(shape.fill(Color.black.opacity(0.75)))
        } else {
            content.darkGlass(shape)
        }
    }
}
