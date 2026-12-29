import AVFoundation
import os

/// How loud a moment of sound is.
enum SoundLevel {
    /// Loudest sample in decibels: 0 is as loud as it gets, silence is -160.
    static func decibels(_ samples: UnsafeBufferPointer<Float>) -> Double {
        var peak: Float = 0
        for sample in samples where abs(sample) > peak { peak = abs(sample) }
        return peak > 0.000_000_01 ? Double(20 * log10(peak)) : -160
    }

    /// Length of the bar, 0 to 1. A quiet room barely moves it.
    static func bar(_ decibels: Double) -> Double {
        min(1, max(0, (decibels + 55) / 55))
    }

    /// Louder than the noise of a room: someone speaks.
    static func isSpeech(_ decibels: Double) -> Bool { decibels > -36 }
}

/// Listens to a microphone for the check before class. It shows how loud the
/// sound is and keeps nothing of it.
@MainActor
final class MicrophoneCheck: ObservableObject {
    enum Result { case listening, heard, silent }

    /// It stops by itself, so the microphone isn't left on.
    static let duration: TimeInterval = 30
    /// Time to say something before the pane says that it hears nothing.
    static let patience: TimeInterval = 5

    @Published private(set) var isListening = false
    @Published private(set) var bar = 0.0
    @Published private(set) var result: Result?

    private var session: AVCaptureSession?
    private var output: MicrophoneLevelOutput?
    private var timer: Timer?
    private var startedAt: TimeInterval = 0
    private let queue = DispatchQueue(label: "com.teachlens.microphone-check")

    /// False when the microphone can't be opened.
    @discardableResult
    func start(_ device: AVCaptureDevice?) -> Bool {
        stop()
        let session = AVCaptureSession()
        guard let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.addInput(input)
        let data = AVCaptureAudioDataOutput()
        data.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ]
        guard session.canAddOutput(data) else { return false }
        session.addOutput(data)
        let output = MicrophoneLevelOutput()
        data.setSampleBufferDelegate(output, queue: queue)
        self.session = session
        self.output = output
        nonisolated(unsafe) let starting = session
        queue.async { starting.startRunning() }
        startedAt = ProcessInfo.processInfo.systemUptime
        result = .listening
        isListening = true
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    /// Ends the check; what it found stays readable.
    func stop() {
        timer?.invalidate()
        timer = nil
        if let session {
            nonisolated(unsafe) let ending = session
            queue.async { ending.stopRunning() }
        }
        session = nil
        output = nil
        if isListening { isListening = false }
        if bar != 0 { bar = 0 }
        if result == .listening { result = nil }
    }

    private func tick() {
        guard let output else { return }
        update(decibels: output.takePeak(), elapsed: ProcessInfo.processInfo.systemUptime - startedAt)
        if ProcessInfo.processInfo.systemUptime - startedAt > Self.duration { stop() }
    }

    func update(decibels: Double, elapsed: TimeInterval) {
        // Up at once, down slowly, as on a mixing desk.
        bar = max(SoundLevel.bar(decibels), bar - 0.06)
        if SoundLevel.isSpeech(decibels) {
            if result != .heard { result = .heard }
        } else if result == .listening, elapsed > Self.patience {
            result = .silent
        }
    }
}

/// Keeps the loudest moment since it was last asked.
private final class MicrophoneLevelOutput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let peak = OSAllocatedUnfairLock(initialState: -160.0)

    func takePeak() -> Double {
        peak.withLock { value in
            defer { value = -160 }
            return value
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let level = data.withUnsafeMutableBytes { bytes -> Double? in
            guard let base = bytes.baseAddress,
                  CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: base) == noErr else { return nil }
            return SoundLevel.decibels(UnsafeBufferPointer(bytes.bindMemory(to: Float.self)))
        }
        guard let level else { return }
        peak.withLock { $0 = max($0, level) }
    }
}
