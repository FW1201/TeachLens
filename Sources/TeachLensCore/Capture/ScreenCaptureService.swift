import AppKit
@preconcurrency import ScreenCaptureKit

struct CapturedFrame {
    var image: CGImage
    var display: DisplayDescriptor
    var pixelSize: CGSize
    var timestamp: Date
}

@MainActor
protocol ScreenCaptureService {
    /// A still of the display. TeachLens's own hints and controls (key pills,
    /// captions, spotlight, toolbar) are left out unless `overlays` is true.
    func captureDisplay(_ display: DisplayDescriptor, overlays: Bool) async throws -> CapturedFrame
}

extension ScreenCaptureService {
    func captureDisplay(_ display: DisplayDescriptor) async throws -> CapturedFrame {
        try await captureDisplay(display, overlays: false)
    }
}

/// Decides which TeachLens windows a capture contains.
@MainActor
enum CaptureFilter {
    /// The screen without TeachLens on it, for stills and as the source of a
    /// zoom. Ordinary windows (the whiteboard, Settings) stay. Leaving the
    /// whole app out is safer than naming windows: since macOS 15 a window's
    /// `sharingType = .none` no longer hides it from ScreenCaptureKit.
    static func withoutOverlays(_ content: SCShareableContent, display: SCDisplay) -> SCContentFilter {
        guard let own = content.applications.first(where: { $0.processID == getpid() }) else {
            return SCContentFilter(display: display, excludingWindows: ownWindows(in: content) { !isOrdinary($0) })
        }
        return SCContentFilter(display: display, excludingApplications: [own],
                               exceptingWindows: ownWindows(in: content, where: isOrdinary))
    }

    /// The screen as students should see it, for recordings and mirroring:
    /// everything but the windows meant for the teacher.
    static func withoutTeacherWindows(_ content: SCShareableContent, display: SCDisplay) -> SCContentFilter {
        SCContentFilter(display: display, excludingWindows: ownWindows(in: content) { $0.sharingType == .none })
    }

    private static func isOrdinary(_ window: NSWindow) -> Bool {
        window.level.rawValue <= NSWindow.Level.floating.rawValue && window.sharingType != .none
    }

    private static func ownWindows(in content: SCShareableContent, where matches: (NSWindow) -> Bool) -> [SCWindow] {
        let ids = Set(NSApp.windows.filter { $0.isVisible && matches($0) }.compactMap { CGWindowID(exactly: $0.windowNumber) })
        return content.windows.filter { ids.contains($0.windowID) }
    }
}

enum ScreenCaptureError: LocalizedError {
    case displayNotFound
    case imageCreationFailed
    case recordingFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            L10n.t("The screen could not be captured.", "無法擷取這個螢幕。")
        case .imageCreationFailed:
            L10n.t("The screen image could not be made.", "無法產生螢幕畫面。")
        case .recordingFailed:
            L10n.t("The recording could not be saved.", "錄影無法儲存。")
        }
    }
}

@MainActor
final class ScreenCaptureKitCaptureService: ScreenCaptureService {
    private let displayManager: DisplayManager

    init(displayManager: DisplayManager) {
        self.displayManager = displayManager
    }

    func captureDisplay(_ display: DisplayDescriptor, overlays: Bool) async throws -> CapturedFrame {
        let image = try await captureImage(display, overlays: overlays)
        return CapturedFrame(
            image: image,
            display: display,
            pixelSize: CGSize(width: image.width, height: image.height),
            timestamp: Date()
        )
    }

    private func captureImage(_ display: DisplayDescriptor, overlays: Bool) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let captureDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            throw ScreenCaptureError.displayNotFound
        }
        let filter = overlays
            ? CaptureFilter.withoutTeacherWindows(content, display: captureDisplay)
            : CaptureFilter.withoutOverlays(content, display: captureDisplay)

        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.frame.width * display.scaleFactor)
        configuration.height = Int(display.frame.height * display.scaleFactor)
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? ScreenCaptureError.imageCreationFailed)
                }
            }
        }
    }
}