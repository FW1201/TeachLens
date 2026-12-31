#if DEBUG
import AVFoundation
import AppKit

/// Self-tests for the sound of recordings, saving them, and notices.
@MainActor
enum RecordingSelfTests {
    static func run() throws {
        try testGaps()
        try testPlacement()
        try testNoticeQueue()
        try testRecordingIcon()
    }

    static func runAsync() async throws {
        try await testOneSoundTrack()
        try await testMicrophoneSwitch()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Recording: " + message) }
    }

    // MARK: Without a movie

    private static func testGaps() throws {
        func gaps(voice: Bool = true, mic: MicrophonePermission = .granted, hasMic: Bool = true,
                  camera: Bool = false, cam: MicrophonePermission = .granted, hasCam: Bool = true) -> [RecordingGap] {
            RecordingGap.find(wantsVoice: voice, microphone: mic, hasMicrophone: hasMic,
                              wantsCamera: camera, camera: cam, hasCamera: hasCam)
        }
        try expect(gaps().isEmpty && gaps(camera: true).isEmpty, "nothing to say when everything is recorded")
        try expect(gaps(voice: false) == [.voiceOff], "a recording without the microphone must be announced")
        try expect(gaps(mic: .denied) == [.microphoneDenied] && gaps(hasMic: false) == [.microphoneMissing],
                   "a missing microphone or permission must be announced")
        try expect(gaps(mic: .denied, camera: true, cam: .denied) == [.microphoneDenied, .cameraDenied]
            && gaps(camera: true, hasCam: false) == [.cameraMissing], "so must a missing camera, if it is wanted")
        try expect(gaps(cam: .denied, hasCam: false).isEmpty, "a camera nobody asked for is no gap")
    }

    private static func testPlacement() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeachLensPlacement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ text: String?) throws -> URL {
            let url = folder.appendingPathComponent(name)
            if let text { try Data(text.utf8).write(to: url) }
            return url
        }
        func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

        let original = try file("lesson.mp4", "old"), edited = try file("edit.mp4", "new")
        try VideoPlacement.place(edited, at: original, keepingOriginal: false)
        try expect(text(original) == "new" && text(edited) == nil, "an edited video can replace the original")
        let copy = try file("copy.mp4", "older")
        try VideoPlacement.place(original, at: copy, keepingOriginal: true)
        try expect(text(copy) == "new" && text(original) == "new", "an unedited video is copied, the original stays")
        try VideoPlacement.place(original, at: original, keepingOriginal: true)
        try expect(text(original) == "new", "saving a video onto itself changes nothing")

        let missing = try file("gone.mp4", nil)
        try expect((try? VideoPlacement.place(missing, at: copy, keepingOriginal: false)) == nil && text(copy) == "new",
                   "a failed save must leave the file that was there")
        try expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["copy.mp4", "lesson.mp4"],
                   "nothing else is left behind")
    }

    private static func testNoticeQueue() throws {
        func notice(_ title: String, button: String? = nil, seconds: TimeInterval = 2) -> NoticeQueue.Notice {
            NoticeQueue.Notice(content: GlassToastContent(symbol: "checkmark", title: title, message: nil, tint: .green,
                                                          actionTitle: button), duration: seconds)
        }
        var queue = NoticeQueue()
        let offer = notice("下課", button: "儲存…", seconds: 12), plain = notice("聚光燈")
        queue.show(offer, at: 0)
        queue.show(plain, at: 3)
        try expect(queue.current == plain && queue.contains(offer.id), "the newest notice shows first")
        let back = queue.next(at: 5)
        try expect(back == offer && back?.duration == 9, "a covered notice with a button comes back for the rest of its time")
        try expect(queue.next(at: 14) == nil, "and only once")
        queue.show(plain, at: 20)
        queue.show(notice("字幕"), at: 21)
        try expect(queue.next(at: 23) == nil, "plain feedback doesn't come back")
        queue.show(offer, at: 30)
        queue.show(notice("下課", button: "儲存…"), at: 31)
        try expect(queue.covered.isEmpty, "the same notice again replaces the old one")
    }

    private static func testRecordingIcon() throws {
        let plain = AppDelegate.recordingIcon(paused: false, voice: true), silent = AppDelegate.recordingIcon(paused: false, voice: false)
        try expect(silent.size.width > plain.size.width * 2 && silent.size.height == plain.size.height,
                   "a recording without the teacher's voice shows a second sign")
    }

    // MARK: Movies

    /// A piece of a 1 kHz tone (or silence), in the format of a given microphone.
    static func sound(from start: Double, seconds: Double = 0.1, volume: Float, rate: Double = 48_000,
                      channels: UInt32 = 2) throws -> CMSampleBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: true),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * seconds)),
              let bytes = pcm.audioBufferList.pointee.mBuffers.mData else { throw SelfTestError.failure("No test sound") }
        pcm.frameLength = pcm.frameCapacity
        let samples = bytes.assumingMemoryBound(to: Float.self)
        for frame in 0..<Int(pcm.frameLength) {
            let value = volume * sinf(Float((start + Double(frame) / rate).truncatingRemainder(dividingBy: 1) * 2 * .pi * 1000))
            for channel in 0..<Int(channels) { samples[frame * Int(channels) + channel] = value }
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMTime(seconds: start, preferredTimescale: 1_000_000_000),
                                        decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: format.formatDescription, sampleCount: CMItemCount(pcm.frameLength),
                             sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                             sampleSizeArray: nil, sampleBufferOut: &buffer)
        guard let buffer, CMSampleBufferSetDataBufferFromAudioBufferList(
            buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr else {
            throw SelfTestError.failure("No test sound")
        }
        return buffer
    }

    /// The loudest sample in each tenth of a second, with all tracks added up.
    static func loudness(of movie: URL) async throws -> (tracks: Int, tenths: [Float]) {
        let asset = AVURLAsset(url: movie)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        reader.startReading()
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 4, destination: &part)
            samples += part
        }
        return (tracks.count, stride(from: 0, to: samples.count - 4_799, by: 4_800).map { start in
            samples[start..<start + 4_800].reduce(0) { max($0, abs($1)) }
        })
    }

    private static func movie(in folder: URL, _ name: String, tracks: Int, seconds: Int,
                              fill: (Int, [SoundTrackInput]) throws -> Void) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90
        ])
        // As in a real recording; otherwise the writer waits for a silent track.
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let sounds = (0..<tracks).compactMap { _ in SoundTrackInput(writer: writer) }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
        guard let picture = created, sounds.count == tracks else { throw SelfTestError.failure("No test movie") }
        for tenth in 0..<seconds * 10 {
            for _ in 0..<500 where !(input.isReadyForMoreMediaData && sounds.allSatisfy(\.input.isReadyForMoreMediaData)) {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard input.isReadyForMoreMediaData else { throw SelfTestError.failure("The test movie got stuck") }
            adaptor.append(picture, withPresentationTime: CMTime(value: CMTimeValue(tenth), timescale: 10))
            try fill(tenth, sounds)
        }
        input.markAsFinished()
        sounds.forEach { $0.input.markAsFinished() }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw SelfTestError.failure("No test movie: \(String(describing: writer.error))") }
        return url
    }

    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeachLensSound-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Computer sound in the first second, the teacher's voice in the third:
    /// both must be in the one track that every player plays.
    private static func testOneSoundTrack() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await movie(in: folder, "two.mov", tracks: 2, seconds: 4) { tenth, sounds in
            let at = Double(tenth) / 10
            sounds[0].append(try sound(from: at, volume: tenth < 10 ? 0.5 : 0))
            // The voice starts late, as it does in a real recording.
            if tenth >= 20 { sounds[1].append(try sound(from: at, volume: tenth < 30 ? 0.5 : 0, rate: 44_100, channels: 1)) }
        }
        let needed = await SoundMixdown.isNeeded(for: source)
        try expect(needed, "two sound tracks have to be mixed")
        let target = folder.appendingPathComponent("one.mp4")
        let mixed = await SoundMixdown.write(source, to: target)
        try expect(mixed, "mixing the sound failed")
        let (tracks, tenths) = try await loudness(of: target)
        try expect(tracks == 1 && tenths.count >= 39, "the video should have one sound track of full length, not \(tracks), \(tenths.count)")
        try expect(tenths[5] > 0.2 && tenths[25] > 0.2 && tenths[15] < 0.05 && tenths[36] < 0.05,
                   "both sounds should stay in their places: \(tenths)")
        let length = try await AVURLAsset(url: target).load(.duration).seconds
        try expect(abs(length - 4) < 0.15, "the mixed video should be as long as before, not \(length)")
        let plays = await RecordingVault.isPlayable(target)
        try expect(plays, "the mixed video needs its pictures")
        let again = await SoundMixdown.isNeeded(for: target)
        try expect(!again, "one track needs no mixing")
        let broken = folder.appendingPathComponent("broken.mov"), nothing = folder.appendingPathComponent("nothing.mp4")
        try Data(count: 1_000).write(to: broken)
        let failed = await SoundMixdown.write(broken, to: nothing)
        try expect(!failed && !FileManager.default.fileExists(atPath: nothing.path), "a failed mix leaves no file")
    }

    /// Another microphone after a second without any: the sound after the hole
    /// must not move ahead of the picture.
    private static func testMicrophoneSwitch() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await movie(in: folder, "switch.mov", tracks: 1, seconds: 5) { tenth, sounds in
            let at = Double(tenth) / 10
            if tenth < 10 {
                sounds[0].append(try sound(from: at, volume: 0.5, rate: 44_100, channels: 1))
            } else if tenth >= 30 {
                sounds[0].append(try sound(from: at, volume: tenth < 40 ? 0.5 : 0))
            }
        }
        let (_, tenths) = try await loudness(of: url)
        try expect(tenths.count >= 45, "the sound should be as long as the video, not \(tenths.count) tenths")
        try expect(tenths[5] > 0.2 && tenths[15] < 0.05 && tenths[25] < 0.05 && tenths[35] > 0.2 && tenths[43] < 0.05,
                   "sound after an unplugged microphone should stay in its place: \(tenths)")
    }
}
#endif
