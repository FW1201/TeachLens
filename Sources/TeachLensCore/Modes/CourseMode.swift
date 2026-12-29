import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A named combination of TeachLens features for one teaching situation.
struct CourseMode: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var symbol: String = "rectangle.on.rectangle"
    var keystrokes = true
    var keystrokeFilter: KeystrokeFilter = .modifiers
    var keystrokeHistory = false
    var keystrokeScale: Double = 1
    var spotlight = false
    var cursorHighlight = false
    var captions = false
    var startBreakTimer = false
    /// The students' system: Windows shows Ctrl + C in the keystroke pill.
    /// Nil leaves the current choice alone.
    var studentPlatform: KeystrokePlatform?
    /// Where the keystroke pill sits for this mode; nil keeps the current spot.
    var keystrokePosition: KeystrokePosition?
    /// Shows or hides the Graphical Mode toolbar; nil leaves it as it is.
    var showToolbar: Bool?

    static let builtInIDs: Set<String> = ["lecture", "coding", "focus", "break"]

    var isBuiltIn: Bool { Self.builtInIDs.contains(id) }

    static var builtIns: [CourseMode] {
        [
            CourseMode(id: "lecture", name: L10n.t("Lecture", "講解"), symbol: "person.wave.2",
                       keystrokes: true, keystrokeFilter: .modifiers, cursorHighlight: true, captions: true,
                       showToolbar: true),
            CourseMode(id: "coding", name: L10n.t("Coding Demo", "程式示範"), symbol: "chevron.left.forwardslash.chevron.right",
                       keystrokes: true, keystrokeFilter: .none, keystrokeHistory: true, keystrokeScale: 1.25,
                       cursorHighlight: true, showToolbar: true),
            CourseMode(id: "focus", name: L10n.t("Focus", "重點強調"), symbol: "light.max",
                       keystrokes: false, spotlight: true),
            CourseMode(id: "break", name: L10n.t("Break", "休息"), symbol: "cup.and.saucer",
                       keystrokes: false, startBreakTimer: true),
        ]
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, keystrokes, keystrokeFilter, keystrokeHistory, keystrokeScale
        case spotlight, cursorHighlight, captions, startBreakTimer
        case studentPlatform, keystrokePosition, showToolbar
    }

    init(id: String, name: String, symbol: String = "rectangle.on.rectangle", keystrokes: Bool = true,
         keystrokeFilter: KeystrokeFilter = .modifiers, keystrokeHistory: Bool = false, keystrokeScale: Double = 1,
         spotlight: Bool = false, cursorHighlight: Bool = false, captions: Bool = false, startBreakTimer: Bool = false,
         studentPlatform: KeystrokePlatform? = nil, keystrokePosition: KeystrokePosition? = nil, showToolbar: Bool? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.keystrokes = keystrokes
        self.keystrokeFilter = keystrokeFilter
        self.keystrokeHistory = keystrokeHistory
        self.keystrokeScale = keystrokeScale
        self.spotlight = spotlight
        self.cursorHighlight = cursorHighlight
        self.captions = captions
        self.startBreakTimer = startBreakTimer
        self.studentPlatform = studentPlatform
        self.keystrokePosition = keystrokePosition
        self.showToolbar = showToolbar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "rectangle.on.rectangle"
        keystrokes = try c.decodeIfPresent(Bool.self, forKey: .keystrokes) ?? true
        keystrokeFilter = (try? c.decodeIfPresent(KeystrokeFilter.self, forKey: .keystrokeFilter)) ?? .modifiers
        keystrokeHistory = try c.decodeIfPresent(Bool.self, forKey: .keystrokeHistory) ?? false
        keystrokeScale = try c.decodeIfPresent(Double.self, forKey: .keystrokeScale) ?? 1
        spotlight = try c.decodeIfPresent(Bool.self, forKey: .spotlight) ?? false
        cursorHighlight = try c.decodeIfPresent(Bool.self, forKey: .cursorHighlight) ?? false
        captions = try c.decodeIfPresent(Bool.self, forKey: .captions) ?? false
        startBreakTimer = try c.decodeIfPresent(Bool.self, forKey: .startBreakTimer) ?? false
        studentPlatform = try? c.decodeIfPresent(KeystrokePlatform.self, forKey: .studentPlatform)
        keystrokePosition = try? c.decodeIfPresent(KeystrokePosition.self, forKey: .keystrokePosition)
        showToolbar = try c.decodeIfPresent(Bool.self, forKey: .showToolbar)
    }
}

/// The file format for importing and exporting custom modes.
struct CourseModeFile: Codable, Equatable {
    var format = "teachlens.course-modes"
    var version = 1
    var modes: [CourseMode]
}

struct CourseModeStore {
    static let customKey = "courseModes.custom"
    static let currentKey = "courseModes.current"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func customModes() -> [CourseMode] {
        guard let data = defaults.data(forKey: Self.customKey),
              let modes = try? JSONDecoder().decode([CourseMode].self, from: data) else { return [] }
        return modes.filter { !$0.isBuiltIn }
    }

    func saveCustomModes(_ modes: [CourseMode]) {
        if let data = try? JSONEncoder().encode(modes.filter { !$0.isBuiltIn }) {
            defaults.set(data, forKey: Self.customKey)
        }
    }

    var currentModeID: String? {
        get { defaults.string(forKey: Self.currentKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.currentKey) }
    }

    /// Adds imported modes to the teacher's own. One that is already there, or
    /// a built-in mode from a file of an earlier version, is left out.
    static func merge(_ imported: [CourseMode], into existing: [CourseMode]) -> (modes: [CourseMode], added: Int) {
        func same(_ a: CourseMode, _ b: CourseMode, name: Bool) -> Bool {
            var copy = a
            copy.id = b.id
            if !name { copy.name = b.name }
            return copy == b
        }
        var modes = existing
        for var mode in imported {
            if CourseMode.builtIns.contains(where: { same(mode, $0, name: false) })
                || modes.contains(where: { same(mode, $0, name: true) }) { continue }
            // The same mode, changed since: keep both.
            if modes.contains(where: { $0.id == mode.id }) { mode.id = "custom-" + UUID().uuidString }
            modes.append(mode)
        }
        return (modes, modes.count - existing.count)
    }

    static func encode(_ modes: [CourseMode]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(CourseModeFile(modes: modes))
    }

    /// Accepts the export format or a bare array; built-in ids get a new id so
    /// an import never replaces a built-in mode.
    static func decode(_ data: Data) throws -> [CourseMode] {
        let decoder = JSONDecoder()
        let modes: [CourseMode]
        if let file = try? decoder.decode(CourseModeFile.self, from: data) {
            modes = file.modes
        } else {
            modes = try decoder.decode([CourseMode].self, from: data)
        }
        return modes.map { mode in
            var copy = mode
            if copy.isBuiltIn || copy.id.isEmpty { copy.id = "custom-" + UUID().uuidString }
            return copy
        }
    }
}

/// Applies course modes to the feature controllers and shows a short toast.
@MainActor
final class CourseModeController: NSObject, NSMenuItemValidation {
    private let store: CourseModeStore
    private let keystrokes: KeystrokeController
    private let spotlight: SpotlightController
    private(set) var customModes: [CourseMode] {
        didSet { if customModes != oldValue { TeachingState.changed() } }
    }
    private(set) var currentModeID: String? {
        didSet { if currentModeID != oldValue { TeachingState.changed() } }
    }

    /// Hooks for features owned elsewhere.
    /// The second value: whether to explain a missing permission in a dialog.
    var setCaptions: ((Bool, Bool) -> Void)?
    var captionsEnabled: (() -> Bool)?
    var startBreakTimer: (() -> Void)?
    var setToolbar: ((Bool) -> Void)?
    var toolbarVisible: (() -> Bool)?
    /// "Hide overlays" is on: a mode is set up, but nothing appears yet.
    var overlaysHidden: (() -> Bool)?
    /// Asks before a mode shows everything the teacher types; replaced in tests.
    var confirmEveryKey: () -> Bool = {
        UserDefaults.standard.bool(forKey: KeystrokeController.everyKeyConfirmedKey)
            || KeystrokeController.confirmEveryKey(decline: L10n.t("Shortcuts Only", "只顯示快捷鍵"))
    }

    init(keystrokes: KeystrokeController, spotlight: SpotlightController, store: CourseModeStore = CourseModeStore()) {
        self.store = store
        self.keystrokes = keystrokes
        self.spotlight = spotlight
        self.customModes = store.customModes()
        self.currentModeID = store.currentModeID
        super.init()
    }

    var allModes: [CourseMode] { CourseMode.builtIns + customModes }

    /// Re-applies the last chosen mode at launch (without starting a break).
    func restoreLastMode() {
        guard let id = currentModeID, let mode = allModes.first(where: { $0.id == id }) else { return }
        var restored = mode
        restored.startBreakTimer = false
        // Never switch the microphone on by itself at launch.
        restored.captions = false
        // The toolbar keeps the visibility the teacher last chose.
        restored.showToolbar = nil
        apply(restored, showToast: false)
    }

    private var restorePoint: CourseMode?
    private var restoreModeID: String?

    /// Remembers what is on now, before trying modes from Check & Test.
    func saveRestorePoint() {
        guard restorePoint == nil else { return }
        restorePoint = snapshot(name: "restore")
        restoreModeID = currentModeID
    }

    var hasRestorePoint: Bool { restorePoint != nil }

    /// Records which mode is current without applying anything (used when a
    /// class ends and the earlier setup is put back).
    func markCurrent(_ id: String?) {
        currentModeID = id
        store.currentModeID = id
    }

    /// Puts back what was on before the first test.
    func restoreTestState() {
        guard let point = restorePoint else { return }
        apply(point, showToast: false)
        currentModeID = restoreModeID
        store.currentModeID = restoreModeID
        restorePoint = nil
    }

    /// The teacher picked this mode. The first one that shows every key asks
    /// first; "Shortcuts Only" uses the mode without that.
    func choose(_ mode: CourseMode, showToast: Bool = true) {
        apply(confirmed(mode), showToast: showToast)
    }

    private func confirmed(_ mode: CourseMode) -> CourseMode {
        guard mode.keystrokes, mode.keystrokeFilter == .none,
              !(keystrokes.settings.enabled && keystrokes.settings.filter == .none), !confirmEveryKey() else { return mode }
        var quieter = mode
        quieter.keystrokeFilter = .modifiers
        return quieter
    }

    func apply(_ mode: CourseMode, showToast: Bool = true) {
        keystrokes.update(keepingHidden: true) {
            $0.enabled = mode.keystrokes
            $0.filter = mode.keystrokeFilter
            $0.showHistory = mode.keystrokeHistory
            $0.scale = mode.keystrokeScale
            if let platform = mode.studentPlatform { $0.primaryPlatform = platform }
            if let position = mode.keystrokePosition { $0.position = position }
        }
        if let showToolbar = mode.showToolbar { setToolbar?(showToolbar) }
        spotlight.setSpotlight(mode.spotlight)
        spotlight.update { $0.highlightEnabled = mode.cursorHighlight }
        setCaptions?(mode.captions, showToast)
        if mode.startBreakTimer {
            startBreakTimer?()
        }
        currentModeID = mode.id
        store.currentModeID = mode.id
        if showToast {
            self.showToast(mode)
        }
    }

    /// A mode describing what is switched on right now.
    func snapshot(name: String) -> CourseMode {
        let k = keystrokes.settings
        return CourseMode(
            id: "custom-" + UUID().uuidString,
            name: name,
            symbol: "star",
            keystrokes: k.enabled,
            keystrokeFilter: k.filter,
            keystrokeHistory: k.showHistory,
            keystrokeScale: k.scale,
            spotlight: spotlight.spotlightOn,
            cursorHighlight: spotlight.settings.highlightEnabled,
            captions: captionsEnabled?() ?? false,
            startBreakTimer: false,
            studentPlatform: k.primaryPlatform,
            keystrokePosition: k.position,
            showToolbar: toolbarVisible?()
        )
    }

    func addCustom(_ mode: CourseMode) {
        customModes.append(mode)
        store.saveCustomModes(customModes)
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.t("Course Mode", "課程模式"))
        menu.autoenablesItems = true
        for mode in allModes {
            let item = NSMenuItem(title: mode.name, action: #selector(applyFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.id
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, action) in [
            (L10n.t("Save Current Setup as Mode…", "將目前設定存成模式…"), #selector(saveCurrent)),
            (L10n.t("Import Modes…", "匯入模式…"), #selector(importModes)),
            (L10n.t("Export Modes…", "匯出模式…"), #selector(exportModes)),
            (L10n.t("Remove Custom Modes…", "移除自訂模式…"), #selector(removeCustomModes)),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    /// Rebuilds the submenu in place after modes change.
    weak var menuItem: NSMenuItem?

    private func rebuildMenu() {
        menuItem?.submenu = makeMenu()
    }

    @objc private func applyFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let mode = allModes.first(where: { $0.id == id }) else { return }
        choose(mode)
    }

    @objc func saveCurrent() {
        let alert = NSAlert()
        alert.messageText = L10n.t("Save current setup as a course mode", "將目前設定存成課程模式")
        let details = L10n.t(
            "Remembers what is on now: keystrokes (which keys, size, place, recent shortcuts, the students’ computers), spotlight, cursor ring, captions and the floating toolbar.",
            "會記住現在的狀態：按鍵顯示（顯示哪些鍵、大小、位置、最近的快捷鍵、學生的電腦）、聚光燈、游標光圈、字幕、圖形工具列。"
        )
        alert.informativeText = details
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = L10n.t("Mode name", "模式名稱")
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.t("Save", "儲存"))
        alert.addButton(withTitle: L10n.t("Cancel", "取消"))
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        alert.window.initialFirstResponder = field
        var name = ""
        while name.isEmpty {
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            alert.informativeText = L10n.t("Type a name first, so you can find the mode in the menu.\n\n",
                                           "請先輸入名稱，之後才能在選單裡找到這個模式。\n\n") + details
        }
        let mode = snapshot(name: name)
        addCustom(mode)
        currentModeID = mode.id
        store.currentModeID = mode.id
        rebuildMenu()
    }

    @objc func importModes() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try CourseModeStore.decode(Data(contentsOf: url))
            let merged = CourseModeStore.merge(imported, into: customModes)
            customModes = merged.modes
            store.saveCustomModes(customModes)
            rebuildMenu()
            GlassToast.shared.show(symbol: "square.and.arrow.down", title: Self.importResult(merged.added),
                                   message: Self.importDetail(skipped: imported.count - merged.added))
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.t("Couldn’t import course modes", "無法匯入課程模式")
            alert.informativeText = L10n.t(
                "The file isn’t a TeachLens course-mode file. Export modes from TeachLens to see the expected format.",
                "這個檔案不是 TeachLens 課程模式檔。可先從 TeachLens 匯出一次，參考正確格式。"
            )
            alert.runModal()
        }
    }

    static func importResult(_ added: Int) -> String {
        switch added {
        case 0: return L10n.t("No new modes", "沒有新的模式")
        case 1: return L10n.t("1 mode imported", "已匯入 1 個模式")
        default: return L10n.t("\(added) modes imported", "已匯入 \(added) 個模式")
        }
    }

    static func importDetail(skipped: Int) -> String? {
        switch skipped {
        case ...0: return nil
        case 1: return L10n.t("1 was already there and was left out.", "1 個已經有了，沒有重複加入。")
        default: return L10n.t("\(skipped) were already there and were left out.", "\(skipped) 個已經有了，沒有重複加入。")
        }
    }

    @objc func exportModes() {
        guard !customModes.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "TeachLens Course Modes.json"
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CourseModeStore.encode(customModes).write(to: url)
            ExportFeedback.saved(url)
        } catch {
            ExportFeedback.failed(error)
        }
    }

    @objc func removeCustomModes() {
        guard !customModes.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = customModes.count == 1
            ? L10n.t("Remove your custom mode?", "要移除自訂模式嗎？")
            : L10n.t("Remove your \(customModes.count) custom modes?", "要移除 \(customModes.count) 個自訂模式嗎？")
        let names = customModes.prefix(6).map(\.name).joined(separator: L10n.t(", ", "、")) + (customModes.count > 6 ? "…" : "")
        alert.informativeText = L10n.t("\(names)\n\nThis can’t be undone. Export them first to keep a copy.",
                                       "\(names)\n\n移除後無法復原。想保留的話，請先匯出。")
        let remove = alert.addButton(withTitle: L10n.t("Remove", "移除"))
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.addButton(withTitle: L10n.t("Cancel", "取消")).keyEquivalent = "\r"
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        eraseCustomModes()
    }

    func eraseCustomModes() {
        customModes = []
        store.saveCustomModes([])
        if let id = currentModeID, !CourseMode.builtInIDs.contains(id) {
            currentModeID = nil
            store.currentModeID = nil
        }
        rebuildMenu()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(applyFromMenu(_:)) {
            menuItem.state = (menuItem.representedObject as? String) == currentModeID ? .on : .off
        } else if menuItem.action == #selector(removeCustomModes) || menuItem.action == #selector(exportModes) {
            return !customModes.isEmpty
        }
        return true
    }

    // MARK: Toast

    private func showToast(_ mode: CourseMode) {
        GlassToast.shared.show(symbol: mode.symbol, title: mode.name,
                               message: overlaysHidden?() == true
                                   ? L10n.t("Applied. Overlays are still hidden.", "已套用。畫面提示仍在隱藏中。")
                                   : L10n.t("Course mode applied", "已套用課程模式"))
    }
}
