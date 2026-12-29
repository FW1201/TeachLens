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
    func captureDisplay(_ display: DisplayDescriptor, showing content: CaptureContent) async throws -> CapturedFrame
}

extension ScreenCaptureService {
    func captureDisplay(_ display: DisplayDescriptor) async throws -> CapturedFrame {
        try await captureDisplay(display, showing: .drawing)
    }
}

/// How much of TeachLens is in a still. The toolbar, notices, key pills,
/// captions and the spotlight are only ever in `everything`.
enum CaptureContent: Int, Comparable {
    /// Only what lies beneath TeachLens.
    case clean
    /// Also the drawing on the live screen, which stays when zooming in.
    case drawing
    /// Also what students read: the class countdown and a QR code.
    case screenshot
    case everything

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    private static let prefix = "TeachLensCapture"

    /// Marks a window as part of this content and of everything above it.
    @MainActor func mark(_ window: NSWindow) {
        window.identifier = NSUserInterfaceItemIdentifier(Self.prefix + String(rawValue))
    }

    @MainActor func includes(_ window: NSWindow) -> Bool {
        guard let name = window.identifier?.rawValue, name.hasPrefix(Self.prefix),
              let marked = Int(name.dropFirst(Self.prefix.count)) else { return false }
        return marked <= rawValue
    }
}

/// Decides which TeachLens windows a capture contains.
@MainActor
enum CaptureFilter {
    /// The screen without TeachLens on it, for stills and as the source of a
    /// zoom. Ordinary windows (the whiteboard, Settings) stay. Leaving the
    /// whole app out is safer than naming windows: since macOS 15 a window's
    /// `sharingType = .none` no longer hides it from ScreenCaptureKit.
    static func withoutOverlays(_ content: SCShareableContent, display: SCDisplay,
                                showing kept: CaptureContent = .clean) -> SCContentFilter {
        let stays = { (window: NSWindow) in isOrdinary(window) || kept.includes(window) }
        guard let own = content.applications.first(where: { $0.processID == getpid() }) else {
            return SCContentFilter(display: display, excludingWindows: ownWindows(in: content) { !stays($0) })
        }
        return SCContentFilter(display: display, excludingApplications: [own],
                               exceptingWindows: ownWindows(in: content, where: stays))
    }

    /// The screen as students should see it, for recordings and mirroring:
    /// everything but the windows meant for the teacher, including those that
    /// are hidden right now. `content` comes from `everyWindow()`.
    static func withoutTeacherWindows(_ content: SCShareableContent, display: SCDisplay) -> SCContentFilter {
        let ids = TeacherWindows.numbers
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
    }

    static func everyWindow() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    private static func isOrdinary(_ window: NSWindow) -> Bool {
        window.level.rawValue <= NSWindow.Level.floating.rawValue && window.sharingType != .none
    }

    private static func ownWindows(in content: SCShareableContent, where matches: (NSWindow) -> Bool) -> [SCWindow] {
        let ids = Set(NSApp.windows.filter { $0.isVisible && matches($0) }.compactMap { CGWindowID(exactly: $0.windowNumber) })
        return content.windows.filter { ids.contains($0.windowID) }
    }
}

/// Windows meant for the teacher only: the toolbar, notices, the capture card.
/// Older macOS versions hide them from every capture by themselves. Newer ones
/// may not, so TeachLens also leaves them out of its own recordings and mirror.
@MainActor
enum TeacherWindows {
    static let didAppear = Notification.Name("TeachLensTeacherWindowDidAppear")

    static func register(_ window: NSWindow) {
        window.sharingType = .none
        NotificationCenter.default.post(name: didAppear, object: nil)
    }

    static var numbers: Set<CGWindowID> {
        Set(NSApp.windows.filter { $0.sharingType == .none }.compactMap { CGWindowID(exactly: $0.windowNumber) })
    }
}

/// Leaves teacher windows made during a capture out of it as well.
@MainActor
final class TeacherWindowFilter {
    private let stream: SCStream
    private let displayID: CGDirectDisplayID
    private var observer: NSObjectProtocol?
    private var update: Task<Void, Never>?

    init(stream: SCStream, displayID: CGDirectDisplayID) {
        self.stream = stream
        self.displayID = displayID
        observer = NotificationCenter.default.addObserver(
            forName: TeacherWindows.didAppear, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        update?.cancel()
    }

    private func refresh() {
        update?.cancel()
        update = Task { @MainActor [stream, displayID] in
            // ScreenCaptureKit takes a moment to know about a new window.
            var applied: Set<CGWindowID>?
            for _ in 0..<10 {
                guard let content = try? await CaptureFilter.everyWindow(), !Task.isCancelled,
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let wanted = TeacherWindows.numbers
                let known = wanted.intersection(content.windows.map(\.windowID))
                if known != applied {
                    try? await stream.updateContentFilter(CaptureFilter.withoutTeacherWindows(content, display: display))
                    applied = known
                }
                if known == wanted { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }
}

/// Hears when macOS ends a capture by itself: a display was unplugged, the
/// permission was withdrawn, or the teacher stopped sharing in the menu bar.
/// SCStream doesn't keep its delegate, so whoever owns the stream must.
final class StreamStopObserver: NSObject, SCStreamDelegate, Sendable {
    private let onStop: @MainActor @Sendable (_ byUser: Bool) -> Void

    init(onStop: @escaping @MainActor @Sendable (_ byUser: Bool) -> Void) {
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let byUser = (error as? SCStreamError)?.code == .userStopped
        Task { @MainActor [onStop] in onStop(byUser) }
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
    func captureDisplay(_ display: DisplayDescriptor, showing content: CaptureContent) async throws -> CapturedFrame {
        let image = try await captureImage(display, showing: content)
        return CapturedFrame(
            image: image,
            display: display,
            pixelSize: CGSize(width: image.width, height: image.height),
            timestamp: Date()
        )
    }

    private func captureImage(_ display: DisplayDescriptor, showing kept: CaptureContent) async throws -> CGImage {
        let content = kept == .everything
            ? try await CaptureFilter.everyWindow()
            : try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let captureDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            throw ScreenCaptureError.displayNotFound
        }
        let filter = kept == .everything
            ? CaptureFilter.withoutTeacherWindows(content, display: captureDisplay)
            : CaptureFilter.withoutOverlays(content, display: captureDisplay, showing: kept)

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
