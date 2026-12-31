import AVFoundation
import AppKit

/// The picture: drag it anywhere on the screen.
private final class DraggableWebcamView: NSView {
    /// The point grabbed within the window at mouse-down (bottom-left origin).
    private var grabOffset: CGSize = .zero
    private var moved = false
    let preview: AVCaptureVideoPreviewLayer
    var onDrag: ((CGPoint) -> Void)?
    var onDrop: (() -> Void)?

    init(preview: AVCaptureVideoPreviewLayer) {
        self.preview = preview
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(preview)
        toolTip = L10n.t("Drag to move your picture", "拖曳可移動頭像")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    // Another app is in front during class: the first press already drags.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        let location = event.locationInWindow
        grabOffset = CGSize(width: location.x, height: location.y)
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        moved = true
        onDrag?(WebcamOverlayController.draggedWindowOrigin(mouseOnScreen: NSEvent.mouseLocation, grabOffset: grabOffset))
    }

    override func mouseUp(with event: NSEvent) {
        if moved { onDrop?() }
        moved = false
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

/// Shows the teacher's picture for as long as it is switched on, also outside
/// recordings. Its window can be captured, so it is part of a recording.
@MainActor
final class WebcamOverlayController {
    /// Corner placement options (matching the settings order).
    enum Position: Int {
        case topLeft, topRight, bottomLeft, bottomRight, center
        /// Where the teacher dragged it.
        case dragged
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
    /// Its camera, place, size or shape was changed in Settings.
    static let didRestyle = Notification.Name("TeachLensPictureDidRestyle")
    /// The teacher dragged it to another place.
    static let didMove = Notification.Name("TeachLensPictureDidMove")
    private static let centerKey = "webcamCenter"

    private let permissionService: PermissionService
    /// Counts starts and stops: a start that waited too long notices it.
    private var attempt = 0
    private var window: NSPanel?
    private var content: DraggableWebcamView?
    /// The camera chosen in Settings when this one was opened ("" is the default).
    private var chosenCamera: String?
    private var camera: AVCaptureDevice?
    /// While recording, the picture stays within the recorded area.
    private var recordedArea: CGRect?
    private var fillsArea = false
    private var session: AVCaptureSession?
    private var frameOutput: WebcamFrameOutput?
    private let readinessQueue = DispatchQueue(label: "com.teachlens.webcam.readiness")

    /// Hidden along with the other overlays; the camera stays open.
    var isHidden = false { didSet { if isHidden != oldValue { applyVisibility() } } }
    /// Lets the mouse through while the teacher draws or selects an area.
    var letsClicksThrough = false { didSet { applyClicks() } }
    var isShowing: Bool { window != nil }

    init(permissionService: PermissionService) {
        self.permissionService = permissionService
    }

    func isUsing(_ device: AVCaptureDevice) -> Bool { camera?.uniqueID == device.uniqueID }

    /// Shows the picture, or moves the one on screen into place. `area` is the
    /// recorded area, or nil outside a recording. False when no camera can be shown.
    @discardableResult
    func show(settings: AppSettings, recordedArea area: CGRect?) async -> Bool {
        // Without a camera there is nothing to ask permission for.
        guard settings.webcamEnabled, VideoDevices.camera(forID: settings.webcamDeviceID) != nil else {
            stop()
            return false
        }
        if window != nil, chosenCamera == settings.webcamDeviceID {
            layout(settings: settings, recordedArea: area)
            return true
        }
        stop()
        let attempt = attempt
        if permissionService.cameraStatus() == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                permissionService.requestCameraAccess {
                    continuation.resume()
                }
            }
            // Meanwhile it was switched off, or a recording took over.
            guard attempt == self.attempt else { return true }
        }
        guard permissionService.cameraStatus() == .granted,
              let camera = VideoDevices.camera(forID: settings.webcamDeviceID) else { return false }

        let session = AVCaptureSession()
        session.sessionPreset = .high
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return false }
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

        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Keep the webcam fixed above TeachLens's zoom, which leaves this window
        // out of its own capture so there is no zoomed copy.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.sharingType = .readOnly
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        let contentView = DraggableWebcamView(preview: previewLayer)
        contentView.onDrag = { [weak self] in self?.drag(to: $0) }
        contentView.onDrop = { [weak self] in self?.drop() }
        window.contentView = contentView

        self.window = window
        self.content = contentView
        self.session = session
        self.frameOutput = frameOutput
        self.camera = camera
        self.chosenCamera = settings.webcamDeviceID
        layout(settings: settings, recordedArea: area)
        applyVisibility()

        // Opening a camera takes up to a second; the rest of the app goes on.
        nonisolated(unsafe) let opening = session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            readinessQueue.async {
                opening.startRunning()
                continuation.resume()
            }
        }
        guard self.session === session else {
            session.stopRunning()
            return true
        }
        guard session.isRunning else {
            stop()
            return false
        }

        if canWaitForFirstFrame {
            let receivedFrame = await frameOutput.waitForFirstFrame(timeoutNanoseconds: 2_000_000_000)
            // Only the first frame was needed; the preview draws the rest.
            readinessOutput.connection(with: .video)?.isEnabled = false
            if receivedFrame {
                await settlePreview(window: window, contentView: contentView)
            }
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
        content = nil
        camera = nil
        chosenCamera = nil
        recordedArea = nil
    }

    // MARK: Place and look

    private func layout(settings: AppSettings, recordedArea: CGRect?) {
        guard let window, let content, let camera else { return }
        self.recordedArea = recordedArea
        let position = Position(rawValue: settings.webcamPosition) ?? .bottomLeft
        let shape = Shape(rawValue: settings.webcamShape) ?? .circle
        var size = Size(rawValue: settings.webcamSize) ?? .small
        // Outside a recording it must not cover the whole screen.
        if size == .fullScreen, recordedArea == nil { size = .xLarge }
        fillsArea = size == .fullScreen
        let center = position == .dragged ? Self.savedCenter : nil
        let area = recordedArea ?? Self.screenFrame(at: center ?? NSEvent.mouseLocation)
        let frame = Self.overlayFrame(area: area, position: position, size: size, shape: shape,
                                      cameraAspectRatio: Self.aspectRatio(for: camera), center: center)
        window.setFrame(frame, display: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.preview.frame = CGRect(origin: .zero, size: frame.size)
        applyShape(shape, to: content.preview, size: size, bounds: content.preview.bounds)
        CATransaction.commit()
        window.invalidateCursorRects(for: content)
        applyClicks()
    }

    private func applyVisibility() {
        if isHidden { window?.orderOut(nil) } else { window?.orderFrontRegardless() }
    }

    private func applyClicks() {
        window?.ignoresMouseEvents = letsClicksThrough || fillsArea
    }

    private func drag(to origin: CGPoint) {
        guard let window else { return }
        let bounds = recordedArea ?? Self.screenFrame(at: NSEvent.mouseLocation)
        window.setFrameOrigin(Self.kept(CGRect(origin: origin, size: window.frame.size), in: bounds).origin)
    }

    private func drop() {
        guard let window else { return }
        UserDefaults.standard.set(["x": Double(window.frame.midX), "y": Double(window.frame.midY)], forKey: Self.centerKey)
        NotificationCenter.default.post(name: Self.didMove, object: nil)
    }

    private static var savedCenter: CGPoint? {
        guard let saved = UserDefaults.standard.dictionary(forKey: centerKey),
              let x = saved["x"] as? Double, let y = saved["y"] as? Double else { return nil }
        let center = CGPoint(x: x, y: y)
        // Its display may be gone.
        return NSScreen.screens.contains { $0.frame.contains(center) } ? center : nil
    }

    private static func screenFrame(at point: CGPoint) -> CGRect {
        (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main)?.frame ?? .zero
    }

    /// `frame` moved the shortest way that brings all of it inside `bounds`.
    static func kept(_ frame: CGRect, in bounds: CGRect) -> CGRect {
        var frame = frame
        frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(frame.minY, bounds.maxY - frame.height))
        return frame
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
        } else {
            layer.borderWidth = 0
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

    static func overlayFrame(area: CGRect, position: Position, size: Size, shape: Shape, cameraAspectRatio: CGFloat,
                             center: CGPoint? = nil) -> CGRect {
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

        if let center, area.contains(center) {
            return kept(CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height), in: area)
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
        case .bottomLeft, .dragged:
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
