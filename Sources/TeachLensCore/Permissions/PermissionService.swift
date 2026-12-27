import AppKit
import AVFoundation
import Speech

struct PermissionStatus: Equatable {
    var isGranted: Bool
}

/// Tri-state microphone permission, matching the system's authorization states.
enum MicrophonePermission: Equatable {
    case granted
    case denied
    case notDetermined
}

/// Tri-state Speech Recognition permission, matching the system authorization
/// states exposed by `SFSpeechRecognizer`.
enum SpeechRecognitionPermission: Equatable {
    case granted
    case denied
    case notDetermined
}

struct PermissionState: Equatable {
    var screenCapture: PermissionStatus
}

protocol PermissionService {
    func currentState() -> PermissionState
    /// Whether TeachLens has asked before; macOS shows its question only once.
    var hasRequestedScreenCapture: Bool { get }
    func requestScreenCaptureAccess() -> Bool
    func openSystemSettings()
    func microphoneStatus() -> MicrophonePermission
    func requestMicrophoneAccess(completion: (@MainActor @Sendable () -> Void)?)
    func openMicrophoneSettings()
    func speechRecognitionStatus() -> SpeechRecognitionPermission
    func requestSpeechRecognitionAccess(completion: (@MainActor @Sendable () -> Void)?)
    func openSpeechRecognitionSettings()
    func cameraStatus() -> MicrophonePermission
    func requestCameraAccess(completion: (@MainActor @Sendable () -> Void)?)
    func openCameraSettings()
}

final class SystemPermissionService: PermissionService {
    func currentState() -> PermissionState {
        PermissionState(
            screenCapture: PermissionStatus(isGranted: CGPreflightScreenCaptureAccess())
        )
    }

    private static let requestedKey = "screenCaptureRequested"

    var hasRequestedScreenCapture: Bool { UserDefaults.standard.bool(forKey: Self.requestedKey) }

    func requestScreenCaptureAccess() -> Bool {
        UserDefaults.standard.set(true, forKey: Self.requestedKey)
        return CGRequestScreenCaptureAccess()
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    func microphoneStatus() -> MicrophonePermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            return .notDetermined
        default:
            return .denied
        }
    }

    func requestMicrophoneAccess(completion: (@MainActor @Sendable () -> Void)? = nil) {
        // Safe because the executable embeds an NSMicrophoneUsageDescription.
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    func speechRecognitionStatus() -> SpeechRecognitionPermission {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return .granted
        case .notDetermined:
            return .notDetermined
        default:
            return .denied
        }
    }

    func requestSpeechRecognitionAccess(completion: (@MainActor @Sendable () -> Void)? = nil) {
        SFSpeechRecognizer.requestAuthorization { _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    func openSpeechRecognitionSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") else { return }
        NSWorkspace.shared.open(url)
    }

    func cameraStatus() -> MicrophonePermission {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .granted
        case .notDetermined:
            return .notDetermined
        default:
            return .denied
        }
    }

    func requestCameraAccess(completion: (@MainActor @Sendable () -> Void)? = nil) {
        // Safe because the executable embeds an NSCameraUsageDescription.
        AVCaptureDevice.requestAccess(for: .video) { _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    func openCameraSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Shared gate for the required Screen Recording permission. The first time,
/// macOS asks by itself. It never asks again, so from then on a notice says why
/// nothing happened.
@MainActor
enum ScreenRecordingPrompt {
    /// Returns true if Screen Recording is granted. Otherwise it asks macOS to
    /// request/register the permission and returns false.
    @discardableResult
    static func ensureGranted(_ service: PermissionService,
                              explain: @MainActor (PermissionService) -> Void = ScreenRecordingPrompt.explain) -> Bool {
        if service.currentState().screenCapture.isGranted { return true }
        let askedBefore = service.hasRequestedScreenCapture
        _ = service.requestScreenCaptureAccess()
        if askedBefore { explain(service) }
        return false
    }

    static func explain(_ service: PermissionService) {
        GlassToast.shared.show(
            symbol: "exclamationmark.triangle.fill",
            title: L10n.t("Allow Screen Recording first", "請先允許「螢幕錄製」"),
            message: L10n.t("Turn on TeachLens in System Settings, then reopen it.",
                            "在系統設定開啟 TeachLens，再重新打開。"),
            tint: .orange,
            action: GlassToast.Action(title: L10n.t("Open Settings", "打開設定")) { service.openSystemSettings() },
            duration: 8)
    }
}
