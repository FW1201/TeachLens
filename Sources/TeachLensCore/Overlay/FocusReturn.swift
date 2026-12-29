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

    /// Clicking the menu bar icon makes macOS activate the app behind, also when
    /// the whiteboard or Settings is in front, and that window would drop behind
    /// the slides. This brings it back while the menu is open.
    static func watchMenus() {
        guard menuObservers.isEmpty else { return }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    lastWindow = NSApp.mainWindow
                    lostAt = ProcessInfo.processInfo.systemUptime
                }
            },
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    guard !NSApp.isActive, let window = lastWindow, window.isVisible,
                          isLostToMenu(lostAt: lostAt, now: ProcessInfo.processInfo.systemUptime) else { return }
                    // The main queue waits while a menu is open; common modes don't.
                    RunLoop.main.perform(inModes: [.common]) {
                        MainActor.assumeIsolated {
                            NSApp.activate(ignoringOtherApps: true)
                            window.makeKeyAndOrderFront(nil)
                        }
                    }
                }
            },
        ]
    }

    private static var menuObservers: [NSObjectProtocol] = []
    private static weak var lastWindow: NSWindow?
    private static var lostAt: TimeInterval = 0

    /// The menu follows the click by about 0.05 seconds. Anything longer means
    /// the teacher had gone to another app before.
    nonisolated static func isLostToMenu(lostAt: TimeInterval, now: TimeInterval) -> Bool {
        (0..<0.3).contains(now - lostAt)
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
