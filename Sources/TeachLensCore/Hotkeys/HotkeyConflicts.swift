import AppKit
import Carbon.HIToolbox

/// Every global shortcut TeachLens has, with what it does, including the Shift
/// and Option variants derived from a base shortcut. HotkeyService registers
/// exactly this list, and a new shortcut is checked against it.
enum HotkeyConflicts {
    struct Shortcut: Equatable {
        var name: String
        var keyCode: Int
        var modifiers: UInt
        var command: AppCommand
    }

    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    static func normalized(_ modifiers: UInt) -> UInt {
        NSEvent.ModifierFlags(rawValue: modifiers).intersection(relevantModifiers).rawValue
    }

    static func registeredShortcuts(app: AppSettings) -> [Shortcut] {
        let shift = NSEvent.ModifierFlags.shift.rawValue
        let option = NSEvent.ModifierFlags.option.rawValue
        var list: [Shortcut] = []
        func add(_ name: String, _ keyCode: Int, _ modifiers: UInt, _ command: AppCommand) {
            // A key code of 0 turns a shortcut off.
            guard keyCode != 0 else { return }
            list.append(Shortcut(name: name, keyCode: keyCode, modifiers: modifiers, command: command))
        }
        add("Static Zoom", app.hotKeyCode, app.hotKeyModifiers, .activateStaticZoom)
        add("Draw", app.drawHotKeyCode, app.drawHotKeyModifiers, .activateDrawWithoutZoom)
        add("Live Zoom", app.liveHotKeyCode, app.liveHotKeyModifiers, .activateLiveZoom)
        add("Break Timer", app.breakHotKeyCode, app.breakHotKeyModifiers, .toggleBreakTimer)
        add("Snip", app.snipHotKeyCode, app.snipHotKeyModifiers, .snipRegion(save: false))
        add("Snip to File", app.snipHotKeyCode, app.snipHotKeyModifiers ^ shift, .snipRegion(save: true))
        add("OCR Snip", app.snipOcrHotKeyCode, app.snipOcrHotKeyModifiers, .snipOcr)
        add("Record Screen", app.recordHotKeyCode, app.recordHotKeyModifiers, .toggleRecording(region: false))
        add("Record Region", app.recordHotKeyCode, app.recordHotKeyModifiers ^ shift, .toggleRecording(region: true))
        add("Panorama", app.panoramaHotKeyCode, app.panoramaHotKeyModifiers, .startPanorama(save: false))
        add("Panorama to File", app.panoramaHotKeyCode, app.panoramaHotKeyModifiers ^ shift, .startPanorama(save: true))
        add("DemoMirror", app.demoMirrorHotKeyCode, app.demoMirrorHotKeyModifiers, .toggleDemoMirror(scope: .screen))
        add("DemoMirror Region", app.demoMirrorHotKeyCode, app.demoMirrorHotKeyModifiers ^ shift, .toggleDemoMirror(scope: .region))
        add("DemoMirror Window", app.demoMirrorHotKeyCode, app.demoMirrorHotKeyModifiers ^ option, .toggleDemoMirror(scope: .window))
        #if !TEACHLENS_APP_STORE
        add("DemoType", app.demoTypeHotKeyCode, app.demoTypeHotKeyModifiers, .startDemoType)
        add("DemoType Reset", app.demoTypeHotKeyCode, app.demoTypeHotKeyModifiers ^ shift, .resetDemoType)
        #endif
        let keystrokes = KeystrokeSettingsStore().load()
        add("Show Keystrokes", keystrokes.toggleKeyCode, keystrokes.toggleModifiers, .toggleKeystrokes)
        let spotlight = SpotlightSettingsStore().load()
        add("Spotlight", spotlight.toggleKeyCode, spotlight.toggleModifiers, .toggleSpotlight)
        let captions = CaptionSettingsStore().load()
        add("Live Captions", captions.toggleKeyCode, captions.toggleModifiers, .toggleCaptions)
        add("Whiteboard", app.whiteboardHotKeyCode, app.whiteboardHotKeyModifiers, .toggleWhiteboard)
        add("Class Countdown", app.countdownHotKeyCode, app.countdownHotKeyModifiers, .toggleCountdown)
        add("Hide Overlays", app.hideOverlaysHotKeyCode, app.hideOverlaysHotKeyModifiers, .toggleHideOverlays)
        add("Live Drawing", app.liveInkHotKeyCode, app.liveInkHotKeyModifiers, .toggleLiveInk)
        add("Pause Recording", app.pauseRecordHotKeyCode, app.pauseRecordHotKeyModifiers, .togglePauseRecording)
        add("Class", app.classSessionHotKeyCode, app.classSessionHotKeyModifiers, .toggleClass)
        return list
    }

    /// Shortcuts macOS itself reacts to right now, such as "Switch to Desktop 1".
    /// macOS keeps the key press for itself, so TeachLens never sees it.
    static func takenByMacOS(_ shortcuts: [Shortcut]) -> [Shortcut] {
        var copied: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&copied) == noErr,
              let system = copied?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let taken = system.filter { ($0[kHISymbolicHotKeyEnabled as String] as? Bool) == true }
            .compactMap { info -> (code: Int, modifiers: UInt32)? in
                guard let code = info[kHISymbolicHotKeyCode as String] as? Int,
                      let modifiers = info[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
                return (code, UInt32(truncatingIfNeeded: modifiers))
            }
        return shortcuts.filter { shortcut in
            taken.contains { $0.code == shortcut.keyCode && $0.modifiers == carbonModifiers(shortcut.modifiers) }
        }
    }

    static func carbonModifiers(_ modifiers: UInt) -> UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return carbon
    }

    /// The name of the existing shortcut that `keyCode` + `modifiers` would
    /// collide with, or nil when it is free.
    static func conflict(keyCode: Int, modifiers: UInt, app: AppSettings, ignoring own: String? = nil) -> String? {
        guard keyCode != 0 else { return nil }
        let wanted = normalized(modifiers)
        return registeredShortcuts(app: app).first {
            $0.name != own && $0.keyCode == keyCode && normalized($0.modifiers) == wanted
        }?.name
    }

    /// A readable form such as "⌃0".
    static func displayString(keyCode: Int, modifiers: UInt) -> String {
        guard keyCode != 0 else { return L10n.t("Off", "關閉") }
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        if let name = KeyCodeMap.name(for: keyCode) {
            let display = KeyDisplayMap.display(for: name)
            text += display.glyph ?? display.label.uppercased()
        } else {
            text += "#\(keyCode)"
        }
        return text
    }
}
