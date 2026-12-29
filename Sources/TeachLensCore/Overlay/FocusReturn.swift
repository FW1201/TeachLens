import AppKit

/// Gives the keyboard back to the app the teacher was in.
///
/// Zooming, drawing, screenshots and dialogs need TeachLens to be the active
/// app. When they close, macOS leaves it active, so the next key (often the one
/// for the next slide) would go nowhere until the teacher clicks the slides.
@MainActor
enum FocusReturn {
    private static var before: NSRunningApplication?
    /// Counts up whenever TeachLens needs the keyboard, so that a pending
    /// return never takes it from what opened meanwhile.
    private static var turn = 0
    private static var observer: NSObjectProtocol?

    /// Activates TeachLens for something temporary. Pair it with `giveBack`.
    static func takeFocus() {
        turn += 1
        watch()
        if !NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            before = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Activates TeachLens for a window the teacher goes on working in.
    static func keepFocus() {
        turn += 1
        before = nil
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Waits for the current event, because closing one thing may open another.
    static func giveBack() {
        let asked = turn
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let app = before, !app.isTerminated,
                      isDue(asked: asked, now: turn, isActive: NSApp.isActive, inDialog: NSApp.modalWindow != nil) else { return }
                NSApp.yieldActivation(to: app)
                app.activate(from: .current)
            }
        }
    }

    /// Not when something opened since, nor when the teacher is already elsewhere.
    nonisolated static func isDue(asked: Int, now: Int, isActive: Bool, inDialog: Bool) -> Bool {
        asked == now && isActive && !inDialog
    }

    private static func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { before = nil }
        }
    }
}
