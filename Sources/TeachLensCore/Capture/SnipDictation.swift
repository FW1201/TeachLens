@preconcurrency import AVFoundation
import AppKit
@preconcurrency import Speech

enum SnipDictationPhase: Equatable {
    case idle
    case preparing
    case listening
    case finalizing
    case failed
    case completed
}

enum SnipDictationFinalizationAction: Equatable {
    case none
    case waitForPreparation
    case stopAudio
}

struct SnipDictationStateMachine {
    private(set) var phase: SnipDictationPhase = .idle
    private(set) var finalizationRequested = false
    private var pendingFinalTranscript: String?

    mutating func requestStart() -> Bool {
        guard phase == .idle else { return false }
        phase = .preparing
        return true
    }

    mutating func requestFinalization() -> SnipDictationFinalizationAction {
        switch phase {
        case .preparing:
            finalizationRequested = true
            phase = .finalizing
            return .waitForPreparation
        case .listening:
            finalizationRequested = true
            phase = .finalizing
            return .stopAudio
        default:
            return .none
        }
    }

    /// Called after permissions and capture preparation finish. Returns true
    /// when mouse-up already requested finalization while preparation was in
    /// flight, so audio should be ended immediately rather than entering the
    /// listening state.
    mutating func didPrepare() -> Bool {
        guard phase == .preparing || phase == .finalizing else { return false }
        if finalizationRequested {
            phase = .finalizing
            return true
        }
        phase = .listening
        return false
    }

    mutating func fail() {
        phase = .failed
    }

    mutating func complete() {
        phase = .completed
        pendingFinalTranscript = nil
    }

    mutating func cancel() {
        phase = .idle
        finalizationRequested = false
        pendingFinalTranscript = nil
    }

    mutating func recordFinalTranscript(_ transcript: String) {
        guard phase == .listening else { return }
        pendingFinalTranscript = transcript
    }

    mutating func consumePendingFinalTranscript() -> String? {
        guard finalizationRequested else { return nil }
        defer { pendingFinalTranscript = nil }
        return pendingFinalTranscript
    }
}

struct SnipDictationKeyGate {
    private(set) var dragStarted = false
    private(set) var startRequested = false

    mutating func beginSelection() {
        dragStarted = false
        startRequested = false
    }

    mutating func noteDrag() {
        dragStarted = true
    }

    mutating func endDrag() {
        dragStarted = false
    }

    mutating func shouldStart(
        keyCode: UInt16,
        isRepeat: Bool,
        isEnabled: Bool,
        isClipboardSnip: Bool
    ) -> Bool {
        guard keyCode == 49,
              !isRepeat,
              isEnabled,
              isClipboardSnip,
              dragStarted,
              !startRequested else { return false }
        startRequested = true
        return true
    }
}

enum SnipDictationBadge: Equatable {
    case preparing
    case listening
    case transcribing
    case error(String)

    var text: String {
        switch self {
        case .preparing:
            return L10n.t("Preparing dictation…", "準備聽寫中…")
        case .listening:
            return L10n.t("Listening — release to snip", "聆聽中，放開滑鼠即截圖")
        case .transcribing:
            return L10n.t("Transcribing… Esc cancels", "轉成文字中，按 Esc 取消")
        case .error(let message):
            return message
        }
    }

    var backgroundColor: NSColor {
        switch self {
        case .error:
            return NSColor.systemRed.withAlphaComponent(0.92)
        default:
            return NSColor.controlAccentColor.withAlphaComponent(0.92)
        }
    }
}

enum SnipDictationBadgeLayout {
    private static let margin: CGFloat = 8

    static func frame(selection: CGRect, container: CGRect, badgeSize: CGSize) -> CGRect {
        let preferredX = selection.midX - badgeSize.width / 2
        let minX = container.minX + margin
        let maxX = max(minX, container.maxX - margin - badgeSize.width)
        let x = min(max(preferredX, minX), maxX)

        let belowY = selection.maxY + margin
        let aboveY = selection.minY - margin - badgeSize.height
        let y: CGFloat
        if belowY + badgeSize.height <= container.maxY - margin {
            y = belowY
        } else {
            y = max(container.minY + margin, aboveY)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: badgeSize)
    }

    static func draw(_ badge: SnipDictationBadge, selection: CGRect, in bounds: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: badge.text, attributes: attributes)
        let textSize = text.size()
        let padding = CGSize(width: 20, height: 12)
        let badgeSize = CGSize(width: textSize.width + padding.width, height: textSize.height + padding.height)
        let frame = frame(selection: selection, container: bounds, badgeSize: badgeSize)

        badge.backgroundColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7).fill()
        text.draw(at: CGPoint(
            x: frame.minX + padding.width / 2,
            y: frame.minY + padding.height / 2
        ))
    }
}

enum SnipDictationFailure: Error, Equatable {
    case message(String)

    var message: String {
        switch self {
        case .message(let message): message
        }
    }
}

private final class SnipDictationAudioOutput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    private let stateLock = NSLock()
    private var finished = false

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: streamDescription),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }

        buffer.frameLength = frameCount
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: buffer.mutableAudioBufferList
        )
        guard status == noErr else { return }
        stateLock.lock()
        defer { stateLock.unlock() }
        if !finished {
            request.append(buffer)
        }
    }

    func finish() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !finished else { return }
        finished = true
        request.endAudio()
    }
}

private final class SnipDictationCapture: @unchecked Sendable {
    private var generation: Int?
    private var session: AVCaptureSession?
    private var audioOutput: SnipDictationAudioOutput?

    func start(
        deviceID: String,
        audioOutput: SnipDictationAudioOutput,
        generation: Int,
        sampleQueue: DispatchQueue
    ) -> String? {
        self.generation = generation
        self.audioOutput = audioOutput

        do {
            let device: AVCaptureDevice?
            if !deviceID.isEmpty, let selectedDevice = AVCaptureDevice(uniqueID: deviceID) {
                device = selectedDevice
            } else {
                device = AVCaptureDevice.default(for: .audio)
            }
            guard let device else {
                stop(generation: generation)
                return L10n.t("No microphone is available.", "找不到可用的麥克風。")
            }

            let session = AVCaptureSession()
            self.session = session
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                stop(generation: generation)
                return L10n.t("The chosen microphone can’t be used.", "選擇的麥克風無法使用。")
            }
            session.addInput(input)

            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(audioOutput, queue: sampleQueue)
            guard session.canAddOutput(output) else {
                stop(generation: generation)
                return L10n.t("The microphone couldn’t be connected.", "無法接上麥克風的聲音。")
            }
            session.addOutput(output)
            session.startRunning()
            return nil
        } catch {
            stop(generation: generation)
            return L10n.t("The microphone couldn’t start: \(error.localizedDescription)", "麥克風無法啟動：\(error.localizedDescription)")
        }
    }

    func stop(generation: Int) {
        guard self.generation == generation else { return }
        session?.stopRunning()
        session = nil
        audioOutput?.finish()
        audioOutput = nil
        self.generation = nil
    }
}

private struct SnipDictationRecognitionError: Sendable {
    let domain: String
    let code: Int
    let message: String
}

private final class SnipDictationRecognitionRelay: @unchecked Sendable {
    private let generation: Int
    private let callback: @MainActor @Sendable (String?, Bool, SnipDictationRecognitionError?, Int) -> Void

    init(
        generation: Int,
        callback: @escaping @MainActor @Sendable (String?, Bool, SnipDictationRecognitionError?, Int) -> Void
    ) {
        self.generation = generation
        self.callback = callback
    }

    func receive(result: SFSpeechRecognitionResult?, error: Error?) {
        let transcript = result?.bestTranscription.formattedString
        let isFinal = result?.isFinal ?? false
        let recognitionError = (error as NSError?).map {
            SnipDictationRecognitionError(
                domain: $0.domain,
                code: $0.code,
                message: $0.localizedDescription
            )
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.callback(transcript, isFinal, recognitionError, self.generation)
            }
        }
    }
}

@MainActor
final class SnipDictationSession {
    static let finalizationTimeout: TimeInterval = 20

    var onBadgeChange: ((SnipDictationBadge?) -> Void)?

    private let permissionService: PermissionService
    private var stateMachine = SnipDictationStateMachine()
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRelay: SnipDictationRecognitionRelay?
    private var preparationTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var finalizationCompletion: ((Result<String, SnipDictationFailure>) -> Void)?
    private var latestTranscript = ""
    private var pendingFailure: SnipDictationFailure?
    private var audioEnded = false
    private var generation = 0
    private let captureQueue = DispatchQueue(label: "com.teachlens.snip-dictation.capture")
    private let capture = SnipDictationCapture()
    private let sampleQueue = DispatchQueue(label: "com.teachlens.snip-dictation.samples")

    init(permissionService: PermissionService) {
        self.permissionService = permissionService
    }

    func start(deviceID: String) {
        guard stateMachine.requestStart() else { return }
        audioEnded = false
        generation += 1
        let currentGeneration = generation
        onBadgeChange?(.preparing)

        preparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.ensureMicrophonePermission(), !Task.isCancelled else {
                if !Task.isCancelled {
                    self.fail(L10n.t("Allow Microphone for TeachLens first.", "請先允許 TeachLens 使用「麥克風」。"))
                }
                return
            }
            guard await self.ensureSpeechPermission(), !Task.isCancelled else {
                if !Task.isCancelled {
                    self.fail(L10n.t("Allow Speech Recognition for TeachLens first.", "請先允許 TeachLens 使用「語音辨識」。"))
                }
                return
            }
            guard currentGeneration == self.generation else { return }
            self.prepareRecognition(deviceID: deviceID, generation: currentGeneration)
        }
    }

    func stopAndFinalize(completion: @escaping (Result<String, SnipDictationFailure>) -> Void) {
        guard finalizationCompletion == nil else { return }
        finalizationCompletion = completion

        if let pendingFailure {
            complete(.failure(pendingFailure))
            return
        }

        switch stateMachine.requestFinalization() {
        case .waitForPreparation:
            onBadgeChange?(.transcribing)
            startFinalizationTimeout()
        case .stopAudio:
            onBadgeChange?(.transcribing)
            stopAudioAndFinishRequest()
            if let transcript = stateMachine.consumePendingFinalTranscript() {
                complete(.success(transcript))
            } else {
                startFinalizationTimeout()
            }
        case .none:
            if stateMachine.phase == .failed {
                complete(.failure(pendingFailure ?? .message(L10n.t("Dictation couldn’t start.", "聽寫無法啟動。"))))
            }
        }
    }

    func cancel() {
        let captureGeneration = generation
        generation += 1
        preparationTask?.cancel()
        preparationTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        stopCaptureAndEndAudio(generation: captureGeneration)
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRelay = nil
        speechRecognizer = nil
        recognitionRequest = nil
        latestTranscript = ""
        pendingFailure = nil
        finalizationCompletion = nil
        stateMachine.cancel()
        onBadgeChange?(nil)
    }

    private func ensureMicrophonePermission() async -> Bool {
        switch permissionService.microphoneStatus() {
        case .granted:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                permissionService.requestMicrophoneAccess {
                    continuation.resume(returning: self.permissionService.microphoneStatus() == .granted)
                }
            }
        }
    }

    private func ensureSpeechPermission() async -> Bool {
        switch permissionService.speechRecognitionStatus() {
        case .granted:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                permissionService.requestSpeechRecognitionAccess {
                    continuation.resume(returning: self.permissionService.speechRecognitionStatus() == .granted)
                }
            }
        }
    }

    private func prepareRecognition(deviceID: String, generation: Int) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) else {
            fail(L10n.t("Speech recognition isn’t available for this language.", "這個語言無法使用語音辨識。"))
            return
        }
        guard recognizer.isAvailable else {
            fail(L10n.t("Speech recognition is unavailable right now.", "目前無法使用語音辨識。"))
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        let audioOutput = SnipDictationAudioOutput(request: request)

        let relay = SnipDictationRecognitionRelay(generation: generation) { [weak self] transcript, isFinal, error, generation in
            self?.handleRecognition(
                transcript: transcript,
                isFinal: isFinal,
                error: error,
                generation: generation
            )
        }
        speechRecognizer = recognizer
        recognitionRelay = relay
        recognitionRequest = request
        recognitionTask = recognizer.recognitionTask(with: request) { result, error in
            relay.receive(result: result, error: error)
        }

        captureQueue.async { [weak self, capture, sampleQueue] in
            let failure = capture.start(
                deviceID: deviceID,
                audioOutput: audioOutput,
                generation: generation,
                sampleQueue: sampleQueue
            )
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          generation == self.generation,
                          self.stateMachine.phase == .preparing || self.stateMachine.phase == .finalizing else { return }
                    if let failure {
                        self.fail(failure)
                    } else if self.stateMachine.didPrepare() {
                        self.onBadgeChange?(.transcribing)
                        self.stopAudioAndFinishRequest()
                    } else {
                        self.onBadgeChange?(.listening)
                    }
                }
            }
        }
    }

    private func handleRecognition(
        transcript: String?,
        isFinal: Bool,
        error: SnipDictationRecognitionError?,
        generation: Int
    ) {
        guard generation == self.generation else { return }
        if let transcript {
            latestTranscript = transcript
        }

        if isFinal, stateMachine.phase == .finalizing {
            complete(.success(latestTranscript))
            return
        }
        if isFinal, stateMachine.phase == .listening {
            stateMachine.recordFinalTranscript(latestTranscript)
            return
        }

        if let error {
            if stateMachine.phase == .finalizing, isNoSpeechError(error) {
                complete(.success(latestTranscript))
            } else {
                fail(L10n.t("Dictation failed: \(error.message)", "聽寫失敗：\(error.message)"))
            }
        }
    }

    private func isNoSpeechError(_ error: SnipDictationRecognitionError) -> Bool {
        (error.domain == "kAFAssistantErrorDomain" && [203, 1110].contains(error.code))
            || (error.domain == "SFSpeechRecognizerErrorDomain" && error.code == 203)
    }

    private func stopAudioAndFinishRequest() {
        stopCaptureAndEndAudio()
    }

    private func stopCaptureAndEndAudio(generation: Int? = nil) {
        guard !audioEnded else { return }
        audioEnded = true
        let captureGeneration = generation ?? self.generation
        captureQueue.async { [capture] in
            capture.stop(generation: captureGeneration)
        }
    }

    private func startFinalizationTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.finalizationTimeout))
            guard !Task.isCancelled, let self else { return }
            self.fail(L10n.t("Dictation took too long.", "聽寫轉換逾時。"))
        }
    }

    private func fail(_ message: String) {
        let failure = SnipDictationFailure.message(message)
        pendingFailure = failure
        stateMachine.fail()
        stopCaptureAndEndAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRelay = nil
        speechRecognizer = nil
        onBadgeChange?(.error(message))
        if finalizationCompletion != nil {
            complete(.failure(failure))
        }
    }

    private func complete(_ result: Result<String, SnipDictationFailure>) {
        let captureGeneration = generation
        generation += 1
        timeoutTask?.cancel()
        timeoutTask = nil
        preparationTask?.cancel()
        preparationTask = nil
        stopCaptureAndEndAudio(generation: captureGeneration)
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRelay = nil
        speechRecognizer = nil
        recognitionRequest = nil
        stateMachine.complete()
        let completion = finalizationCompletion
        finalizationCompletion = nil
        completion?(result)
    }
}
