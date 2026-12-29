import CoreMedia
import CoreVideo
@preconcurrency import ScreenCaptureKit

/// One captured frame, still in graphics memory. The capture stream never
/// writes to a buffer again while someone holds it, so it is safe to hand from
/// the capture queue to the main actor.
struct LiveFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// Streams a live, continuously updating image of a display via ScreenCaptureKit.
///
/// macOS has no public third-party magnification API equivalent to Windows'
/// `magnification.dll`, so live zoom is implemented by capturing the screen with
/// `SCStream` and magnifying each delivered frame in the overlay. The session
/// excludes TeachLens's own process so the magnified overlay is never captured
/// back into itself.
final class LiveCaptureSession: NSObject, SCStreamOutput, @unchecked Sendable {
    private var stream: SCStream?
    private let streamStop: StreamStopObserver
    private let sampleQueue = DispatchQueue(label: "com.teachlens.livecapture")
    private let frameHandler: @MainActor (LiveFrame) -> Void

    /// - Parameters:
    ///   - onStop: invoked when macOS ends the capture by itself.
    ///   - frameHandler: invoked on the main actor with each new frame.
    init(onStop: @escaping @MainActor @Sendable () -> Void, frameHandler: @escaping @MainActor (LiveFrame) -> Void) {
        streamStop = StreamStopObserver { _ in onStop() }
        self.frameHandler = frameHandler
        super.init()
    }

    @MainActor
    func start(display: DisplayDescriptor, overlayWindowNumber: Int) async throws {
        // The overlay must be left out, or it would be magnified into itself
        // without end. It was put on screen a moment ago, so wait until
        // ScreenCaptureKit knows about it.
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        for _ in 0..<20 where !Self.lists(overlayWindowNumber, content) {
            try await Task.sleep(nanoseconds: 50_000_000)
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        guard Self.lists(overlayWindowNumber, content),
              let captureDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            throw ScreenCaptureError.displayNotFound
        }
        let filter = CaptureFilter.withoutOverlays(content, display: captureDisplay)

        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.frame.width * display.scaleFactor)
        configuration.height = Int(display.frame.height * display.scaleFactor)
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // The overlay holds on to the frame it shows, so leave some to capture into.
        configuration.queueDepth = 5
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: streamStop)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    private static func lists(_ windowNumber: Int, _ content: SCShareableContent) -> Bool {
        content.windows.contains { Int($0.windowID) == windowNumber }
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    // MARK: - SCStreamOutput

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }

        let frame = LiveFrame(pixelBuffer: pixelBuffer)
        let handler = frameHandler
        Task { @MainActor in
            handler(frame)
        }
    }
}
