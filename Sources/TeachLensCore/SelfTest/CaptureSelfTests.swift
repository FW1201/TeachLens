#if DEBUG
import AppKit
import AVFoundation

/// Self-tests for captures, recordings, the clipboard and the class clock.
@MainActor
enum CaptureSelfTests {
    static func run() throws {
        try testRecordingTimeline()
        try testRecordingVault()
        try testRecognizedText()
        try testTextSnippets()
        try testRetinaScreenshotSize()
        try testWindowPicker()
        try testWhiteboardPaste()
        try testBreakTimerSteps()
        try testCountdownLength()
        try testShortcutNames()
        try testToolbarTools()
        try testMissingPermissionIsExplained()
        try testNoticeSize()
    }

    static func runAsync() async throws {
        try await testUnfinishedRecordingIsKept()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Capture: " + message) }
    }

    private static func testRecordingTimeline() throws {
        var timeline = RecordingTimeline(startedAt: 100)
        try expect(timeline.offset(at: 105) == 0, "Recording: nothing is cut before the first pause")
        timeline.pause(at: 110)
        try expect(timeline.isPaused && timeline.offset(at: 112) == nil, "Recording: a pause should drop what is captured")
        try expect(timeline.offset(at: 109) == 0, "Recording: late samples from before the pause should be kept")
        try expect(timeline.elapsed(at: 200) == 10, "Recording: the clock should stand still during a pause")
        timeline.resume(at: 130)
        try expect(timeline.offset(at: 120) == nil && timeline.offset(at: 131) == 20,
                   "Recording: the movie should go on without a gap after a pause")
        try expect(timeline.elapsed(at: 135) == 15, "Recording: the clock should leave pauses out")
        timeline.pause(at: 140)
        timeline.resume(at: 141)
        try expect(timeline.offset(at: 139) == 20 && timeline.offset(at: 142) == 21, "Recording: pauses should add up")
        try expect(RecordingTimeline.text(307) == "5:07" && RecordingTimeline.text(3729) == "1:02:09",
                   "Recording: unexpected clock text")
    }

    private static func testRecordingVault() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeachLensVault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = RecordingVault(folder: folder)
        let first = try vault.newFile(named: "Lesson", extension: "mov")
        try Data(count: 60_000).write(to: first)
        let second = try vault.newFile(named: "Lesson", extension: "mov")
        try expect(second.lastPathComponent == "Lesson 2.mov", "Recordings must never overwrite each other")
        try Data(count: 10).write(to: second)
        try expect(vault.leftovers().map(\.lastPathComponent) == ["Lesson.mov"],
                   "Unsaved recordings should be found again, without empty files")
    }

    /// A recording that was never finished, because the disk filled up or
    /// TeachLens quit, must still play up to its last finished piece.
    private static func testUnfinishedRecordingIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeachLensVault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try RecordingVault(folder: folder).newFile(named: "Lesson", extension: "mov")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 1, timescale: 1)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        // Computer sound is recorded, but the computer never makes any.
        guard let quiet = SoundTrackInput(writer: writer) else { throw SelfTestError.failure("No sound track") }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
        guard let picture = created else { throw SelfTestError.failure("No test picture") }
        func append(_ tenths: CMTimeValue) async throws {
            for _ in 0..<500 where !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            adaptor.append(picture, withPresentationTime: CMTime(value: tenths, timescale: 10))
            quiet.keepUp(with: CMTime(value: tenths, timescale: 10))
        }
        for tenths in 0..<CMTimeValue(50) { try await append(tenths) }
        // The pieces reach the disk a moment later.
        var kept = false
        for _ in 0..<100 where !kept {
            kept = await RecordingVault.isPlayable(url)
            if !kept { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        try expect(kept && writer.status == .writing, "Recording: an unfinished recording must stay playable")
        writer.cancelWriting()

        let broken = folder.appendingPathComponent("Broken.mov")
        try Data(count: 60_000).write(to: broken)
        let brokenPlays = await RecordingVault.isPlayable(broken)
        try expect(!brokenPlays, "Recording: a file without pictures is not a recording")
    }

    private static func testRecognizedText() throws {
        try expect(RecognizedText.joined("今天的課程\n從這裡開始\n\nThis is a sen-\r\ntence that\nends.")
            == "今天的課程從這裡開始\nThis is a sentence that ends.", "Broken lines should become paragraphs")
        // macOS leaves Chinese characters out; a second reading puts them back.
        try expect(RecognizedText.completed("閱讀理解方法", from: "閱讀理解的方法") == "閱讀理解的方法", "A lost character comes back")
        try expect(RecognizedText.completed("閱讀是一種主動", from: "閱讀是一種主動的") == "閱讀是一種主動的", "Also at the end")
        try expect(RecognizedText.completed("閱讀理解的方法", from: "閱讀理解方法") == "閱讀理解的方法", "Nothing is taken away")
        try expect(RecognizedText.completed("閱讀理解方法", from: "閱讀理觧的方法") == "閱讀理解方法", "A different reading is ignored")
        try expect(RecognizedText.completed("學生作品", from: "學生作品老師評語") == "學生作品", "The next column stays out")
        try expect(RecognizedText.completed("Page 1", from: "Page 11") == "Page 1", "Only Chinese characters are added")
        try expect(RecognizedText.link(in: "報名：https://forms.gle/abc123。謝謝") == "https://forms.gle/abc123",
                   "A link inside Chinese text should be found")
        try expect(RecognizedText.link(in: "no link http://") == nil, "Half a link is no link")
        try expect(RecognizedText.menuTitle("\n  一二三四五\n六", limit: 3) == "一二三…", "Menu titles should be one short line")
    }

    private static func testTextSnippets() throws {
        let suite = "TeachLens.TextSnippets.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("No test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let snippets = TextSnippets(defaults: defaults)
        try expect(snippets.add(" 你好 ") && !snippets.add("你好") && !snippets.add("  ") && snippets.all == ["你好"],
                   "Saved texts should be trimmed, never empty and never doubled")
        snippets.remove("你好")
        try expect(snippets.all.isEmpty, "Saved texts should be removable")
    }

    private static func testRetinaScreenshotSize() throws {
        let image = try picture(width: 200, height: 100)
        guard let png = ImageExporter.pngData(image, scale: 2), let read = NSBitmapImageRep(data: png) else {
            throw SelfTestError.failure("A screenshot should export as PNG")
        }
        try expect(read.pixelsWide == 200 && abs(read.size.width - 100) < 0.5,
                   "A Retina screenshot should keep its pixels and paste at its size on screen, got \(read.size)")
    }

    private static func testWindowPicker() throws {
        func window(_ frame: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height]]
        }
        let list = [
            window(CGRect(x: 1500, y: 100, width: 400, height: 300)),
            window(CGRect(x: 1440, y: 0, width: 1920, height: 25), layer: 24),
            window(CGRect(x: 1600, y: 200, width: 300, height: 300), alpha: 0),
            window(CGRect(x: 1600, y: 200, width: 40, height: 40)),
            window(CGRect(x: 100, y: 100, width: 800, height: 600)),
            window(CGRect(x: 1340, y: 50, width: 300, height: 200)),
        ]
        // The second display, right of a 1440-point wide one.
        let found = WindowPicker.rects(from: list, displayOrigin: CGPoint(x: 1440, y: 0), displaySize: CGSize(width: 1920, height: 1080))
        try expect(found == [CGRect(x: 60, y: 100, width: 400, height: 300), CGRect(x: 0, y: 50, width: 200, height: 200)],
                   "Only ordinary, visible windows on the display should be pickable, cut to its edges, got \(found)")
    }

    private static func testWhiteboardPaste() throws {
        guard let png = WhiteboardController.storablePNG(try picture(width: 40, height: 30)) else {
            throw SelfTestError.failure("A picture should be storable on the whiteboard")
        }
        var document = WhiteboardDocument()
        document.addPicture(png: png)
        try expect(document.pages.count == 1 && document.currentPage.imagePNG != nil, "A picture should use an empty page")
        document.addPicture(png: png)
        try expect(document.pages.count == 2, "A second picture should get its own page")

        let ink = WhiteboardColor.palette[0]
        document = WhiteboardDocument()
        try expect(document.addText("第一行\n\n第二行", color: ink, width: 4), "A short text should fit")
        try expect(document.currentPage.strokes.map(\.text) == ["第一行", "第二行"], "Each pasted line should be its own text")
        let lines = Array(repeating: "一", count: 60).joined(separator: "\n")
        document.addText(lines, color: ink, width: 4)
        try expect(document.pages.count > 1, "A long text should go on over new pages")
        let tooLong = Array(repeating: "一", count: WhiteboardDocument.maxTextLines + 1).joined(separator: "\n")
        try expect(!document.addText(tooLong, color: ink, width: 4), "A text that is cut off should be reported")
    }

    private static func testBreakTimerSteps() throws {
        try expect(BreakTimerLayout.stepped(270, minutes: -1) == 240, "Down from 4:30 should be 4:00")
        try expect(BreakTimerLayout.stepped(270, minutes: 1) == 300, "Up from 4:30 should be 5:00")
        try expect(BreakTimerLayout.stepped(240, minutes: -1) == 180, "Down from 4:00 should be 3:00")
        try expect(BreakTimerLayout.stepped(20, minutes: -1) == 0 && BreakTimerLayout.stepped(-5, minutes: 1) == 60,
                   "The break timer should stop at zero and start again from there")
    }

    private static func testCountdownLength() throws {
        try expect(CountdownLength.seconds(from: "8") == 480 && CountdownLength.seconds(from: " 2:30 ") == 150
            && CountdownLength.seconds(from: "2：30") == 150 && CountdownLength.seconds(from: "1.5") == 90,
            "Countdown lengths should be read as minutes or minutes:seconds")
        for text in ["", "0", "abc", "2:75", "-3", "1:2:3", "999"] {
            try expect(CountdownLength.seconds(from: text) == nil, "\"\(text)\" is no countdown length")
        }
        try expect(CountdownLength.text(150) == "2:30", "Unexpected countdown text")
    }

    /// No shortcut may appear under a developer's name in Settings.
    private static func testShortcutNames() throws {
        let previous = L10n.forcedLanguage
        L10n.forcedLanguage = "zh-Hant"
        defer { L10n.forcedLanguage = previous }
        try expect(TestCenter.describe(.toggleCountdown) == "課堂倒數" && TestCenter.describe(.toggleHideOverlays) == "隱藏所有畫面提示"
            && TestCenter.describe(.togglePauseRecording) == "暫停錄影", "Shortcut names should be localized")
    }

    private static func testToolbarTools() throws {
        for tool in ToolbarTool.allCases {
            try expect(NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil) != nil,
                       "\(tool.rawValue) needs an existing SF Symbol, got \(tool.symbol)")
        }
        for symbol in ["goforward.60", "pause.circle.fill", "play.circle.fill", "stop.circle.fill", "text.quote",
                       "tray.and.arrow.down", "clock.arrow.circlepath", "arrow.uturn.backward.circle"] {
            try expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "Missing SF Symbol \(symbol)")
        }
    }

    private static func picture(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SelfTestError.failure("No drawing context")
        }
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw SelfTestError.failure("No picture") }
        return image
    }

    /// A notice is one or two lines high, never a tall column.
    private static func testNoticeSize() throws {
        func size(_ message: String?, _ action: String?) -> NSSize {
            GlassToast.size(of: GlassToastContent(symbol: "checkmark", title: "錄影已儲存", message: message, tint: .green,
                                                  actionTitle: action))
        }
        let short = size(nil, nil), long = size("到目前為止的內容都有保留，請檢查磁碟空間與螢幕連線。", nil)
        try expect(short.height < 90 && short.width < 300, "A short notice stays small, not \(short)")
        try expect(size("課堂.mp4", "顯示").height < 100, "A notice with a button stays low")
        try expect(long.height > short.height && long.height < 130, "A long message takes a second line, not \(long)")
        GlassToast.shared.show(symbol: "checkmark", title: "錄影已儲存", message: "課堂.mp4", action: GlassToast.Action(title: "顯示") {})
        let window = NSApplication.shared.windows.first { $0.contentView is FirstClickHostingView<GlassToastView> }
        window?.layoutIfNeeded()
        GlassToast.shared.hide()
        try expect(window.map { $0.frame.height < 100 } == true, "Its window is no larger, not \(String(describing: window?.frame))")
    }

    /// macOS asks for Screen Recording once; later a notice has to say it.
    private static func testMissingPermissionIsExplained() throws {
        let service = ScreenPermissionStub()
        var notices = 0
        func press() -> Bool { ScreenRecordingPrompt.ensureGranted(service) { _ in notices += 1 } }
        try expect(!press() && service.requests == 1 && notices == 0, "The first time only macOS asks")
        try expect(!press() && service.requests == 2 && notices == 1, "Later a notice says what is missing")
        service.granted = true
        try expect(press() && service.requests == 2 && notices == 1, "Nothing to say once it is allowed")
    }
}

private final class ScreenPermissionStub: PermissionService {
    var granted = false
    var requests = 0

    func currentState() -> PermissionState { PermissionState(screenCapture: PermissionStatus(isGranted: granted)) }
    var hasRequestedScreenCapture: Bool { requests > 0 }
    func requestScreenCaptureAccess() -> Bool {
        requests += 1
        return granted
    }
    func openSystemSettings() {}
    func microphoneStatus() -> MicrophonePermission { .notDetermined }
    func requestMicrophoneAccess(completion: (@MainActor @Sendable () -> Void)?) {}
    func openMicrophoneSettings() {}
    func speechRecognitionStatus() -> SpeechRecognitionPermission { .notDetermined }
    func requestSpeechRecognitionAccess(completion: (@MainActor @Sendable () -> Void)?) {}
    func openSpeechRecognitionSettings() {}
    func cameraStatus() -> MicrophonePermission { .notDetermined }
    func requestCameraAccess(completion: (@MainActor @Sendable () -> Void)?) {}
    func openCameraSettings() {}
}
#endif
