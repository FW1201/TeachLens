import AppKit
import SwiftUI

/// Quits TeachLens and opens it again. macOS gives Screen Recording, Input
/// Monitoring and Accessibility only to an app that starts after they were allowed.
@MainActor
enum Relaunch {
    private static var requested = false

    /// Only the packaged app can be opened again, and the App Store sandbox
    /// doesn't let an app start another program.
    static var isAvailable: Bool {
        #if TEACHLENS_APP_STORE
        return false
        #else
        return Bundle.main.bundleURL.pathExtension == "app"
        #endif
    }

    /// Quits as usual, with the usual questions about a class or a recording.
    static func request() {
        requested = true
        NSApplication.shared.terminate(nil)
        // Still here: the teacher chose to stay.
        requested = false
    }

    /// Called at the very end of quitting.
    static func openAgainIfRequested() {
        guard requested, isAvailable else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? process.run()
    }

    /// Waits up to ten seconds for this process to end, then opens the app.
    nonisolated static let script = """
    n=0
    while /bin/kill -0 "$1" 2>/dev/null && [ $n -lt 50 ]; do /bin/sleep 0.2; n=$((n+1)); done
    exec /usr/bin/open "$2"
    """
}

/// "Reopen TeachLens", next to the permissions that need it.
struct RelaunchButton: View {
    var body: some View {
        if Relaunch.isAvailable {
            Button { Relaunch.request() } label: {
                Label(L10n.t("Reopen TeachLens", "重新打開 TeachLens"), systemImage: "arrow.clockwise")
            }
        }
    }
}
