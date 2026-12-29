import AppKit
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Draws a blue capture border around the panorama region. It lives in a click-through, non-shareable window so it never
/// appears in the captured frames. Blue keeps it distinct from the orange
/// screen-recording border.
@MainActor
private final class PanoramaBorderView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lineWidth: CGFloat = 4
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        context.setStrokeColor(NSColor.systemBlue.cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(rect)
    }
}

@MainActor
private final class PanoramaHUDModel: ObservableObject {
    @Published var text = ""
    /// 0 to 1 while the pictures are being joined, otherwise nil.
    @Published var progress: Double?
    var cancel: () -> Void = {}
}

/// Says what to do while scrolling, then shows how far the joining is.
private struct PanoramaHUDView: View {
    @ObservedObject var model: PanoramaHUDModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.1x2")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.blue)
            Text(model.text)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .monospacedDigit()
            if let progress = model.progress {
                ProgressView(value: progress)
                    .frame(width: 120)
                Button(L10n.t("Cancel", "取消")) { model.cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .teachLensButtons()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fixedSize()
        .chromeSurface(Capsule())
        .padding(14)
    }
}

/// Captures a scrolling panorama of a selected region, mirroring TeachLens's
/// panorama feature (Windows Ctrl+8 / Ctrl+Shift+8).
///
/// Flow: select a region, then repeatedly snapshot it while the user scrolls
/// the underlying content. Near-duplicate frames are discarded. Pressing the
/// panorama hotkey again stops capture; the frames are stitched together
/// (`PanoramaStitcher`) and copied to the clipboard or saved to a PNG file.
@MainActor
final class PanoramaController {
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore

    private(set) var isCapturing = false
    private var stopRequested = false
    /// Set when the user presses Escape during the scrolling capture so the run
    /// is discarded (matches Windows ZoomIt, where Escape cancels panorama).
    private var captureCancelled = false
    /// Event monitors that watch for Escape while capturing, so the user can
    /// cancel even while another app is frontmost (they scroll it).
    private var escapeGlobalMonitor: Any?
    private var escapeLocalMonitor: Any?
    /// True from the moment a panorama is initiated (region selection) until it
    /// finishes, so a second trigger can't stack a new selection.
    private var isActive = false
    private var onStateChange: ((Bool) -> Void)?
    /// Called right before the Save dialog is shown so any obscuring overlay can
    /// be dismissed first.
    var onWillShowSaveDialog: (() -> Void)?

    private var borderWindow: NSWindow?
    private var hudPanel: NSPanel?
    private let hud = PanoramaHUDModel()
    private var stitchTask: Task<PanoramaStitcher.Frame?, Never>?
    private var stitchCancelled = false
    private var captureDisplay: DisplayDescriptor?

    /// Upper bound on captured frames to keep stitching tractable.
    private let maxFrames = 400
    /// Memory budget for accumulated frames (~1.2 GB of RGBA pixels). Capture
    /// stops when exceeded so the stitch doesn't exhaust memory and stall.
    private let maxFrameBytes = 1_200_000_000

    init(
        displayManager: DisplayManager,
        permissionService: PermissionService,
        settingsStore: SettingsStore
    ) {
        self.displayManager = displayManager
        self.permissionService = permissionService
        self.settingsStore = settingsStore
    }

    /// Toggles panorama capture. The first call selects a region and begins
    /// capturing; a second call stops and produces the panorama. `save` chooses
    /// between saving to a file and copying to the clipboard.
    func toggle(save: Bool, onStateChange: @escaping (Bool) -> Void) {
        if isCapturing {
            stopRequested = true
            return
        }
        if isActive {
            // A region selection is already on screen; ignore re-triggers.
            return
        }
        isActive = true
        self.onStateChange = onStateChange
        start(save: save)
    }

    private func start(save: Bool) {
        guard ScreenRecordingPrompt.ensureGranted(permissionService) else {
            isActive = false
            return
        }
        guard let display = displayManager.activeDisplay() else {
            NSSound.beep()
            isActive = false
            return
        }

        selectRegion(on: display) { [weak self] rect in
            guard let self else { return }
            guard let rect else {
                self.isActive = false
                return
            }
            self.beginCapture(display: display, region: rect, save: save)
        }
    }

    // MARK: - Region selection

    private func selectRegion(on display: DisplayDescriptor, completion: @escaping (CGRect?) -> Void) {
        Task { @MainActor in
            guard let image = await self.captureStill(of: display) else {
                Self.report(L10n.t("The panorama couldn’t start", "無法開始長截圖"), ok: false)
                completion(nil)
                return
            }
            let frame = CapturedFrame(
                image: image,
                display: display,
                pixelSize: CGSize(width: image.width, height: image.height),
                timestamp: Date()
            )
            let window = SnipWindow(
                contentRect: display.frame,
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
                frame: CGRect(origin: .zero, size: display.frame.size),
                image: frame.image,
                borderColor: .systemBlue
            )
            var holder: NSWindow? = window
            var cursorLease: CrosshairCursorLease?
            view.onComplete = { rect in
                if let holder { EscapeKey.shared.uncover(holder) }
                holder?.orderOut(nil)
                holder = nil
                cursorLease?.invalidate()
                cursorLease = nil
                // The page beneath has to be scrolled next.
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
        }
    }

    // MARK: - Capture loop

    private func beginCapture(display: DisplayDescriptor, region: CGRect, save: Bool) {
        captureDisplay = display
        showBorder(display: display, region: region)
        isCapturing = true
        stopRequested = false
        captureCancelled = false
        installEscapeMonitor()
        onStateChange?(true)

        Task { @MainActor in
            // Always release the capture state, even on an early return or
            // error, so a stuck panorama can never wedge the hotkey.
            defer {
                isCapturing = false
                isActive = false
                hideOverlays()
            }

            guard let (filter, configuration) = await makeRegionCapture(display: display, region: region) else {
                onStateChange?(false)
                Self.report(L10n.t("The panorama couldn’t start", "無法開始長截圖"), ok: false)
                return
            }

            var frames: [PanoramaStitcher.Frame] = []
            let frameBytes = configuration.width * configuration.height * 4
            var totalBytes = 0

            @MainActor func appendFrameIfNew(_ frame: PanoramaStitcher.Frame) async {
                if let last = frames.last {
                    if PanoramaStitcher.isNearDuplicate(last, frame) { return }
                    if frames.count >= 2 {
                        let first = frames[frames.count - 2]
                        let redundant = await Task.detached(priority: .userInitiated) {
                            PanoramaStitcher.isRedundant(last, between: first, and: frame)
                        }.value
                        if redundant {
                            frames[frames.count - 1] = frame
                            return
                        }
                    }
                }
                frames.append(frame)
                totalBytes += frameBytes
                showHUD(captureText(frameCount: frames.count))
            }

            while !stopRequested && frames.count < maxFrames && totalBytes + frameBytes <= maxFrameBytes {
                let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                if let image, let frame = Self.makeFrame(from: image) {
                    await appendFrameIfNew(frame)
                }
                // Match Windows' ~16 ms cadence; duplicate filtering and memory
                // caps keep the retained frame set bounded.
                try? await Task.sleep(nanoseconds: 16_000_000)
            }

            // Escape cancels the whole panorama (Windows behaviour): discard the
            // captured frames instead of stitching them.
            if captureCancelled {
                isCapturing = false
                onStateChange?(false)
                Self.report(L10n.t("Panorama cancelled", "已取消長截圖"), ok: false)
                return
            }

            if stopRequested && frames.count < maxFrames && totalBytes + frameBytes <= maxFrameBytes {
                let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                if let image, let frame = Self.makeFrame(from: image) {
                    await appendFrameIfNew(frame)
                }
            }

            // Capture finished: drop the live border and report the capture as
            // stopped.
            isCapturing = false
            borderWindow?.orderOut(nil)
            borderWindow = nil
            onStateChange?(false)

            #if DEBUG
            Self.dumpFramesIfRequested(frames)
            #endif

            await finishCapture(frames: frames, save: save)
        }
    }

    #if DEBUG
    private static func dumpFramesIfRequested(_ frames: [PanoramaStitcher.Frame]) {
        guard let dir = ProcessInfo.processInfo.environment["TEACHLENS_PANORAMA_DUMP"], !frames.isEmpty else { return }
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        for (i, f) in frames.enumerated() {
            var data = Data()
            var header = "\(f.width) \(f.height)\n"
            data.append(header.data(using: .utf8)!)
            data.append(contentsOf: f.pixels)
            try? data.write(to: base.appendingPathComponent(String(format: "frame_%04d.bin", i)))
            header.removeAll()
        }
        NSLog("TeachLens: dumped \(frames.count) panorama frames to \(dir)")
    }
    #endif

    private func captureText(frameCount: Int) -> String {
        let shortcut = settingsStore.load()
        let keys = HotkeyConflicts.displayString(keyCode: shortcut.panoramaHotKeyCode, modifiers: shortcut.panoramaHotKeyModifiers)
        return L10n.t("Scroll slowly, then press \(keys) to finish, Esc to cancel · \(frameCount)",
                      "請慢慢捲動，完成後按 \(keys)，Esc 取消 · \(frameCount) 張")
    }

    private static func report(_ title: String, ok: Bool) {
        GlassToast.shared.show(symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                               title: title, tint: ok ? .green : .orange)
    }

    private func finishCapture(frames: [PanoramaStitcher.Frame], save: Bool) async {
        guard !frames.isEmpty else {
            Self.report(L10n.t("Nothing was captured", "沒有擷取到畫面"), ok: false)
            return
        }

        // Joining can take a while on long captures, so show how far it is.
        stitchCancelled = false
        showHUD(L10n.t("Joining the pictures…", "正在接合長截圖…"), progress: 0)

        // Stitch off the main actor; it is CPU-heavy and AppKit-free. The
        // progress closure is `@Sendable` and hops back to the main actor to
        // drive the progress bar.
        let onProgress: @Sendable (Int) -> Void = { [weak self] percent in
            Task { @MainActor in self?.updateStitchProgress(percent) }
        }
        let task = Task.detached(priority: .userInitiated) {
            PanoramaStitcher.stitch(frames: frames, progress: onProgress) {
                Task.isCancelled
            }
        }
        stitchTask = task
        let stitched = await task.value
        stitchTask = nil
        let wasCancelled = stitchCancelled

        hideHUD()

        if wasCancelled {
            Self.report(L10n.t("Panorama cancelled", "已取消長截圖"), ok: false)
            return
        }
        guard let stitched, let cgImage = Self.makeCGImage(from: stitched) else {
            Self.report(L10n.t("The pictures couldn’t be joined. Try scrolling more slowly.",
                               "無法接合，請放慢捲動速度再試一次"), ok: false)
            return
        }

        let scale = captureDisplay?.scaleFactor ?? 1
        if save {
            CaptureResults.shared.save(cgImage, scale: scale) { dialog in
                self.onWillShowSaveDialog?()
                dialog()
            }
        } else {
            CaptureResults.shared.copy(cgImage, scale: scale)
        }
    }

    // MARK: - ScreenCaptureKit

    /// The display to choose the region on, at native pixel resolution.
    private func captureStill(of display: DisplayDescriptor) async -> CGImage? {
        guard let (filter, configuration) = await makeRegionCapture(
            display: display, region: CGRect(origin: .zero, size: display.frame.size)) else { return nil }
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// Builds the reusable content filter and configuration for the capture
    /// loop once, so each frame grab doesn't re-query shareable content.
    private func makeRegionCapture(display: DisplayDescriptor, region: CGRect) async -> (SCContentFilter, SCStreamConfiguration)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            return nil
        }
        let filter = CaptureFilter.withoutOverlays(content, display: scDisplay)
        let configuration = SCStreamConfiguration()
        let scale = display.scaleFactor
        configuration.sourceRect = region
        configuration.width = Int(region.width * scale)
        configuration.height = Int(region.height * scale)
        configuration.showsCursor = false
        return (filter, configuration)
    }

    // MARK: - Border + banner overlay

    private func showBorder(display: DisplayDescriptor, region: CGRect) {
        let window = NSWindow(
            contentRect: display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        TeacherWindows.register(window)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false

        // SnipSelectionView reports the region in view points (top-left origin);
        // the border container is flipped to match.
        window.contentView = makeBorderContainer(displaySize: display.frame.size, region: region)
        window.orderFrontRegardless()
        borderWindow = window

        showHUD(captureText(frameCount: 0))
    }

    private func makeBorderContainer(displaySize: CGSize, region: CGRect) -> NSView {
        // A flipped container so the blue border lines up with the top-left
        // origin rectangle reported by the selection view.
        final class FlippedContainer: NSView { override var isFlipped: Bool { true } }
        let container = FlippedContainer(frame: CGRect(origin: .zero, size: displaySize))
        let border = PanoramaBorderView(frame: region)
        container.addSubview(border)
        return container
    }

    /// Shows or updates the notice near the top of the captured display.
    private func showHUD(_ text: String, progress: Double? = nil) {
        guard let display = captureDisplay else { return }
        hud.text = text
        hud.progress = progress
        hud.cancel = { [weak self] in self?.cancelStitching() }
        let panel = hudPanel ?? makeHUDPanel()
        hudPanel = panel
        // Clicks go through to the page being scrolled, except on Cancel.
        panel.ignoresMouseEvents = progress == nil
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 360, height: 60)
        panel.setFrame(CGRect(x: display.frame.midX - size.width / 2, y: display.frame.maxY - size.height - 48,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    private func hideHUD() {
        hudPanel?.orderOut(nil)
        hudPanel = nil
    }

    private func makeHUDPanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 60),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        TeacherWindows.register(panel)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = FirstClickHostingView(rootView: PanoramaHUDView(model: hud))
        return panel
    }

    private func cancelStitching() {
        stitchCancelled = true
        stitchTask?.cancel()
    }

    private func updateStitchProgress(_ percent: Int) {
        guard hud.progress != nil else { return }
        hud.progress = Double(max(0, min(100, percent))) / 100
    }

    private func hideOverlays() {
        removeEscapeMonitor()
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hideHUD()
        stitchTask?.cancel()
        stitchTask = nil
    }

    /// Requests cancellation of an in-progress scrolling capture (Escape).
    private func cancelCapture() {
        if stitchTask != nil {
            cancelStitching()
            return
        }
        guard Self.shouldCancelOnEscape(isCapturing: isCapturing, alreadyCancelled: captureCancelled) else { return }
        captureCancelled = true
        stopRequested = true
    }

    /// Decides whether an Escape press should cancel the panorama. Escape only
    /// cancels while actively capturing and ignores repeats once cancelled.
    static func shouldCancelOnEscape(isCapturing: Bool, alreadyCancelled: Bool) -> Bool {
        isCapturing && !alreadyCancelled
    }

    /// Watches for Escape during capture. A global monitor handles the common
    /// case where the user is scrolling another (frontmost) app; a local
    /// monitor covers the case where TeachLens itself is frontmost.
    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in self?.cancelCapture() }
        }
        escapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            Task { @MainActor in self?.cancelCapture() }
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let monitor = escapeGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeGlobalMonitor = nil
        }
        if let monitor = escapeLocalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeLocalMonitor = nil
        }
    }

    // MARK: - CGImage <-> Frame

    /// Convert a captured CGImage into a top-down RGBA frame for stitching.
    static func makeFrame(from image: CGImage) -> PanoramaStitcher.Frame? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let success = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            // Draw without flipping: a freshly created bitmap context already
            // stores row 0 as the top of the image (matching CGImage's top-down
            // memory layout and `makeCGImage`'s interpretation). Adding a flip
            // here would store the buffer bottom-up, producing an upside-down,
            // reverse-ordered panorama.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return nil }
        return PanoramaStitcher.Frame(width: width, height: height, pixels: pixels)
    }

    /// Build a CGImage from a top-down RGBA panorama frame.
    static func makeCGImage(from frame: PanoramaStitcher.Frame) -> CGImage? {
        guard frame.width > 0, frame.height > 0 else { return nil }
        let data = Data(frame.pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: frame.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
