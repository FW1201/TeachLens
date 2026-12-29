import AppKit
import Carbon.HIToolbox

/// Lets Esc close something that must not take the keyboard from the app
/// beneath: the open toolbar, or the laser pointer on the live screen. Esc is
/// only taken while one of them is up, and needs no permission.
@MainActor
final class EscapeKey {
    static let shared = EscapeKey()
    nonisolated static let signature: OSType = "ZITE".utf8.reduce(0) { ($0 << 8) + OSType($1) }

    /// Who wants Esc. The last one to ask gets it.
    struct Waiting {
        private var owners: [(id: ObjectIdentifier, action: () -> Void)] = []
        var isEmpty: Bool { owners.isEmpty }

        mutating func add(_ owner: AnyObject, _ action: @escaping () -> Void) {
            remove(owner)
            owners.append((ObjectIdentifier(owner), action))
        }
        mutating func remove(_ owner: AnyObject) {
            owners.removeAll { $0.id == ObjectIdentifier(owner) }
        }
        func callLast() { owners.last?.action() }
    }

    /// Windows over the whole screen, and how Esc closes them.
    private var covers: [(window: NSWindow, action: () -> Void)] = []
    private var watching = false

    /// Keeps Esc working for a window that covers the screen. Should the
    /// keyboard go to another app meanwhile (⌘Tab, an app that comes forward),
    /// the teacher would otherwise be stuck behind it: the picture hides that
    /// app, the menu bar and the toolbar.
    func cover(_ window: NSWindow, _ action: @escaping () -> Void) {
        covers.removeAll { $0.window === window }
        covers.append((window, action))
        guard !watching else { return }
        watching = true
        for (name, away) in [(NSApplication.didResignActiveNotification, true), (NSApplication.didBecomeActiveNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { EscapeKey.shared.keyboardMoved(away: away) }
            }
        }
    }

    func uncover(_ window: NSWindow) {
        covers.removeAll { $0.window === window }
        release(window)
    }

    private func keyboardMoved(away: Bool) {
        for cover in covers {
            if away, Self.isStuck(clicksPassThrough: cover.window.ignoresMouseEvents, screens: NSScreen.screens.count) {
                take(for: cover.window, cover.action)
            } else {
                release(cover.window)
            }
        }
    }

    /// Live zoom lets clicks and keys through to the app beneath, and on a
    /// second screen the teacher may be working in an app that needs Esc.
    nonisolated static func isStuck(clicksPassThrough: Bool, screens: Int) -> Bool {
        !clicksPassThrough && screens < 2
    }

    private var waiting = Waiting()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func take(for owner: AnyObject, _ action: @escaping () -> Void) {
        waiting.add(owner, action)
        guard hotKey == nil else { return }
        installHandler()
        RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: Self.signature, id: 1),
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    func release(_ owner: AnyObject) {
        waiting.remove(owner)
        guard waiting.isEmpty, let hotKey else { return }
        UnregisterEventHotKey(hotKey)
        self.hotKey = nil
    }

    private func installHandler() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == EscapeKey.signature else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in EscapeKey.shared.waiting.callLast() }
            return noErr
        }, 1, &pressed, nil, &handler)
    }
}
