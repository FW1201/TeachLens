import AVFoundation
import AppKit

/// The webcam overlay's content view. It lets the user click and drag the
/// picture-in-picture to reposition it (matching Windows ZoomIt), moving the
/// hosting window.
private final class DraggableWebcamView: NSView {
    /// The point grabbed within the window at mouse-down (bottom-left origin).
    private var grabOffset: CGSize = .zero

    override func mouseDown(with event: NSEvent) {
        let location = event.locationInWindow
        grabOffset = CGSize(width: location.x, height: location.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let origin = WebcamOverlayController.draggedWindowOrigin(
            mouseOnScreen: NSEvent.mouseLocation,
            grabOffset: grabOffset
        )
        window.setFrameOrigin(origin)
    }
}

private final class WebcamFrameOutput: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReady = false

    func waitForFirstFrame(timeoutNanoseconds: UInt64) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await self.waitForFirstFrame()
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return false
            }
            let receivedFrame = await group.next() ?? false
            group.cancelAll()
            resolve()
            return receivedFrame
        }
    }

    private func waitForFirstFrame() async {
        await withCheckedContinuation { continuation in
            var resumeNow = false
            lock.lock()
            if isReady {
                resumeNow = true
            } else {
                self.continuation = continuation
            }
            lock.unlock()

            if resumeNow {
                continuation.resume()
            }
        }
    }

    private func resolve() {
        let continuation: CheckedContinuation<Void, Never>?
        lock.lock()
        if isReady {
            continuation = nil
        } else {
            isReady = true
            continuation = self.continuation
            self.continuation = nil
        }
        lock.unlock()
        continuation?.resume()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, sampleBuffer.imageBuffer != nil else { return }
        resolve()
    }
}

/// Shows the webcam as a picture-in-picture overlay during recording. The
/// overlay is a normal (capturable) window so it appears in the recording, and
/// is click-through so it never blocks interaction.
@MainActor
final class WebcamOverlayController {
    /// Corner placement options (matching the settings order).
    enum Position: Int {
        case topLeft, topRight, bottomLeft, bottomRight, center
    }

    /// Size presets (matching the settings order).
    enum Size: Int {
        case small, medium, large, xLarge, fullScreen

        /// Width of the overlay as a percentage of the recorded area.
        var widthFraction: CGFloat? {
            switch self {
            case .small: return 0.15
            case .medium: return 0.25
            case .large: return 0.33
            case .xLarge: return 0.50
            case .fullScreen: return nil
            }
        }
    }

    /// Border shape options (matching the settings order).
    enum Shape: Int {
        case rectangle, roundedRectangle, roundedSquare, circle

        var isSquare: Bool { self == .roundedSquare || self == .circle }
    }

    /// The teacher switched the picture on or off.
    static let didSwitch = Notification.Name("TeachLensPictureDidSwitch")

    private let permissionService: PermissionService
    /// Counts starts and stops: a start that waited too long notices it.
    private var attempt = 0
    private var window: NSWindow?
    private var session: AVCaptureSession?
    private var frameOutput: WebcamFrameOutput?
    private let readinessQueue = DispatchQueue(label: "com.teachlens.webcam.readiness")

    init(permissionService: PermissionService) {
        self.permissionService = permissionService
    }

    /// Starts the webcam overlay positioned within `area` (the recorded region,
    /// or the full display) if it's enabled and the camera is authorized. Safe
    /// to call when disabled (it does nothing).
    /// Returns this start's number, or nil when no picture is shown.
    @discardableResult
    func start(settings: AppSettings, area: CGRect) async -> Int? {
        stop()
        let attempt = attempt
        // Without a camera there is nothing to ask permission for.
        guard settings.webcamEnabled, VideoDevices.camera(forID: settings.webcamDeviceID) != nil else { return nil }

        // Request camera access in-flow if it hasn't been decided yet, so
        // enabling the webcam works the first time a recording starts without a
        // separate trip to settings. If the user denies (or previously denied),
        // the overlay is skipped silently.
        if permissionService.cameraStatus() == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                permissionService.requestCameraAccess {
                    continuation.resume()
                }
            }
        }

        guard attempt == self.attempt, permissionService.cameraStatus() == .granted,
              let camera = VideoDevices.camera(forID: settings.webcamDeviceID) else { return nil }

        let position = Position(rawValue: settings.webcamPosition) ?? .bottomLeft
        let size = Size(rawValue: settings.webcamSize) ?? .small
        let shape = Shape(rawValue: settings.webcamShape) ?? .circle

        let session = AVCaptureSession()
        session.sessionPreset = .high
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return nil }
        session.addInput(input)

        let frameOutput = WebcamFrameOutput()
        let readinessOutput = AVCaptureVideoDataOutput()
        readinessOutput.alwaysDiscardsLateVideoFrames = true
        readinessOutput.setSampleBufferDelegate(frameOutput, queue: readinessQueue)
        let canWaitForFirstFrame = session.canAddOutput(readinessOutput)
        if canWaitForFirstFrame {
            session.addOutput(readinessOutput)
        }

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill

        // As the class would see the teacher: writing held up stays readable.
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }

        let frame = Self.overlayFrame(
            area: area,
            position: position,
            size: size,
            shape: shape,
            cameraAspectRatio: Self.aspectRatio(for: camera)
        )

        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        // Keep the webcam fixed above TeachLens's zoom, which leaves this window
        // out of its own capture so there is no zoomed copy.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .clear
        window.isOpaque = false
        // Allow click-and-drag repositioning of the picture-in-picture, like
        // Windows ZoomIt.
        window.ignoresMouseEvents = false
        window.hasShadow = false
        window.sharingType = .readOnly
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false

        let contentView = DraggableWebcamView(frame: CGRect(origin: .zero, size: frame.size))
        contentView.wantsLayer = true
        previewLayer.frame = contentView.bounds
        applyShape(shape, to: previewLayer, size: size, bounds: contentView.bounds)
        contentView.layer?.addSublayer(previewLayer)
        window.contentView = contentView

        window.orderFrontRegardless()
        self.window = window
        self.session = session
        self.frameOutput = frameOutput

        // Opening a camera takes up to a second; the rest of the app goes on.
        nonisolated(unsafe) let opening = session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            readinessQueue.async {
                opening.startRunning()
                continuation.resume()
            }
        }
        guard attempt == self.attempt else {
            session.stopRunning()
            return nil
        }

        if canWaitForFirstFrame {
            let receivedFrame = await frameOutput.waitForFirstFrame(timeoutNanoseconds: 2_000_000_000)
            // Only the first frame was needed; the preview draws the rest.
            readinessOutput.connection(with: .video)?.isEnabled = false
            if receivedFrame {
                await settlePreview(window: window, contentView: contentView)
            }
        }
        return attempt == self.attempt ? attempt : nil
    }

    /// Shows the picture for a few seconds, outside a recording. False when
    /// there is no camera to show.
    func preview(settings: AppSettings, area: CGRect) async -> Bool {
        guard let attempt = await start(settings: settings, area: area) else { return false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            // A recording that began meanwhile keeps its picture.
            if let self, self.attempt == attempt { self.stop() }
        }
        return true
    }

    func stop() {
        attempt += 1
        session?.stopRunning()
        session = nil
        frameOutput = nil
        window?.orderOut(nil)
        window = nil
    }

    /// Computes the overlay window's new bottom-left screen origin while
    /// dragging, keeping the point the user grabbed under the cursor.
    static func draggedWindowOrigin(mouseOnScreen: CGPoint, grabOffset: CGSize) -> CGPoint {
        CGPoint(x: mouseOnScreen.x - grabOffset.width, y: mouseOnScreen.y - grabOffset.height)
    }

    private func applyShape(_ shape: Shape, to layer: CALayer, size: Size, bounds: CGRect) {
        layer.masksToBounds = true
        layer.cornerRadius = cornerRadius(for: shape, size: size, bounds: bounds)
        if shape == .circle, size != .fullScreen {
            // A white frame keeps the face apart from whatever lies behind it.
            layer.borderColor = CGColor(gray: 1, alpha: 1)
            layer.borderWidth = max(3, bounds.width * 0.016)
        }
    }

    private func cornerRadius(for shape: Shape, size: Size, bounds: CGRect) -> CGFloat {
        guard size != .fullScreen else { return 0 }
        switch shape {
        case .rectangle: return 0
        case .roundedRectangle, .roundedSquare: return min(bounds.width, bounds.height) * 0.12
        case .circle: return min(bounds.width, bounds.height) / 2
        }
    }

    private func settlePreview(window: NSWindow, contentView: NSView) async {
        contentView.displayIfNeeded()
        window.displayIfNeeded()
        await Task.yield()
        contentView.displayIfNeeded()
        window.displayIfNeeded()
        try? await Task.sleep(nanoseconds: 250_000_000)
    }

    private static func aspectRatio(for camera: AVCaptureDevice) -> CGFloat {
        let dimensions = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        guard dimensions.width > 0, dimensions.height > 0 else { return 16.0 / 9.0 }
        return CGFloat(dimensions.width) / CGFloat(dimensions.height)
    }

    static func overlayFrame(area: CGRect, position: Position, size: Size, shape: Shape, cameraAspectRatio: CGFloat) -> CGRect {
        guard let widthFraction = size.widthFraction else {
            return area // full screen fills the recorded area
        }
        // A circle needs more air around it than a box in the corner.
        let margin: CGFloat = shape == .circle ? 20 : 8
        var width = area.width * widthFraction
        var height = shape.isSquare ? width : width / max(cameraAspectRatio, 0.01)
        // Clamp to fit within the recorded area (minus margins) for small regions.
        let maxWidth = max(1, area.width - 2 * margin)
        let maxHeight = max(1, area.height - 2 * margin)
        if width > maxWidth || height > maxHeight {
            let scale = min(maxWidth / width, maxHeight / height, 1)
            width *= scale
            height *= scale
        }

        let x: CGFloat
        let y: CGFloat
        switch position {
        case .topLeft:
            x = area.minX + margin
            y = area.maxY - margin - height
        case .topRight:
            x = area.maxX - margin - width
            y = area.maxY - margin - height
        case .bottomLeft:
            x = area.minX + margin
            y = area.minY + margin
        case .bottomRight:
            x = area.maxX - margin - width
            y = area.minY + margin
        case .center:
            x = area.midX - width / 2
            y = area.midY - height / 2
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
