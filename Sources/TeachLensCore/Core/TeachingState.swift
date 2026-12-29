import Foundation

/// Posted when a teaching feature goes on or off (keystrokes, spotlight,
/// captions, whiteboard, course mode), so the toolbar's status dots change
/// right away without checking over and over.
enum TeachingState {
    static let didChange = Notification.Name("TeachLensTeachingStateDidChange")

    @MainActor static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
