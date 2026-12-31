import AVFoundation
import AppKit
@preconcurrency import ScreenCaptureKit

/// Wraps a CMSampleBuffer so it can be handed from capture callbacks to the
/// writer queue. CMSampleBuffer is immutable once delivered and the writer
/// serialises all access.
private struct SampleBufferBox: @unchecked Sendable {
    let buffer: CMSampleBuffer
}

private let recordingSyntheticFrameDuration = CMTime(value: 1, timescale: 10)

private struct RecordingImageFrame: @unchecked Sendable {
    let image: CGImage
    let presentationTime: CMTime
    let duration: CMTime

    init(image: CGImage, presentationTime: CMTime, duration: CMTime = recordingSyntheticFrameDuration) {
        self.image = image
        self.presentationTime = presentationTime
        self.duration = duration
    }
}

/// Owns the AVAssetWriter and serialises all sample appends on its own queue so
/// it can safely receive buffers from the ScreenCaptureKit and microphone
/// capture callbacks (which run on background queues).
private final class RecordingEngine: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "com.teachlens.recorder")
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudio: SoundTrackInput?
    private let microphone: SoundTrackInput?
    private let videoSettings: [String: Any]
    private let width: Int
    private let height: Int
    private var sourceStartTime: CMTime?
    private var sessionStarted = false
    private var hasVideoSample = false
    private var lastVideoPresentationTime: CMTime?
    private var lastVideoDuration = recordingSyntheticFrameDuration
    private var finished = false
    private var reportedFailure = false
    /// Called once when the movie can no longer be written, for example
    /// because the disk is full.
    private let onFailure: @Sendable () -> Void
    private var timeline = RecordingTimeline(startedAt: 0)
    /// The newest picture that arrived during a pause. It opens the next part,
    /// because a still screen sends no new picture when recording resumes.
    private var heldFrame: SampleBufferBox?
    /// The picture on screen, repeated while nothing on it changes.
    private var lastFrame: SampleBufferBox?
    private var keepAlive: DispatchSourceTimer?

    init(url: URL, width: Int, height: Int, systemAudio: Bool, microphone: Bool,
         onFailure: @escaping @Sendable () -> Void) throws {
        self.url = url
        self.onFailure = onFailure
        self.width = width
        self.height = height
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Writes the movie in pieces, so that after a crash everything but the
        // last few seconds can still be played.
        writer.initialMovieFragmentInterval = CMTime(value: 2, timescale: 1)
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)

        videoSettings = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        if writer.canAdd(videoInput) { writer.add(videoInput) }

        self.systemAudio = systemAudio ? SoundTrackInput(writer: writer) : nil
        self.microphone = microphone ? SoundTrackInput(writer: writer) : nil
    }

    func startWriting() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.writer.startWriting()
                self.startKeepAlive()
                continuation.resume()
            }
        }
    }

    private func startKeepAlive() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.keepTracksGoing() }
        timer.resume()
        keepAlive = timer
    }

    /// The writer saves a piece of the movie only once every track has reached
    /// its end. A slide that never changes or a computer without sound would
    /// hold that up, and a crash would take everything recorded meanwhile.
    private func keepTracksGoing() {
        guard !finished, sessionStarted, writer.status == .writing,
              let now = movieTime(for: CMClockGetTime(CMClockGetHostTimeClock())) else { return }
        if let lastFrame, let shown = lastVideoPresentationTime, CMTimeSubtract(now, shown).seconds > 3,
           let again = retimedSampleBuffer(lastFrame.buffer,
                                           presentationTime: monotonic(CMTimeSubtract(now, CMTime(value: 1, timescale: 2)))) {
            appendVideoOnQueue(again)
        }
        systemAudio?.keepUp(with: now)
        microphone?.keepUp(with: now)
    }

    func pause(at time: CMTime) {
        queue.async { self.timeline.pause(at: time.seconds) }
    }

    func resume(at time: CMTime) {
        queue.async {
            self.timeline.resume(at: time.seconds)
            guard let held = self.heldFrame else { return }
            self.heldFrame = nil
            guard !self.finished, self.writer.status == .writing, let movieTime = self.movieTime(for: time),
                  let sampleBuffer = self.retimedSampleBuffer(held.buffer, presentationTime: self.monotonic(movieTime)) else { return }
            self.appendVideoOnQueue(sampleBuffer)
        }
    }

    func appendVideo(_ box: SampleBufferBox) {
        queue.async {
            guard !self.finished, self.writer.status == .writing else {
                self.reportFailureIfNeeded()
                return
            }
            guard let movieTime = self.movieTime(for: CMSampleBufferGetPresentationTimeStamp(box.buffer)) else {
                self.heldFrame = box
                return
            }
            guard let sampleBuffer = self.retimedSampleBuffer(box.buffer, presentationTime: self.monotonic(movieTime)) else { return }
            self.appendVideoOnQueue(sampleBuffer)
        }
    }

    func appendVideoImageAtEnd(_ frame: RecordingImageFrame) {
        queue.async {
            guard !self.finished, self.writer.status == .writing,
                  let movieTime = self.movieTime(for: frame.presentationTime),
                  let sampleBuffer = self.makeSampleBuffer(
                    from: frame.image,
                    presentationTime: self.monotonic(movieTime),
                    duration: frame.duration
                  ) else { return }
            self.appendVideoOnQueue(sampleBuffer)
        }
    }

    func appendBlackVideoFrameIfNeeded(presentationTime: CMTime) {
        queue.async {
            guard !self.hasVideoSample, !self.finished, self.writer.status == .writing,
                  let image = self.makeBlackImage(),
                  let sampleBuffer = self.makeSampleBuffer(from: image, presentationTime: self.monotonic(self.movieTime(for: presentationTime) ?? .zero), duration: recordingSyntheticFrameDuration) else { return }
            self.appendVideoOnQueue(sampleBuffer)
        }
    }

    func waitForQueuedAppends() async {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    func appendSystemAudio(_ box: SampleBufferBox) {
        queue.async {
            guard self.sessionStarted, !self.finished, self.writer.status == .writing,
                  let track = self.systemAudio else { return }
            guard let sampleBuffer = self.retimedAudioSampleBuffer(box.buffer) else { return }
            track.append(sampleBuffer)
        }
    }

    /// `time` is when it was captured, on the clock the pictures use.
    func appendMicrophone(_ box: SampleBufferBox, capturedAt time: CMTime) {
        queue.async {
            guard self.sessionStarted, !self.finished, self.writer.status == .writing,
                  let track = self.microphone else { return }
            let writerSource = self.limitedMicrophoneSampleBuffer(box.buffer) ?? box.buffer
            guard let sampleBuffer = self.retimedAudioSampleBuffer(writerSource, capturedAt: time) else { return }
            track.append(sampleBuffer)
        }
    }

    private func reportFailureIfNeeded() {
        guard writer.status == .failed, !finished, !reportedFailure else { return }
        reportedFailure = true
        onFailure()
    }

    func finish(completion: @escaping @Sendable (URL?) -> Void) {
        queue.async {
            guard !self.finished, self.writer.status == .writing else {
                self.keepWhatWasWritten(completion: completion)
                return
            }
            self.finished = true
            self.keepAlive?.cancel()
            self.lastFrame = nil
            if let endTime = self.endSessionTime() {
                self.writer.endSession(atSourceTime: endTime)
            }
            self.videoInput.markAsFinished()
            self.systemAudio?.input.markAsFinished()
            self.microphone?.input.markAsFinished()
            let url = self.url
            self.writer.finishWriting {
                if self.writer.status == .completed {
                    completion(url)
                } else {
                    self.keepWhatWasWritten(completion: completion)
                }
            }
        }
    }

    private func appendVideoOnQueue(_ sampleBuffer: CMSampleBuffer) {
        if !sessionStarted {
            sessionStarted = true
            writer.startSession(atSourceTime: .zero)
        }
        if videoInput.isReadyForMoreMediaData, videoInput.append(sampleBuffer) {
            hasVideoSample = true
            lastFrame = SampleBufferBox(buffer: sampleBuffer)
            lastVideoPresentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            lastVideoDuration = effectiveDuration(for: sampleBuffer)
        }
    }

    /// Where something captured at `sourceTime` belongs in the movie: counted
    /// from the first sample, without the pauses. Nil during a pause.
    private func movieTime(for sourceTime: CMTime) -> CMTime? {
        let time = sourceTime.isValid && sourceTime.isNumeric ? sourceTime : (sourceStartTime ?? .zero)
        guard let offset = timeline.offset(at: time.seconds) else { return nil }
        let shifted = offset > 0 ? CMTimeSubtract(time, CMTime(seconds: offset, preferredTimescale: 1_000_000_000)) : time
        guard let start = sourceStartTime else {
            sourceStartTime = shifted
            return .zero
        }
        let relativeTime = CMTimeSubtract(shifted, start)
        if relativeTime.isValid, relativeTime.isNumeric, CMTimeCompare(relativeTime, .zero) >= 0 {
            return relativeTime
        }
        return .zero
    }

    private func nextVideoPresentationTime() -> CMTime {
        guard let lastVideoPresentationTime else { return .zero }
        return CMTimeAdd(lastVideoPresentationTime, lastVideoDuration)
    }

    /// Pictures must move forward in time, whatever order they arrive in.
    private func monotonic(_ movieTime: CMTime) -> CMTime {
        guard let lastVideoPresentationTime else { return movieTime }
        return CMTimeCompare(movieTime, lastVideoPresentationTime) > 0 ? movieTime : nextVideoPresentationTime()
    }

    private func retimedSampleBuffer(_ sampleBuffer: CMSampleBuffer, presentationTime: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: effectiveDuration(for: sampleBuffer),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var retimed: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &retimed
        ) == noErr else { return nil }
        return retimed
    }

    /// Retimes an audio buffer by shifting only its presentation timestamps onto
    /// the writer timeline while preserving the capture API's timing layout.
    private func retimedAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, capturedAt time: CMTime? = nil) -> CMSampleBuffer? {
        let originalPresentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let newPresentation = movieTime(for: time ?? originalPresentation) else { return nil }
        let offset = CMTimeSubtract(newPresentation, originalPresentation)
        guard offset.isValid, offset.isNumeric else { return nil }

        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr, count > 0 else {
            return nil
        }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else {
            return nil
        }
        for index in timings.indices {
            if timings[index].presentationTimeStamp.isValid {
                timings[index].presentationTimeStamp = CMTimeAdd(timings[index].presentationTimeStamp, offset)
            }
            timings[index].decodeTimeStamp = .invalid
        }

        var retimed: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleBufferOut: &retimed
        ) == noErr else { return nil }
        return retimed
    }

    private func limitedMicrophoneSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee,
              streamDescription.mFormatID == kAudioFormatLinearPCM,
              streamDescription.mBitsPerChannel == 32,
              streamDescription.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return sampleBuffer }

        let byteCount = CMBlockBufferGetDataLength(blockBuffer)
        guard byteCount > 0 else { return sampleBuffer }

        var data = Data(count: byteCount)
        let copyStatus = data.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: byteCount, destination: baseAddress)
        }
        guard copyStatus == noErr else { return sampleBuffer }

        let limited = data.withUnsafeMutableBytes { SoftLimiter.limit($0.bindMemory(to: Float.self)) }
        guard limited else { return sampleBuffer }

        var limitedBlockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &limitedBlockBuffer
        ) == noErr, let limitedBlockBuffer else { return sampleBuffer }

        let replaceStatus = data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: baseAddress, blockBuffer: limitedBlockBuffer, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard replaceStatus == noErr else { return sampleBuffer }

        var timingCount: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &timingCount) == noErr, timingCount > 0 else {
            return sampleBuffer
        }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: timingCount)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: timingCount, arrayToFill: &timings, entriesNeededOut: &timingCount) == noErr else {
            return sampleBuffer
        }

        var limitedSampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: limitedBlockBuffer,
            formatDescription: formatDescription,
            sampleCount: CMSampleBufferGetNumSamples(sampleBuffer),
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &limitedSampleBuffer
        ) == noErr else { return sampleBuffer }

        return limitedSampleBuffer
    }

    private func effectiveDuration(for sampleBuffer: CMSampleBuffer) -> CMTime {
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        if duration.isValid, duration.isNumeric, CMTimeCompare(duration, .zero) > 0 {
            return duration
        }
        return recordingSyntheticFrameDuration
    }

    private func endSessionTime() -> CMTime? {
        guard let lastVideoPresentationTime else { return nil }
        let endTime = CMTimeAdd(lastVideoPresentationTime, lastVideoDuration)
        return endTime.isValid && endTime.isNumeric ? endTime : nil
    }

    private func makeSampleBuffer(from image: CGImage, presentationTime: CMTime, duration: CMTime = .invalid) -> CMSampleBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &description
        ) == noErr, let description else { return nil }

        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: description,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr else { return nil }
        return sampleBuffer
    }

    private func makeBlackImage() -> CGImage? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return nil }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// After a failure the file still plays up to the last finished piece, so
    /// it is replaced only when there is nothing to watch in it.
    private func keepWhatWasWritten(completion: @escaping @Sendable (URL?) -> Void) {
        Task {
            if await RecordingVault.isPlayable(self.url) {
                completion(self.url)
            } else {
                self.queue.async { self.writeFallbackMovie(completion: completion) }
            }
        }
    }

    private func writeFallbackMovie(completion: @escaping @Sendable (URL?) -> Void) {
        try? FileManager.default.removeItem(at: url)
        do {
            let fallbackWriter = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            input.expectsMediaDataInRealTime = false
            guard fallbackWriter.canAdd(input), let image = makeBlackImage() else {
                completion(nil)
                return
            }
            fallbackWriter.add(input)
            fallbackWriter.startWriting()
            fallbackWriter.startSession(atSourceTime: .zero)
            guard let sampleBuffer = makeSampleBuffer(
                from: image,
                presentationTime: .zero,
                duration: CMTime(value: 1, timescale: 10)
            ), input.append(sampleBuffer) else {
                fallbackWriter.cancelWriting()
                completion(nil)
                return
            }
            fallbackWriter.endSession(atSourceTime: recordingSyntheticFrameDuration)
            input.markAsFinished()
            nonisolated(unsafe) let writerForCompletion = fallbackWriter
            fallbackWriter.finishWriting {
                completion(writerForCompletion.status == .completed ? self.url : nil)
            }
        } catch {
            completion(nil)
        }
    }
}

/// Forwards ScreenCaptureKit video and system-audio buffers to the engine.
private final class RecordingStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let engine: RecordingEngine

    init(engine: RecordingEngine) {
        self.engine = engine
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            // Skip frames that aren't complete (e.g. idle/blank) so only real
            // updates are encoded.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  statusRaw == SCFrameStatus.complete.rawValue else { return }
            engine.appendVideo(SampleBufferBox(buffer: sampleBuffer))
        case .audio:
            engine.appendSystemAudio(SampleBufferBox(buffer: sampleBuffer))
        default:
            // Microphone audio (ScreenCaptureKit, macOS 15+) shares the video
            // clock, so it aligns with the writer session.
            if #available(macOS 15.0, *), type == .microphone {
                engine.appendMicrophone(SampleBufferBox(buffer: sampleBuffer),
                                        capturedAt: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            }
        }
    }
}

/// Forwards microphone buffers to the engine, stamped with the clock the
/// pictures use, so that sound from another microphone still fits.
private final class RecordingMicOutput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let engine: RecordingEngine
    private let clock: CMClock?

    init(engine: RecordingEngine, clock: CMClock?) {
        self.engine = engine
        self.clock = clock
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let clock {
            let converted = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock())
            if converted.isNumeric { time = converted }
        }
        engine.appendMicrophone(SampleBufferBox(buffer: sampleBuffer), capturedAt: time)
    }
}

/// Draws an orange border around the area being recorded (the whole view, or a
/// selected region). It lives in a click-through window excluded from capture so
/// it never appears in the recording.
@MainActor
private final class RecordingBorderView: NSView {
    /// The region being recorded in view points (top-left origin), or nil for
    /// the whole screen.
    var region: CGRect?
    /// Grey while the recording is paused.
    var paused = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lineWidth: CGFloat = 6
        // Inset by half the line width so the full stroke stays on screen.
        let rect = (region ?? bounds).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        context.setStrokeColor((paused ? NSColor.systemGray : .systemOrange).cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(rect)
    }
}

/// Records the screen (or a selected region) to an MP4 using ScreenCaptureKit
/// for video and optional system audio, plus an optional microphone via
/// AVCaptureSession, mirroring TeachLens's recording feature.
@MainActor
final class RecordingController {
    private let captureService: ScreenCaptureService
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore

    private(set) var isRecording = false
    private var timeline: RecordingTimeline?
    private let vault = RecordingVault()
    private var isStartingRecording = false
    private var isStoppingRecording = false
    private var isFinalizingRecording = false
    private var onStateChange: ((Bool) -> Void)?
    /// Called right before the Save dialog is shown so any obscuring overlay
    /// (e.g. a zoom overlay at `.screenSaver` level) can be dismissed first.
    var onWillShowSaveDialog: (() -> Void)?

    private var stream: SCStream?
    private var streamStop: StreamStopObserver?
    private var streamOutput: RecordingStreamOutput?
    private var teacherWindows: TeacherWindowFilter? { didSet { if teacherWindows !== oldValue { oldValue?.stop() } } }
    private var micOutput: RecordingMicOutput?
    private var captureSession: AVCaptureSession?
    private var engine: RecordingEngine?
    private var borderWindow: NSWindow?
    private var recordingDisplay: DisplayDescriptor?
    private var recordingSourceRect: CGRect?
    private let webcam: WebcamOverlayController
    private let sampleQueue = DispatchQueue(label: "com.teachlens.recorder.samples")
    private var clipEditor: VideoClipEditorController?
    private let countdown = RecordingCountdown()
    /// Called when the recording pauses or goes on.
    var onPauseChange: ((Bool) -> Void)?
    /// Whether the teacher's voice is being recorded right now.
    private(set) var recordsVoice = false { didSet { if recordsVoice != oldValue { onVoiceChange?() } } }
    var onVoiceChange: (() -> Void)?
    /// Opens Settings ▸ Record.
    var onOpenSettings: (() -> Void)?
    /// The microphone in use, and what to watch while it records.
    private var microphoneID: String?
    private var microphoneObservers: [NSObjectProtocol] = []
    private static let askedAboutVoiceKey = "askedAboutRecordingVoice"

    init(
        captureService: ScreenCaptureService,
        displayManager: DisplayManager,
        permissionService: PermissionService,
        settingsStore: SettingsStore
    ) {
        self.captureService = captureService
        self.displayManager = displayManager
        self.permissionService = permissionService
        self.settingsStore = settingsStore
        self.webcam = WebcamOverlayController(permissionService: permissionService)
    }

    /// The teacher's picture, shown for as long as it is switched on.
    var pictureHidden: Bool { get { webcam.isHidden } set { webcam.isHidden = newValue } }
    /// Zoom, drawing or a selection is using the mouse.
    var mouseIsBusy = false { didSet { webcam.letsClicksThrough = mouseIsBusy || isSelectingRegion } }
    private var isSelectingRegion = false { didSet { webcam.letsClicksThrough = mouseIsBusy || isSelectingRegion } }

    /// Follows the settings. `explain` answers the teacher who just switched it.
    func updatePicture(explain: Bool = false) {
        let settings = settingsStore.load()
        guard settings.webcamEnabled else { return webcam.stop() }
        let area = recordingDisplay.map { recordedArea(display: $0, region: recordingSourceRect) }
        Task { @MainActor in
            let shown = await webcam.show(settings: settings, recordedArea: area)
            guard explain, settingsStore.load().webcamEnabled else { return }
            if !shown {
                let denied = permissionService.cameraStatus() == .denied
                GlassToast.shared.show(symbol: "video.slash.fill",
                                       title: L10n.t("The camera can’t be shown", "無法顯示相機畫面"),
                                       message: denied ? L10n.t("Allow TeachLens to use the camera.", "請允許 TeachLens 使用相機。")
                                           : L10n.t("No camera was found, or another app is using it.", "找不到相機，或其他 App 正在使用。"),
                                       tint: .orange,
                                       action: denied ? GlassToast.Action(title: L10n.t("Allow…", "允許…")) { [permissionService] in
                                           permissionService.openCameraSettings()
                                       } : nil, duration: 6)
            } else if webcam.isHidden {
                GlassToast.shared.show(symbol: "eye.slash", title: L10n.t("All overlays are hidden", "畫面提示目前是隱藏的"),
                                       message: L10n.t("Your picture appears when you bring them back.", "恢復畫面提示後，頭像就會出現。"))
            } else if webcam.isShowing {
                GlassToast.shared.show(symbol: "person.crop.circle.fill",
                                       title: L10n.t("Your picture is on", "已顯示你的頭像"),
                                       message: L10n.t("Drag it anywhere. It is part of recordings.", "可拖到任何位置，錄影時會一起錄進去。"),
                                       tint: .green, duration: 4)
            }
        }
    }

    /// At launch: brings the picture back, without asking for anything.
    func restorePicture() {
        guard permissionService.cameraStatus() == .granted else { return }
        updatePicture()
    }

    func updatePictureIfShowing() {
        if webcam.isShowing { updatePicture() }
    }

    func pictureMoved() {
        var settings = settingsStore.load()
        settings.webcamPosition = WebcamOverlayController.Position.dragged.rawValue
        settingsStore.save(settings)
    }

    func cameraConnected() {
        if !webcam.isShowing { restorePicture() }
    }

    func cameraDisconnected(_ device: AVCaptureDevice) {
        guard webcam.isUsing(device) else { return }
        webcam.stop()
        GlassToast.shared.show(symbol: "video.slash.fill", title: L10n.t("The camera was disconnected", "相機已中斷連接"),
                               message: L10n.t("Your picture comes back when it is connected again.", "接回後頭像會自動恢復。"),
                               tint: .orange, duration: 5)
    }

    /// Toggles recording. When starting, `region` chooses whole-screen vs. a
    /// dragged region. `onStateChange(true/false)` reports start/stop.
    func toggle(region: Bool, onStateChange: @escaping (Bool) -> Void) {
        if countdown.isCounting {
            countdown.cancel()
        } else if isStoppingRecording || isFinalizingRecording || isStartingRecording || clipEditor != nil {
            NSSound.beep()
        } else if isRecording {
            stop()
        } else {
            self.onStateChange = onStateChange
            start(region: region)
        }
    }

    var isPaused: Bool { timeline?.isPaused ?? false }

    /// The recorded length so far, without pauses; nil when not recording.
    var elapsed: TimeInterval? { timeline?.elapsed(at: Self.captureClock.seconds) }

    /// The clock ScreenCaptureKit stamps its pictures and sound with.
    private static var captureClock: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    func togglePause() {
        guard isRecording, !isStoppingRecording, var timeline else {
            NSSound.beep()
            return
        }
        let now = Self.captureClock
        if timeline.isPaused {
            timeline.resume(at: now.seconds)
            engine?.resume(at: now)
        } else {
            timeline.pause(at: now.seconds)
            engine?.pause(at: now)
        }
        self.timeline = timeline
        (borderWindow?.contentView as? RecordingBorderView)?.paused = timeline.isPaused
        onPauseChange?(timeline.isPaused)
    }

    private func start(region: Bool) {
        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            return
        }
        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            return
        }

        if let free = vault.freeBytes(), free < 2_000_000_000 {
            GlassToast.shared.show(
                symbol: "externaldrive.badge.exclamationmark",
                title: L10n.t("Disk space is low", "磁碟空間不足"),
                message: L10n.t("Under 2 GB is free. A long recording may stop early.", "剩不到 2 GB，錄太長可能會中斷。"),
                tint: .orange, duration: 5)
        }
        isStartingRecording = true
        askAboutVoiceOnce()
        if settingsStore.load().recordMicrophone, permissionService.microphoneStatus() == .notDetermined {
            // Before the recording starts, so macOS's question isn't in it.
            permissionService.requestMicrophoneAccess { [weak self] in self?.start(region: region, on: display) }
        } else {
            start(region: region, on: display)
        }
    }

    /// Without the microphone a lesson is silent, and nothing on screen says
    /// so. Asked once, before the first recording.
    private func askAboutVoiceOnce() {
        let defaults = UserDefaults.standard
        var settings = settingsStore.load()
        guard !settings.recordMicrophone, !defaults.bool(forKey: Self.askedAboutVoiceKey) else { return }
        defaults.set(true, forKey: Self.askedAboutVoiceKey)
        let alert = NSAlert()
        alert.messageText = L10n.t("Record your voice too?", "要錄進你的聲音嗎？")
        alert.informativeText = L10n.t("Otherwise the video has no sound from you. You can change this in Settings ▸ Record.",
                                       "不錄的話，影片裡不會有你的聲音。之後可在「設定 ▸ 錄影」更改。")
        alert.addButton(withTitle: L10n.t("Record My Voice", "錄進我的聲音"))
        alert.addButton(withTitle: L10n.t("Screen Only", "只錄畫面"))
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        settings.recordMicrophone = true
        settingsStore.save(settings)
    }

    private func start(region: Bool, on display: DisplayDescriptor) {
        if region {
            isSelectingRegion = true
            selectRegion(on: display) { [weak self] rect in
                guard let self else { return }
                self.isSelectingRegion = false
                guard let rect else {
                    self.isStartingRecording = false
                    return
                }
                self.beginCapture(display: display, sourceRect: rect)
            }
        } else {
            beginCapture(display: display, sourceRect: fullDisplaySourceRect(for: display))
        }
    }

    private func fullDisplaySourceRect(for display: DisplayDescriptor) -> CGRect {
        CGRect(origin: .zero, size: display.frame.size)
    }

    private func beginCapture(display: DisplayDescriptor, sourceRect: CGRect?) {
        recordingDisplay = display
        recordingSourceRect = sourceRect
        // Show the orange recording border first so it's part of our own windows
        // (excluded from capture) before the stream filter is built.
        showBorder(display: display, region: sourceRect)
        // Show the webcam picture-in-picture overlay (if enabled), positioned
        // inside the recorded area so it appears within the recording.
        Task { @MainActor in
            let settings = self.settingsStore.load()
            let area = self.recordedArea(display: display, region: sourceRect)
            await self.webcam.show(settings: settings, recordedArea: area)
            if settings.recordCountdown, await !self.countdown.run(over: area) {
                // Pressed again before it began: nothing was recorded.
                self.cleanup()
                return
            }
            do {
                try await self.startStreaming(display: display, sourceRect: sourceRect)
                self.countdown.hide()
                self.isStartingRecording = false
                self.isRecording = true
                self.timeline = RecordingTimeline(startedAt: Self.captureClock.seconds)
                self.onStateChange?(true)
                self.announceGaps()
            } catch {
                self.isStartingRecording = false
                if let url = self.engine?.url { try? FileManager.default.removeItem(at: url) }
                self.cleanup()
                self.presentError(error)
                self.onStateChange?(false)
            }
        }
    }

    /// Shows a click-through orange border around the recorded area. The window
    /// is marked non-shareable so it never appears in the recording.
    private func showBorder(display: DisplayDescriptor, region: CGRect?) {
        let window = NSWindow(
            contentRect: display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // Sit above the zoom/draw overlay (also at `.screenSaver`) so the border
        // stays visible while zoomed and drawing. It's click-through and
        // non-shareable, so it neither blocks input nor appears in the recording.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        TeacherWindows.register(window)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false

        let view = RecordingBorderView(frame: CGRect(origin: .zero, size: display.frame.size))
        view.region = region
        window.contentView = view
        window.orderFrontRegardless()
        self.borderWindow = window
    }

    private func hideBorder() {
        borderWindow?.orderOut(nil)
        borderWindow = nil
    }

    /// The recorded area in global (bottom-left origin) screen coordinates: the
    /// region for a region recording, or the whole display otherwise. `region`
    /// is in display points with a top-left origin, so its Y is flipped.
    private func recordedArea(display: DisplayDescriptor, region: CGRect?) -> CGRect {
        guard let region else { return display.frame }
        return CGRect(
            x: display.frame.minX + region.minX,
            y: display.frame.minY + display.frame.height - region.maxY,
            width: region.width,
            height: region.height
        )
    }

    private func startStreaming(display: DisplayDescriptor, sourceRect: CGRect?) async throws {
        let settings = settingsStore.load()
        let content = try await CaptureFilter.everyWindow()
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            throw ScreenCaptureError.displayNotFound
        }

        // Capture the whole display, including TeachLens's own zoom/draw overlays
        // so annotations made while recording are captured. The orange border
        // and the teacher's toolbar are left out.
        let filter = CaptureFilter.withoutTeacherWindows(content, display: scDisplay)

        let scale = display.scaleFactor
        let configuration = SCStreamConfiguration()
        if let sourceRect { configuration.sourceRect = sourceRect }
        let recorded = sourceRect?.size ?? display.frame.size
        let (pixelWidth, pixelHeight) = RecordingSize.fitted(
            width: Int(recorded.width * scale), height: Int(recorded.height * scale), fullHD: settings.recordFullHD)
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        // One more than usual: the engine holds on to the picture on screen.
        configuration.queueDepth = 6

        let wantsSystemAudio = settings.recordSystemAudio
        if wantsSystemAudio {
            configuration.capturesAudio = true
        }
        // A microphone plugged in later is recorded from then on, so the track
        // is there even when none is connected yet.
        let wantsMic = settings.recordMicrophone && permissionService.microphoneStatus() == .granted

        let url = try vault.newFile(named: ImageExporter.suggestedName(), extension: "mov")
        let engine = try RecordingEngine(
            url: url,
            width: pixelWidth,
            height: pixelHeight,
            systemAudio: wantsSystemAudio,
            microphone: wantsMic,
            onFailure: { [weak self] in
                Task { @MainActor in self?.stopEarly(url: url, byUser: false) }
            }
        )
        await engine.startWriting()
        self.engine = engine

        let streamStop = StreamStopObserver { [weak self] byUser in self?.stopEarly(url: url, byUser: byUser) }
        self.streamStop = streamStop
        let stream = SCStream(filter: filter, configuration: configuration, delegate: streamStop)
        let output = RecordingStreamOutput(engine: engine)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
        if wantsSystemAudio {
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: sampleQueue)
        }
        self.streamOutput = output
        self.stream = stream

        if wantsMic {
            if let device = AudioDevices.microphone(forID: settings.microphoneDeviceID) {
                try? setupMicrophone(device: device, engine: engine, windNoiseRemoval: settings.recordNoiseCancellation)
            }
            watchMicrophones(engine: engine)
        }

        try await stream.startCapture()
        teacherWindows = TeacherWindowFilter(stream: stream, displayID: display.id)
    }

    /// Says at the start what the video won't have, instead of leaving the
    /// teacher to find out after class.
    private func announceGaps() {
        let settings = settingsStore.load()
        var gaps = RecordingGap.find(
            wantsVoice: settings.recordMicrophone, microphone: permissionService.microphoneStatus(),
            hasMicrophone: AudioDevices.microphone(forID: settings.microphoneDeviceID) != nil,
            wantsCamera: settings.webcamEnabled, camera: permissionService.cameraStatus(),
            hasCamera: VideoDevices.camera(forID: settings.webcamDeviceID) != nil)
        // Allowed and connected, but it couldn't be opened.
        if !recordsVoice, !gaps.contains(where: \.isVoice) { gaps.insert(.microphoneMissing, at: 0) }
        guard let first = gaps.first else { return }
        let action: GlassToast.Action
        switch first {
        case .microphoneDenied:
            action = GlassToast.Action(title: L10n.t("Allow…", "允許…")) { [permissionService] in permissionService.openMicrophoneSettings() }
        case .cameraDenied:
            action = GlassToast.Action(title: L10n.t("Allow…", "允許…")) { [permissionService] in permissionService.openCameraSettings() }
        case .voiceOff, .microphoneMissing, .cameraMissing:
            action = GlassToast.Action(title: L10n.t("Settings", "設定")) { [weak self] in self?.onOpenSettings?() }
        }
        GlassToast.shared.show(
            symbol: first.isVoice ? "mic.slash.fill" : "video.slash.fill",
            title: first.isVoice ? L10n.t("This recording won’t have your voice", "這段錄影沒有你的聲音")
                : L10n.t("This recording won’t show the camera", "這段錄影沒有相機畫面"),
            message: gaps.map(\.explanation).joined(separator: "\n"),
            tint: .orange, action: action, duration: 6)
    }

    /// A microphone that is unplugged would leave the rest of the lesson
    /// silent, so another one takes over, and one plugged in later is used.
    private func watchMicrophones(engine: RecordingEngine) {
        let center = NotificationCenter.default
        let changed: @Sendable (Notification) -> Void = { [weak self, weak engine] note in
            let device = note.object as? AVCaptureDevice
            guard device == nil || device?.hasMediaType(.audio) == true else { return }
            let id = device?.uniqueID
            let gone = note.name != AVCaptureDevice.wasConnectedNotification
            MainActor.assumeIsolated {
                guard let self, let engine, engine === self.engine else { return }
                self.microphoneChanged(id: id, gone: gone, engine: engine)
            }
        }
        microphoneObservers = [AVCaptureDevice.wasDisconnectedNotification, AVCaptureDevice.wasConnectedNotification,
                               AVCaptureSession.runtimeErrorNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main, using: changed)
        }
    }

    /// `id` is nil when the sound session itself failed.
    private func microphoneChanged(id: String?, gone: Bool, engine: RecordingEngine) {
        guard isRecording || isStartingRecording, !isStoppingRecording else { return }
        if gone {
            guard recordsVoice, id == nil && captureSession?.isRunning == false || id == microphoneID else { return }
        } else {
            guard !recordsVoice else { return }
        }
        let lost = microphoneID
        stopMicrophone()
        let settings = settingsStore.load()
        let device = AudioDevices.replacement(for: lost, preferred: settings.microphoneDeviceID)
        if let device { try? setupMicrophone(device: device, engine: engine, windNoiseRemoval: settings.recordNoiseCancellation) }
        if recordsVoice, let device {
            GlassToast.shared.show(
                symbol: "mic.fill", title: L10n.t("Now recording with another microphone", "已改用另一支麥克風錄音"),
                message: device.localizedName, tint: .orange, duration: 5)
        } else {
            GlassToast.shared.show(
                symbol: "mic.slash.fill", title: L10n.t("The microphone is gone", "麥克風中斷了"),
                message: L10n.t("Your voice isn’t recorded until you plug one in.", "接上麥克風之前，錄不到你的聲音。"),
                tint: .red, duration: 8)
        }
    }

    private func stopMicrophone() {
        captureSession?.stopRunning()
        captureSession = nil
        micOutput = nil
        microphoneID = nil
        recordsVoice = false
    }

    private func stopWatchingMicrophones() {
        microphoneObservers.forEach(NotificationCenter.default.removeObserver)
        microphoneObservers = []
    }

    private func setupMicrophone(device: AVCaptureDevice, engine: RecordingEngine, windNoiseRemoval: Bool) throws {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { return }
        if windNoiseRemoval {
            _ = AudioDevices.setWindNoiseRemoval(true, on: input)
        }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        let micOut = RecordingMicOutput(engine: engine, clock: session.synchronizationClock)
        output.setSampleBufferDelegate(micOut, queue: sampleQueue)
        session.startRunning()
        self.captureSession = session
        self.micOutput = micOut
        microphoneID = device.uniqueID
        recordsVoice = session.isRunning
    }

    /// The recording at `url` can't go on: macOS ended the capture (a display
    /// was unplugged, sharing was stopped in the menu bar) or the disk is full.
    /// Finish it now, so the teacher isn't left with a clock that still runs.
    private func stopEarly(url: URL, byUser: Bool) {
        guard isRecording, !isStoppingRecording, engine?.url == url else { return }
        if !byUser {
            GlassToast.shared.show(
                symbol: "exclamationmark.triangle.fill",
                title: L10n.t("Recording stopped early", "錄影提早停止"),
                message: L10n.t("Everything up to here is kept. Check the disk space and the display.",
                                "到目前為止的內容都有保留，請檢查磁碟空間與螢幕連線。"),
                tint: .orange, duration: 8)
        }
        stop()
    }

    private func stop() {
        guard isRecording, !isStoppingRecording else { return }
        isStoppingRecording = true
        isFinalizingRecording = true
        hideBorder()
        stopWatchingMicrophones()
        stopMicrophone()

        let engine = self.engine
        let stream = self.stream
        let recordingDisplay = self.recordingDisplay
        let recordingSourceRect = self.recordingSourceRect
        self.stream = nil
        self.streamStop = nil
        self.streamOutput = nil
        teacherWindows = nil
        self.recordingDisplay = nil
        self.recordingSourceRect = nil

        Task { @MainActor in
            try? await stream?.stopCapture()
            if let recordingDisplay,
               let image = try? await self.captureFallbackFrame(display: recordingDisplay, sourceRect: recordingSourceRect) {
                engine?.appendVideoImageAtEnd(RecordingImageFrame(image: image, presentationTime: Self.captureClock))
            }
            engine?.appendBlackVideoFrameIfNeeded(presentationTime: Self.captureClock)
            self.updatePicture()
            await engine?.waitForQueuedAppends()
            engine?.finish { url in
                Task { @MainActor in
                    self.engine = nil
                    self.timeline = nil
                    self.isRecording = false
                    self.isStoppingRecording = false
                    self.onStateChange?(false)
                    if let url {
                        self.presentSave(recording: await Self.makeMP4(from: url))
                    } else {
                        self.isFinalizingRecording = false
                        self.presentError(ScreenCaptureError.recordingFailed)
                    }
                }
            }
        }
    }

    private func captureFallbackFrame(display: DisplayDescriptor, sourceRect: CGRect?) async throws -> CGImage {
        let frame = try await captureService.captureDisplay(display, showing: .everything)
        guard let sourceRect else { return frame.image }
        let scale = display.scaleFactor
        let pixelRect = CGRect(
            x: sourceRect.minX * scale,
            y: sourceRect.minY * scale,
            width: sourceRect.width * scale,
            height: sourceRect.height * scale
        ).integral
        return frame.image.cropping(to: pixelRect) ?? frame.image
    }

    /// Turns the crash-safe .mov into the .mp4 everyone can open, without
    /// encoding it again. Returns the .mov when that fails.
    private static func makeMP4(from movie: URL) async -> URL {
        let target = RecordingVault.freeURL(in: movie.deletingLastPathComponent(),
                                            name: movie.deletingPathExtension().lastPathComponent, extension: "mp4")
        if await SoundMixdown.isNeeded(for: movie) {
            // A long lesson takes a moment.
            let notice = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                GlassToast.shared.show(symbol: "waveform", title: L10n.t("Preparing the video…", "正在準備影片…"), duration: 60)
            }
            let mixed = await SoundMixdown.write(movie, to: target)
            notice.cancel()
            GlassToast.shared.hide(titled: L10n.t("Preparing the video…", "正在準備影片…"))
            if mixed {
                try? FileManager.default.removeItem(at: movie)
                return target
            }
        }
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPresetPassthrough) else {
            return movie
        }
        session.outputURL = target
        session.outputFileType = .mp4
        nonisolated(unsafe) let unsafeSession = session
        let converted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            unsafeSession.exportAsynchronously {
                continuation.resume(returning: unsafeSession.status == .completed)
            }
        }
        try? FileManager.default.removeItem(at: converted ? movie : target)
        return converted ? target : movie
    }

    private func presentSave(recording: URL) {
        // Dismiss any zoom overlay first so the editor isn't hidden behind it.
        onWillShowSaveDialog?()
        DispatchQueue.main.async { [weak self] in
            self?.presentClipEditor(recording: recording)
        }
    }

    /// Shows the clip editor (preview, trim, append) before saving. It opens as
    /// a normal window with a Dock tile, so the teacher can switch away and
    /// return to it as needed.
    private func presentClipEditor(recording: URL) {
        let editor = VideoClipEditorController()
        self.clipEditor = editor
        editor.present(tempURL: recording, suggestedName: "\(ImageExporter.suggestedName()).mp4", onSave: { [weak self] editedURL in
            self?.clipEditor = nil
            self?.save(editedURL, original: recording)
        }, onCancel: { [weak self] in
            self?.clipEditor = nil
            self?.decideUnsaved(recording, original: recording)
        })
    }

    /// Asks where to save `video`. `original` is the untouched recording in the
    /// vault; it goes away only once the video is safely in its place.
    private func save(_ video: URL, original: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(ImageExporter.suggestedName()).\(video.pathExtension)"
        panel.allowedContentTypes = [video.pathExtension == "mov" ? .quickTimeMovie : .mpeg4Movie]
        panel.canCreateDirectories = true
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }

        guard panel.runModal() == .OK, let destination = panel.url else {
            decideUnsaved(video, original: original)
            return
        }
        do {
            try VideoPlacement.place(video, at: destination, keepingOriginal: false)
        } catch {
            NSAlert(error: error).runModal()
            decideUnsaved(video, original: original)
            return
        }
        if video != original { try? FileManager.default.removeItem(at: original) }
        isFinalizingRecording = false
        ExportFeedback.saved(destination, title: L10n.t("Recording saved", "錄影已儲存"))
    }

    /// A recording is deleted only when the teacher says so.
    private func decideUnsaved(_ video: URL, original: URL) {
        let alert = NSAlert()
        alert.messageText = L10n.t("This recording isn’t saved yet", "這段錄影還沒存檔")
        alert.informativeText = L10n.t("Keep for later leaves it on this Mac so you can save it another time.",
                                       "選「先保留」會留在這台 Mac，之後再存。")
        alert.addButton(withTitle: L10n.t("Save…", "儲存…"))
        alert.addButton(withTitle: L10n.t("Keep for Later", "先保留"))
        alert.addButton(withTitle: L10n.t("Delete", "刪除")).hasDestructiveAction = true
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save(video, original: original)
            return
        case .alertThirdButtonReturn:
            for url in Set([video, original]) { try? FileManager.default.removeItem(at: url) }
        default:
            var kept = original
            if video != original {
                let edited = RecordingVault.freeURL(in: vault.folder,
                                                    name: original.deletingPathExtension().lastPathComponent
                                                        + L10n.t(" edited", " 剪輯"), extension: video.pathExtension)
                if (try? FileManager.default.moveItem(at: video, to: edited)) != nil { kept = edited }
            }
            Self.announceKept([kept], title: L10n.t("Recording kept", "錄影已保留"))
        }
        isFinalizingRecording = false
    }

    /// Reminds the teacher of recordings that were never saved, for example
    /// because TeachLens quit during a class.
    func remindOfLeftovers() {
        guard !isRecording, !isStartingRecording, !isFinalizingRecording else { return }
        let files = vault.leftovers()
        guard !files.isEmpty else { return }
        Self.announceKept(files, title: L10n.t("\(files.count) unsaved recording(s)", "有 \(files.count) 段錄影還沒存檔"))
    }

    private static func announceKept(_ files: [URL], title: String) {
        GlassToast.shared.show(
            symbol: "film.stack", title: title,
            message: L10n.t("Move them to your own folder when you like.", "可從 Finder 移到你要的資料夾。"),
            tint: .orange,
            action: GlassToast.Action(title: L10n.t("Show", "顯示")) {
                NSWorkspace.shared.activateFileViewerSelecting(files)
            },
            duration: 8)
    }

    /// Opens an existing video file in the clip editor (trim, append, save),
    /// mirroring TeachLens's standalone "Trim" workflow. The edited result is
    /// exported and the user picks where to save it.
    func openForTrim() {
        let open = NSOpenPanel()
        open.title = L10n.t("Trim Video", "剪輯影片")
        open.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard open.runModal() == .OK, let url = open.url else { return }
        let editor = VideoClipEditorController()
        self.clipEditor = editor
        editor.present(tempURL: url, suggestedName: "\(ImageExporter.suggestedName()).mp4", onSave: { [weak self] editedURL in
            self?.clipEditor = nil
            self?.saveTrimmedClip(editedURL: editedURL, originalURL: url)
        }, onCancel: { [weak self] in
            self?.clipEditor = nil
        })
    }

    /// Action for saving a clip opened from an existing file (the Trim
    /// workflow). If the editor exported a new temp file, that temp is moved
    /// into place; if it returned the user's own original (no edits), the
    /// original is copied so it is preserved — matching Windows ZoomIt, which
    /// never deletes the source file.
    enum TrimSaveAction: Equatable { case move, copy }

    static func trimSaveAction(editedURL: URL, originalURL: URL) -> TrimSaveAction {
        editedURL == originalURL ? .copy : .move
    }

    /// Saves a clip that was opened from an existing file, always preserving the
    /// user's original source file.
    private func saveTrimmedClip(editedURL: URL, originalURL: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(ImageExporter.suggestedName()).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }

        let action = Self.trimSaveAction(editedURL: editedURL, originalURL: originalURL)
        if panel.runModal() == .OK, let destination = panel.url {
            do {
                try VideoPlacement.place(editedURL, at: destination, keepingOriginal: action == .copy)
                ExportFeedback.saved(destination, title: L10n.t("Video saved", "影片已儲存"))
            } catch {
                NSAlert(error: error).runModal()
            }
        } else if action == .move {
            // Discard the temp export; never delete the user's original file.
            try? FileManager.default.removeItem(at: editedURL)
        }
    }

    private func selectRegion(on display: DisplayDescriptor, completion: @escaping (CGRect?) -> Void) {
        Task { @MainActor in
            do {
                let frame = try await captureService.captureDisplay(display)
                let window = SnipWindow(
                    contentRect: frame.display.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.level = .screenSaver
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                window.backgroundColor = .clear
                window.isOpaque = false
                window.isReleasedWhenClosed = false

                let view = SnipSelectionView(
                    frame: CGRect(origin: .zero, size: frame.display.frame.size),
                    image: frame.image
                )
                var holder: NSWindow? = window
                var cursorLease: CrosshairCursorLease?
                view.onComplete = { rect in
                    cursorLease?.invalidate()
                    cursorLease = nil
                    if let holder { EscapeKey.shared.uncover(holder) }
                    holder?.orderOut(nil)
                    holder = nil
                    FocusReturn.giveBack()
                    completion(rect)
                }
                window.contentView = view
                window.makeKeyAndOrderFront(nil)
                FocusReturn.takeFocus()
                window.makeFirstResponder(view)
                EscapeKey.shared.cover(window) { [weak view] in view?.onComplete?(nil) }
                cursorLease = CrosshairCursorLease(window: window)
                cursorLease?.activate()
            } catch {
                completion(nil)
            }
        }
    }

    private func cleanup() {
        stopWatchingMicrophones()
        stopMicrophone()
        stream = nil
        streamStop = nil
        streamOutput = nil
        teacherWindows = nil
        engine = nil
        timeline = nil
        recordingDisplay = nil
        recordingSourceRect = nil
        isFinalizingRecording = false
        isStartingRecording = false
        isStoppingRecording = false
        countdown.hide()
        hideBorder()
        updatePicture()
        isRecording = false
    }

    private func presentError(_ error: Error) {
        let alert = NSAlert(error: error)
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        alert.runModal()
    }
}
