import AppKit
import Carbon.HIToolbox

/// Registers TeachLens's global shortcuts (`HotkeyConflicts.registeredShortcuts`)
/// and turns a press into its command.
@MainActor
final class HotkeyService {
    private let settingsStore: SettingsStore
    private let commandHandler: (AppCommand) -> Void
    /// What each registered shortcut does, by the id macOS reports.
    private var commands: [UInt32: AppCommand] = [:]
    private var registered: [EventHotKeyRef] = []
    private var navigation: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var problemTask: Task<Void, Never>?

    nonisolated private static let signature: OSType = "ZITM".utf8.reduce(0) { ($0 << 8) + OSType($1) }
    private static let zoomInID: UInt32 = 1001
    private static let zoomOutID: UInt32 = 1002
    /// The shortcuts already reported as unavailable, so the notice appears
    /// once and not at every launch.
    private static let reportedKey = "hotkeyProblemsReported"

    init(settingsStore: SettingsStore, commandHandler: @escaping (AppCommand) -> Void) {
        self.settingsStore = settingsStore
        self.commandHandler = commandHandler
    }

    func start() {
        installEventHandlerIfNeeded()
        registerHotKeys()
    }

    /// Re-registers the global hotkeys from the latest saved settings. Call this
    /// after the user changes a shortcut in the settings dialog.
    func reloadHotkey() {
        registerHotKeys()
    }

    func stop() {
        unregister(&registered)
        commands = commands.filter { navigationIDs.contains($0.key) }
        endLiveZoomNavigation()
        problemTask?.cancel()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        eventHandlerRef = nil
    }

    private var navigationIDs: Set<UInt32> { [Self.zoomInID, Self.zoomOutID] }

    /// Registers Option+Up / Option+Down as global hotkeys for the duration of
    /// live zoom so they zoom in and out. They are registered globally (rather
    /// than handled by the overlay) so they fire even though the overlay is the
    /// key window. Option+arrows is used instead of Control+arrows because macOS
    /// reserves Control+Up/Down for Mission Control / App Exposé and will not
    /// yield them to a registered hotkey.
    func beginLiveZoomNavigation() {
        installEventHandlerIfNeeded()
        endLiveZoomNavigation()
        for (key, id, command) in [(kVK_UpArrow, Self.zoomInID, AppCommand.zoomIn),
                                   (kVK_DownArrow, Self.zoomOutID, .zoomOutOrExit)] {
            guard let ref = register(keyCode: key, carbonModifiers: UInt32(optionKey), id: id) else { continue }
            navigation.append(ref)
            commands[id] = command
        }
    }

    func endLiveZoomNavigation() {
        unregister(&navigation)
        for id in navigationIDs { commands[id] = nil }
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return noErr }

                var hotKeyID = EventHotKeyID()
                let parameterStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard parameterStatus == noErr else { return parameterStatus }
                guard hotKeyID.signature == HotkeyService.signature else { return OSStatus(eventNotHandledErr) }

                let id = hotKeyID.id
                let service = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    guard let command = service.commands[id] else { return }
                    service.commandHandler(command)
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )
    }

    private func registerHotKeys() {
        unregister(&registered)
        commands = commands.filter { navigationIDs.contains($0.key) }
        let shortcuts = HotkeyConflicts.registeredShortcuts(app: settingsStore.load())
        var failed: [HotkeyConflicts.Shortcut] = []
        for (index, shortcut) in shortcuts.enumerated() {
            let id = UInt32(index + 1)
            guard let ref = register(keyCode: shortcut.keyCode,
                                     carbonModifiers: HotkeyConflicts.carbonModifiers(shortcut.modifiers), id: id) else {
                failed.append(shortcut)
                continue
            }
            registered.append(ref)
            commands[id] = shortcut.command
        }
        reportProblems(failed + HotkeyConflicts.takenByMacOS(shortcuts))
    }

    /// Nil when macOS refuses, for example because the combination is taken.
    private func register(keyCode: Int, carbonModifiers: UInt32, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        return status == noErr ? ref : nil
    }

    private func unregister(_ refs: inout [EventHotKeyRef]) {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
    }

    /// A shortcut that silently does nothing looks like a broken app, so name
    /// the ones that can't work.
    private func reportProblems(_ shortcuts: [HotkeyConflicts.Shortcut]) {
        let texts = shortcuts.map {
            "\(ShortcutCard.title(for: $0.name)) \(HotkeyConflicts.displayString(keyCode: $0.keyCode, modifiers: $0.modifiers))"
        }
        let summary = texts.sorted().joined(separator: "|")
        guard summary != UserDefaults.standard.string(forKey: Self.reportedKey) ?? "" else { return }
        problemTask?.cancel()
        // Wait until launching or typing a new shortcut is over.
        problemTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            UserDefaults.standard.set(summary, forKey: Self.reportedKey)
            guard !texts.isEmpty else { return }
            GlassToast.shared.show(
                symbol: "keyboard.badge.ellipsis",
                title: L10n.t("Some shortcuts are taken by macOS", "有快捷鍵被 macOS 占用"),
                message: texts.prefix(4).joined(separator: L10n.t(", ", "、"))
                    + L10n.t(". Change them in Settings.", "。請到設定換一組。"),
                tint: .orange, duration: 8)
        }
    }
}
