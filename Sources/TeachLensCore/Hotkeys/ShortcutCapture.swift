/// While the teacher records a new shortcut, TeachLens's own shortcuts are
/// paused, so the pressed keys are recorded instead of triggering their action
/// (issue #22). Only one shortcut is recorded at a time.
@MainActor
enum ShortcutCapture {
    /// Pauses (true) or resumes (false) the global shortcuts.
    static var onChange: ((Bool) -> Void)?
    private static var cancel: (() -> Void)?

    static var isActive: Bool { cancel != nil }

    /// `cancel` ends this recording when another one starts, or when the
    /// Settings window closes or goes to the back.
    static func begin(cancel: @escaping () -> Void) {
        let previous = self.cancel
        self.cancel = nil
        previous?()
        self.cancel = cancel
        onChange?(true)
    }

    static func end() {
        guard cancel != nil else { return }
        cancel = nil
        onChange?(false)
    }

    /// Paused shortcuts must never outlive the recording: the app would look broken.
    static func stop() {
        let current = cancel
        current?()
        end()
    }
}
