@preconcurrency import AVFoundation

/// One sound track of a movie that is being written. The writer closes up
/// holes in the sound, which moves everything after them ahead of the picture.
/// A hole (the microphone was unplugged, a buffer was dropped) is therefore
/// filled with silence. Use from one queue only.
final class SoundTrackInput: @unchecked Sendable {
    let input: AVAssetWriterInput
    /// Where the sound written so far ends, in movie time.
    private var end: CMTime?
    private var format: CMFormatDescription?

    init?(writer: AVAssetWriter, realTime: Bool = true) {
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.settings)
        input.expectsMediaDataInRealTime = realTime
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
    }

    private static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 128_000
        ]
    }

    func append(_ buffer: CMSampleBuffer) {
        let start = CMSampleBufferGetPresentationTimeStamp(buffer)
        let length = CMSampleBufferGetDuration(buffer)
        format = CMSampleBufferGetFormatDescription(buffer) ?? format
        // Clocks jitter a little; only a missing buffer is a hole.
        if let end {
            let hole = CMTimeSubtract(start, end).seconds
            // Too late: `keepUp` has written silence there already.
            if hole < -length.seconds / 2 { return }
            if hole > length.seconds / 2, !fill(until: start) { return }
        }
        guard input.isReadyForMoreMediaData, input.append(buffer) else { return }
        end = CMTimeAdd(start, length)
    }

    /// Writes silence when no sound has come for a while. The writer saves a
    /// piece of the movie only once every track has reached its end, so one
    /// quiet track would leave the whole recording unplayable after a crash.
    func keepUp(with time: CMTime) {
        guard CMTimeSubtract(time, end ?? .zero).seconds > 2 else { return }
        if end == nil { end = .zero }
        if format == nil { format = Self.standardFormat }
        // Sound still on its way keeps its place.
        _ = fill(until: CMTimeSubtract(time, CMTime(value: 1, timescale: 1)))
    }

    private static var standardFormat: CMFormatDescription? {
        var layout = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        return format
    }

    /// Writes silence up to `start`. False when the writer needs a break; the
    /// rest follows with the next buffer.
    private func fill(until start: CMTime) -> Bool {
        while let from = end {
            let missing = CMTimeSubtract(start, from).seconds
            guard missing > 0.001 else { return true }
            guard input.isReadyForMoreMediaData,
                  let format, let silence = Self.silence(format, from: from, seconds: min(missing, 1)),
                  input.append(silence) else { return false }
            end = CMTimeAdd(from, CMSampleBufferGetDuration(silence))
        }
        return true
    }

    private static func silence(_ format: CMFormatDescription, from start: CMTime, seconds: Double) -> CMSampleBuffer? {
        guard let layout = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              layout.mFormatID == kAudioFormatLinearPCM, layout.mSampleRate > 0 else { return nil }
        let frames = max(1, Int((seconds * layout.mSampleRate).rounded()))
        let planes = layout.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(layout.mChannelsPerFrame) : 1
        let bytes = frames * Int(layout.mBytesPerFrame) * planes
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr
        else { return nil }
        var silence: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: start, packetDescriptions: nil, sampleBufferOut: &silence) == noErr else { return nil }
        return silence
    }
}

/// Rounds off samples close to full volume, so loud speech or two sounds added
/// together don't crackle.
enum SoftLimiter {
    private static let knee: Float = 0.98

    static func limit(_ samples: UnsafeMutableBufferPointer<Float>) -> Bool {
        var limited = false
        for index in samples.indices {
            let sample = samples[index]
            if !sample.isFinite {
                samples[index] = 0
                limited = true
                continue
            }
            let magnitude = abs(sample)
            if magnitude > knee {
                let excess = magnitude - knee
                let softened = knee + (1 - knee) * (excess / (excess + 1))
                samples[index] = sample < 0 ? -softened : softened
                limited = true
            }
        }
        return limited
    }
}

/// Turns the sound tracks of a movie into one. Browsers and many players only
/// play the first track, which would leave out the teacher's voice, or in an
/// edited movie everything after the first cut.
enum SoundMixdown {
    static func isNeeded(for movie: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        return (tracks?.count ?? 0) > 1
    }

    /// Writes `movie` as an MP4 with one sound track. The pictures are copied
    /// as they are. False when it fails; nothing is left at `target` then.
    static func write(_ movie: URL, to target: URL) async -> Bool {
        do {
            try await mix(movie, to: target)
            return true
        } catch {
            try? FileManager.default.removeItem(at: target)
            return false
        }
    }

    private static func mix(_ movie: URL, to target: URL) async throws {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard let picture = try await asset.loadTracks(withMediaType: .video).first, !sounds.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (formats, transform) = try await picture.load(.formatDescriptions, .preferredTransform)

        let reader = try AVAssetReader(asset: asset)
        nonisolated(unsafe) let pictureOutput = AVAssetReaderTrackOutput(track: picture, outputSettings: nil)
        nonisolated(unsafe) let soundOutput = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        pictureOutput.alwaysCopiesSampleData = false
        reader.add(pictureOutput)
        reader.add(soundOutput)

        let writer = try AVAssetWriter(outputURL: target, fileType: .mp4)
        nonisolated(unsafe) let pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats.first)
        pictureInput.expectsMediaDataInRealTime = false
        pictureInput.transform = transform
        writer.add(pictureInput)
        guard let soundTrack = SoundTrackInput(writer: writer, realTime: false),
              reader.startReading(), writer.startWriting() else {
            throw writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown)
        }
        writer.startSession(atSourceTime: .zero)

        async let pictures: Void = copy(from: pictureOutput, to: pictureInput) { pictureInput.append($0) }
        async let sound: Void = copy(from: soundOutput, to: soundTrack.input) { soundTrack.input.append(limited($0)) }
        _ = await (pictures, sound)

        guard reader.status == .completed, writer.status == .writing else {
            reader.cancelReading()
            writer.cancelWriting()
            throw writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown)
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func copy(from output: AVAssetReaderOutput, to input: AVAssetWriterInput,
                             append: @escaping (CMSampleBuffer) -> Bool) async {
        nonisolated(unsafe) let output = output
        nonisolated(unsafe) let input = input
        nonisolated(unsafe) let append = append
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "com.teachlens.mixdown")) {
                while input.isReadyForMoreMediaData {
                    guard let buffer = output.copyNextSampleBuffer(), append(buffer) else {
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }

    /// The mixed sound with its peaks rounded off, in place: the reader hands
    /// out a buffer nobody else uses.
    private static func limited(_ buffer: CMSampleBuffer) -> CMSampleBuffer {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return buffer }
        var length = 0
        var bytes: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferIsRangeContiguous(block, atOffset: 0, length: 0),
              CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &bytes) == noErr, let bytes else { return buffer }
        let count = length / MemoryLayout<Float>.size
        bytes.withMemoryRebound(to: Float.self, capacity: count) {
            _ = SoftLimiter.limit(UnsafeMutableBufferPointer(start: $0, count: count))
        }
        return buffer
    }
}

/// What a recording leaves out although the teacher may count on it.
enum RecordingGap: Equatable {
    case voiceOff, microphoneDenied, microphoneMissing
    case cameraDenied, cameraMissing

    var isVoice: Bool {
        switch self {
        case .voiceOff, .microphoneDenied, .microphoneMissing: return true
        case .cameraDenied, .cameraMissing: return false
        }
    }

    static func find(wantsVoice: Bool, microphone: MicrophonePermission, hasMicrophone: Bool,
                     wantsCamera: Bool, camera: MicrophonePermission, hasCamera: Bool) -> [RecordingGap] {
        var gaps: [RecordingGap] = []
        if !wantsVoice {
            gaps.append(.voiceOff)
        } else if !hasMicrophone {
            gaps.append(.microphoneMissing)
        } else if microphone != .granted {
            gaps.append(.microphoneDenied)
        }
        if wantsCamera {
            if !hasCamera {
                gaps.append(.cameraMissing)
            } else if camera != .granted {
                gaps.append(.cameraDenied)
            }
        }
        return gaps
    }

    var explanation: String {
        switch self {
        case .voiceOff: return L10n.t("The microphone is off in Settings ▸ Record.", "「設定 ▸ 錄影」沒有開啟麥克風。")
        case .microphoneDenied: return L10n.t("TeachLens may not use the microphone.", "TeachLens 沒有麥克風權限。")
        case .microphoneMissing: return L10n.t("No microphone found. Plug one in and it is recorded from then on.",
                                               "找不到麥克風，接上後就會開始錄。")
        case .cameraDenied: return L10n.t("TeachLens may not use the camera.", "TeachLens 沒有相機權限。")
        case .cameraMissing: return L10n.t("No camera found.", "找不到相機。")
        }
    }
}

/// Puts a finished video where the teacher wants it. The file that is there
/// already goes away only once the new one is complete.
enum VideoPlacement {
    static func place(_ video: URL, at destination: URL, keepingOriginal: Bool) throws {
        guard video.standardizedFileURL != destination.standardizedFileURL else { return }
        let manager = FileManager.default
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: folder) }
        let ready = folder.appendingPathComponent(destination.lastPathComponent)
        if keepingOriginal {
            try manager.copyItem(at: video, to: ready)
        } else {
            try manager.moveItem(at: video, to: ready)
        }
        do {
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: ready, options: .usingNewMetadataOnly)
            } else {
                try manager.moveItem(at: ready, to: destination)
            }
        } catch {
            if !keepingOriginal { try? manager.moveItem(at: ready, to: video) }
            throw error
        }
    }
}
