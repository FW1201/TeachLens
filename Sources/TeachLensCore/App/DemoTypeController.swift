#if !TEACHLENS_APP_STORE
import AppKit
import Carbon.HIToolbox

@MainActor
final class DemoTypeController {
    private enum DemoTypeError: Error, LocalizedError {
        case noFileSpecified
        case fileTooLarge
        case unrecognizedContent
        case loadingFailed

        var errorDescription: String? {
            switch self {
            case .noFileSpecified:
                return L10n.t("Choose a text file for Auto Typing first (Settings ▸ Auto Typing).", "請先到「設定 ▸ 自動打字」選擇要自動輸入的文字檔。")
            case .fileTooLarge:
                return L10n.t("The Auto Typing file is empty or larger than 1 MB.", "自動打字的檔案是空的，或超過 1 MB。")
            case .unrecognizedContent:
                return L10n.t("The Auto Typing file has no readable text.", "讀不出自動打字檔案的文字，請存成 UTF-8 純文字檔。")
            case .loadingFailed:
                return L10n.t("The Auto Typing file could not be opened.", "無法開啟自動打字的檔案。")
            }
        }
    }

    private enum Token: Equatable {
        case text(String)
        case key(CGKeyCode)
        case pause(Int)
        case end
        case paste(String)
    }

    enum TestToken: Equatable {
        case text(String)
        case key(String)
        case pause(Int)
        case end
        case paste(String)
    }

    struct UserDrivenStepResult: Equatable {
        var token: TestToken?
        var ended: Bool
        var nextOffset: Int
    }

    private static let maxInputSize = 1_048_576
    private static let minTypingDelayMs = 10
    private static let maxTypingDelayMs = 100
    private static let maxPauseSeconds = 86_400
    private static let typingVariance = 1.0
    private static let endControl = "[end]"

    private let settingsStore: SettingsStore
    private var text = ""
    private var sourceKey = ""
    private var sourceModifiedDate: Date?
    /// Where each snippet after the first one starts.
    private var segmentBreaks: [String.Index] = []
    private var index: String.Index?
    private var task: Task<Void, Never>?
    private var keys: DemoTypeKeys?
    /// The teacher's clipboard while a [paste] borrows it.
    private var borrowed: (clipboard: PasteboardSnapshot, changeCount: Int)?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
    }

    func startOrStop() {
        guard task == nil else {
            cancelActiveTask()
            return
        }

        do {
            let settings = settingsStore.load()
            try loadTextIfNeeded(settings: settings)
            guard let keys = startListening(userDriven: settings.demoTypeUserDriven) else { return }
            self.keys = keys
            let savedIndex = index ?? text.startIndex
            let start = savedIndex >= text.endIndex ? text.startIndex : savedIndex
            let hint = settings.demoTypeUserDriven
                ? L10n.t("Press any keys; the script appears.", "隨意按鍵，就會打出腳本的下一個字。") : nil
            GlassToast.shared.show(
                symbol: "keyboard",
                title: L10n.t("Auto Typing — Esc stops", "自動打字中，按 Esc 停止"),
                message: [segmentText(at: start), hint].compactMap { $0 }.joined(separator: L10n.t(". ", "。")))
            task = Task { [weak self] in
                await self?.run(from: start, settings: settings)
            }
        } catch {
            present(error)
        }
    }

    func reset() {
        guard task == nil else {
            cancelActiveTask()
            return
        }
        if let current = index {
            index = Self.previousStart(before: current, breaks: segmentBreaks) ?? text.startIndex
        } else {
            index = text.startIndex
        }
        if let index, let segment = segmentText(at: index) {
            GlassToast.shared.show(symbol: "backward.end", title: L10n.t("Auto Typing: back to", "自動打字：回到"), message: segment)
        }
    }

    // MARK: Snippets

    /// The snippet "back" goes to: the one being typed, or, between two, the one
    /// just typed. Nil is the first.
    static func previousStart<Position: Comparable>(before current: Position, breaks: [Position]) -> Position? {
        breaks.last { $0 < current }
    }

    /// "第 2 段，共 5 段", or nil for a script without [end].
    private func segmentText(at index: String.Index) -> String? {
        let count = segmentBreaks.count + 1
        guard count > 1 else { return nil }
        let number = segmentBreaks.filter { $0 <= index }.count + 1
        return L10n.t("Snippet \(number) of \(count)", "第 \(number) 段，共 \(count) 段")
    }

    /// The starts of the snippets after the first. Nothing but blanks after the
    /// last [end] is not a snippet.
    private func findSegmentBreaks() -> [String.Index] {
        var breaks: [String.Index] = []
        var cursor = text.startIndex
        while let bracket = text[cursor...].firstIndex(of: "[") {
            guard let token = controlToken(startingAt: bracket) else {
                cursor = text.index(after: bracket)
                continue
            }
            if token.value == .end { breaks.append(token.nextIndex) }
            cursor = token.nextIndex
        }
        if let last = breaks.last, text[last...].allSatisfy(\.isWhitespace) { breaks.removeLast() }
        return breaks
    }

    /// What the notice says for each snippet of a script.
    static func segmentTextsForTesting(_ input: String) -> [String?] {
        let controller = DemoTypeController(settingsStore: UserDefaultsSettingsStore(defaults: UserDefaults(suiteName: "TeachLens.DemoTypeController.Test") ?? .standard))
        controller.text = clean(input)
        controller.segmentBreaks = controller.findSegmentBreaks()
        return ([controller.text.startIndex] + controller.segmentBreaks).map(controller.segmentText)
    }

    private func run(from start: String.Index, settings: AppSettings) async {
        var cursor = start
        let userDriven = settings.demoTypeUserDriven

        await waitForHotKeyRelease()
        let target = NSWorkspace.shared.frontmostApplication
        keys?.isAway = { Self.isAway(target: target?.processIdentifier) }
        let observer = observeAppSwitch(from: target)
        defer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }

        while cursor < text.endIndex, !Task.isCancelled {
            guard await waitUntilBack(target: target?.processIdentifier) else { break }
            if userDriven {
                guard await keys?.next() == true else { break }
                guard await waitUntilBack(target: target?.processIdentifier) else { break }
                let result = await emitNextToken(startingAt: cursor, userDriven: true)
                cursor = result.nextIndex
                if result.ended { break }
            } else {
                let result = await emitNextToken(startingAt: cursor, userDriven: false)
                cursor = result.nextIndex
                if result.ended { break }
                try? await Task.sleep(nanoseconds: randomTypingDelayNanoseconds(for: settings.demoTypeSpeed))
            }
        }

        // At the very end, the next start begins the script again.
        index = cursor
        if let reason = keys?.timedOut {
            GlassToast.shared.show(symbol: "keyboard", title: L10n.t("Auto Typing ended", "自動打字已結束"),
                                   message: Self.message(for: reason), duration: 6)
        }
        keys?.stop()
        keys = nil
        task = nil
    }

    // MARK: Another app in front

    /// Whether the text would land in another app than the one it started in.
    static func isAway(target: pid_t?, front: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier) -> Bool {
        guard let target, let front else { return false }
        return target != front
    }

    private static func message(for reason: DemoTypePatience.End) -> String {
        switch reason {
        case .noKey:
            return L10n.t("No key was pressed for 2 minutes. The shortcut goes on from there.",
                          "2 分鐘沒有按鍵。再按一次快捷鍵，會從停下的地方繼續。")
        case .away:
            return L10n.t("Another app was in front for 2 minutes. The shortcut goes on from there.",
                          "離開超過 2 分鐘。再按一次快捷鍵，會從停下的地方繼續。")
        }
    }

    /// False when Auto Typing should end instead of going on.
    private func waitUntilBack(target: pid_t?) async -> Bool {
        guard Self.isAway(target: target) else { return !Task.isCancelled }
        var patience = DemoTypePatience(now: ProcessInfo.processInfo.systemUptime)
        while Self.isAway(target: target) {
            if Task.isCancelled { return false }
            if let end = patience.check(now: ProcessInfo.processInfo.systemUptime, isAway: true) {
                keys?.timedOut = end
                return false
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        // Let the app take the keyboard back first.
        try? await Task.sleep(nanoseconds: 400_000_000)
        return !Task.isCancelled
    }

    private func observeAppSwitch(from target: NSRunningApplication?) -> NSObjectProtocol {
        let pid = target?.processIdentifier
        let name = target?.localizedName ?? L10n.t("the first app", "原本的 App")
        return NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard Self.isAway(target: pid) else { return }
                GlassToast.shared.show(
                    symbol: "pause.circle", title: L10n.t("Auto Typing paused", "自動打字已暫停"),
                    message: L10n.t("It goes on when you return to \(name). Esc ends it.", "回到「\(name)」就會繼續；按 Esc 結束。"))
            }
        }
    }

    private func emitNextToken(startingAt cursor: String.Index, userDriven: Bool) async -> (nextIndex: String.Index, ended: Bool) {
        guard let token = nextToken(startingAt: cursor) else {
            return (text.index(after: cursor), false)
        }

        switch token.value {
        case .text(let string):
            type(string)
        case .key(let keyCode):
            postKey(keyCode)
        case .pause(let seconds):
            if !userDriven, seconds > 0 {
                let (nanoseconds, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
                if !overflow {
                    try? await Task.sleep(nanoseconds: nanoseconds)
                }
            }
        case .paste(let string):
            paste(string)
            // Let the app take the text before anything else is typed.
            try? await Task.sleep(nanoseconds: 120_000_000)
        case .end:
            return (token.nextIndex, true)
        }
        return (token.nextIndex, false)
    }

    private func nextToken(startingAt cursor: String.Index) -> (value: Token, nextIndex: String.Index)? {
        guard cursor < text.endIndex else { return nil }
        if text[cursor] == "[" {
            if let token = controlToken(startingAt: cursor) {
                return token
            }
        }
        let next = text.index(after: cursor)
        return (.text(String(text[cursor])), next)
    }

    private func controlToken(startingAt cursor: String.Index) -> (value: Token, nextIndex: String.Index)? {
        guard let close = text[cursor...].firstIndex(of: "]") else { return nil }
        let afterClose = text.index(after: close)
        let control = String(text[cursor..<afterClose]).lowercased()

        switch control {
        case "[end]": return (.end, afterClose)
        case "[enter]": return (.key(CGKeyCode(kVK_Return)), afterClose)
        case "[up]": return (.key(CGKeyCode(kVK_UpArrow)), afterClose)
        case "[down]": return (.key(CGKeyCode(kVK_DownArrow)), afterClose)
        case "[left]": return (.key(CGKeyCode(kVK_LeftArrow)), afterClose)
        case "[right]": return (.key(CGKeyCode(kVK_RightArrow)), afterClose)
        case "[paste]":
            guard let endRange = text.range(of: "[/paste]", range: afterClose..<text.endIndex) else { return nil }
            return (.paste(String(text[afterClose..<endRange.lowerBound])), endRange.upperBound)
        default:
            if control.hasPrefix("[pause:"), control.hasSuffix("]") {
                let value = control.dropFirst(7).dropLast()
                if let seconds = Self.parsePauseSeconds(value) {
                    return (.pause(seconds), afterClose)
                }
            }
            return nil
        }
    }

    private func loadTextIfNeeded(settings: AppSettings) throws {
        guard !settings.demoTypeFile.isEmpty else { throw DemoTypeError.noFileSpecified }
        let url = URL(fileURLWithPath: settings.demoTypeFile)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = attributes?[.modificationDate] as? Date
        if sourceKey == url.path, sourceModifiedDate == modified, !text.isEmpty {
            return
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DemoTypeError.loadingFailed
        }
        guard !data.isEmpty, data.count <= Self.maxInputSize else { throw DemoTypeError.fileTooLarge }
        guard let loaded = Self.decode(data) else { throw DemoTypeError.unrecognizedContent }
        let cleaned = Self.clean(loaded)
        guard !cleaned.isEmpty else { throw DemoTypeError.unrecognizedContent }
        sourceKey = url.path
        sourceModifiedDate = modified
        text = cleaned
        index = text.startIndex
        segmentBreaks = findSegmentBreaks()
    }

    static func decodeForTesting(_ data: Data) -> String? {
        decode(data)
    }

    static func cleanForTesting(_ input: String) -> String {
        clean(input)
    }

    static func configuredTextForTesting(settingsStore: SettingsStore) throws -> String {
        let controller = DemoTypeController(settingsStore: settingsStore)
        try controller.loadTextIfNeeded(settings: settingsStore.load())
        return controller.text
    }

    static func pauseSecondsForTesting(_ value: String) -> Int? {
        parsePauseSeconds(value[...])
    }

    static func unicodeEventUnitsForTesting(_ string: String) -> [[UniChar]] {
        unicodeEventUnits(for: string)
    }

    static func tokensForTesting(_ input: String) -> [TestToken] {
        let controller = DemoTypeController(settingsStore: UserDefaultsSettingsStore(defaults: UserDefaults(suiteName: "TeachLens.DemoTypeController.Test") ?? .standard))
        controller.text = clean(input)
        var cursor = controller.text.startIndex
        var tokens: [TestToken] = []
        while cursor < controller.text.endIndex, let token = controller.nextToken(startingAt: cursor) {
            switch token.value {
            case .text(let string): tokens.append(.text(string))
            case .key(let keyCode): tokens.append(.key(keyNameForTesting(keyCode)))
            case .pause(let seconds): tokens.append(.pause(seconds))
            case .end: tokens.append(.end)
            case .paste(let string): tokens.append(.paste(string))
            }
            cursor = token.nextIndex
        }
        return tokens
    }

    static func userDrivenStepForTesting(_ input: String, offset: Int) -> UserDrivenStepResult {
        let controller = DemoTypeController(settingsStore: UserDefaultsSettingsStore(defaults: UserDefaults(suiteName: "TeachLens.DemoTypeController.Test") ?? .standard))
        controller.text = clean(input)
        let boundedOffset = min(max(offset, 0), controller.text.count)
        let cursor = controller.text.index(controller.text.startIndex, offsetBy: boundedOffset)
        guard let token = controller.nextToken(startingAt: cursor) else {
            return UserDrivenStepResult(token: nil, ended: false, nextOffset: boundedOffset)
        }
        let testToken: TestToken
        let ended: Bool
        switch token.value {
        case .text(let string):
            testToken = .text(string)
            ended = false
        case .key(let keyCode):
            testToken = .key(keyNameForTesting(keyCode))
            ended = false
        case .pause(let seconds):
            testToken = .pause(seconds)
            ended = false
        case .end:
            testToken = .end
            ended = true
        case .paste(let string):
            testToken = .paste(string)
            ended = false
        }
        return UserDrivenStepResult(
            token: testToken,
            ended: ended,
            nextOffset: controller.text.distance(from: controller.text.startIndex, to: token.nextIndex)
        )
    }

    static func completedUserDrivenEntryOffsetForTesting(_ input: String, startOffset: Int) -> Int {
        let controller = DemoTypeController(settingsStore: UserDefaultsSettingsStore(defaults: UserDefaults(suiteName: "TeachLens.DemoTypeController.Test") ?? .standard))
        controller.text = clean(input)
        let boundedOffset = min(max(startOffset, 0), controller.text.count)
        var cursor = controller.text.index(controller.text.startIndex, offsetBy: boundedOffset)
        var stoppedAtEndControl = false
        while cursor < controller.text.endIndex, let token = controller.nextToken(startingAt: cursor) {
            cursor = token.nextIndex
            if token.value == .end {
                stoppedAtEndControl = true
                break
            }
        }
        if cursor >= controller.text.endIndex && !stoppedAtEndControl {
            cursor = controller.text.startIndex
        }
        return controller.text.distance(from: controller.text.startIndex, to: cursor)
    }

    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        return String(data: data, encoding: .utf8)
    }

    private static func clean(_ input: String) -> String {
        var output = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        output.removeAll { character in
            character != "\n" && character != "\t" && character.unicodeScalars.allSatisfy { scalar in
                scalar.properties.generalCategory == .control
            }
        }
        if output.first == "\n" {
            output.removeFirst()
        }
        output = trimNewline(around: "[end]", in: output, trimLeft: true, trimRight: true)
        output = trimNewline(around: "[paste]", in: output, trimLeft: false, trimRight: true)
        output = trimNewline(around: "[/paste]", in: output, trimLeft: true, trimRight: false)
        if let lastEnd = output.range(of: Self.endControl, options: .backwards) {
            let tail = output[lastEnd.upperBound...]
            if tail.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" }) {
                output.removeSubrange(lastEnd.upperBound..<output.endIndex)
            }
        }
        return output
    }

    private static func trimNewline(around control: String, in input: String, trimLeft: Bool, trimRight: Bool) -> String {
        var output = ""
        output.reserveCapacity(input.utf8.count)
        var searchStart = input.startIndex
        while let range = input.range(of: control, range: searchStart..<input.endIndex) {
            var copyEnd = range.lowerBound
            if trimLeft, range.lowerBound > searchStart {
                let previous = input.index(before: range.lowerBound)
                if input[previous] == "\n" {
                    copyEnd = previous
                }
            }
            output.append(contentsOf: input[searchStart..<copyEnd])
            output.append(control)

            var nextSearchStart = range.upperBound
            if trimRight, nextSearchStart < input.endIndex, input[nextSearchStart] == "\n" {
                nextSearchStart = input.index(after: nextSearchStart)
            }
            searchStart = nextSearchStart
        }
        output.append(contentsOf: input[searchStart...])
        return output
    }

    private static func parsePauseSeconds(_ value: Substring) -> Int? {
        guard let seconds = Int(value), (0...maxPauseSeconds).contains(seconds) else {
            return nil
        }
        return seconds
    }

    private func typingDelayMilliseconds(for slider: Int) -> Int {
        let clamped = min(max(slider, Self.minTypingDelayMs), Self.maxTypingDelayMs)
        return (Self.minTypingDelayMs + Self.maxTypingDelayMs) - clamped
    }

    private func randomTypingDelayNanoseconds(for slider: Int) -> UInt64 {
        let speed = typingDelayMilliseconds(for: slider)
        let variance = Int(Double(speed) * Self.typingVariance)
        let lower = max(speed - variance, 1)
        let upper = max(speed + variance, 1)
        return UInt64(Int.random(in: lower...upper)) * 1_000_000
    }

    static func typingDelayRangeForTesting(slider: Int) -> ClosedRange<Int> {
        let clamped = min(max(slider, minTypingDelayMs), maxTypingDelayMs)
        let speed = (minTypingDelayMs + maxTypingDelayMs) - clamped
        let variance = Int(Double(speed) * typingVariance)
        return max(speed - variance, 1)...max(speed + variance, 1)
    }

    private func waitForHotKeyRelease() async {
        let hotKeyModifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        for _ in 0..<100 {
            if Task.isCancelled { return }
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if flags.intersection(hotKeyModifierMask).isEmpty {
                try? await Task.sleep(nanoseconds: 30_000_000)
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func keyNameForTesting(_ keyCode: CGKeyCode) -> String {
        switch Int(keyCode) {
        case kVK_Return: return "enter"
        case kVK_UpArrow: return "up"
        case kVK_DownArrow: return "down"
        case kVK_LeftArrow: return "left"
        case kVK_RightArrow: return "right"
        default: return "key-\(keyCode)"
        }
    }

    private func cancelActiveTask() {
        task?.cancel()
        keys?.finish()
    }

    /// Typing for the teacher needs the Accessibility permission.
    private func startListening(userDriven: Bool) -> DemoTypeKeys? {
        let keys = DemoTypeKeys(everyKey: userDriven) { [weak self] in self?.cancelActiveTask() }
        if AccessibilityPermission.isGranted, keys.start() { return keys }
        AccessibilityPermission.request()
        GlassToast.shared.show(
            symbol: "accessibility", title: L10n.t("Auto Typing needs a permission", "自動打字需要你的允許"),
            message: AccessibilityPermission.message(),
            tint: .orange,
            action: GlassToast.Action(title: L10n.t("Open Settings", "打開設定")) { AccessibilityPermission.openSettings() },
            duration: 8)
        return nil
    }

    private func type(_ string: String) {
        for units in Self.unicodeEventUnits(for: string) {
            units.withUnsafeBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress else { return }
                let down = Self.plainKey(0, down: true)
                down?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
                let up = Self.plainKey(0, down: false)
                up?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
                markInjected(down)
                markInjected(up)
                down?.post(tap: .cghidEventTap)
                up?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func unicodeEventUnits(for string: String) -> [[UniChar]] {
        string.unicodeScalars.map { Array(String($0).utf16) }
    }

    /// A key without modifiers. A new event starts with the ones macOS believes
    /// are down, such as the ⌘ of the last paste, and would be a shortcut.
    static func plainKey(_ keyCode: CGKeyCode, down: Bool, source: CGEventSource? = CGEventSource(stateID: .combinedSessionState)) -> CGEvent? {
        let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
        event?.flags = []
        return event
    }

    private func postKey(_ keyCode: CGKeyCode) {
        let down = Self.plainKey(keyCode, down: true)
        let up = Self.plainKey(keyCode, down: false)
        markInjected(down)
        markInjected(up)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func paste(_ string: String) {
        let board = NSPasteboard.general
        let clipboard = borrowed.flatMap { $0.changeCount == board.changeCount ? $0.clipboard : nil } ?? PasteboardSnapshot(board)
        board.clearContents()
        board.setString(string, forType: .string)
        let changeCount = board.changeCount
        borrowed = (clipboard, changeCount)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            // Something else was copied or pasted meanwhile: leave that alone.
            guard let self, self.borrowed?.changeCount == changeCount else { return }
            self.borrowed = nil
            if board.changeCount == changeCount { clipboard.restore(to: board) }
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyCode = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        up?.flags = .maskCommand
        // Lets go of ⌘, or macOS would go on counting it as held.
        let release = Self.plainKey(CGKeyCode(kVK_Command), down: false)
        for event in [down, up, release] {
            markInjected(event)
            event?.post(tap: .cghidEventTap)
        }
    }

    private func markInjected(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: InjectedKeys.marker)
    }

    private func present(_ error: Error) {
        let alert = NSAlert(error: error)
        FocusReturn.takeFocus()
        defer { FocusReturn.giveBack() }
        alert.runModal()
    }
}

/// How long Auto Typing waits, for a key or for the teacher to come back from
/// another app. Time in the other app doesn't count as time without a key.
struct DemoTypePatience {
    enum End: Equatable { case noKey, away }

    static let limit: TimeInterval = 120
    private var since: TimeInterval
    private var wasAway = false

    init(now: TimeInterval) { since = now }

    mutating func check(now: TimeInterval, isAway: Bool) -> End? {
        if isAway != wasAway {
            wasAway = isAway
            since = now
        }
        guard now - since >= Self.limit else { return nil }
        return isAway ? .away : .noKey
    }
}

/// Listens to the keyboard while Auto Typing runs. Esc ends it. When the
/// teacher's own typing drives the script, every other key asks for the next
/// character and never reaches the app; ⌘, ⌃ and ⌥ shortcuts still do.
@MainActor
private final class DemoTypeKeys {
    private let everyKey: Bool
    private let onEscape: () -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var swallowed: Set<Int> = []
    /// Keys pressed while the last character was still being typed.
    private var pending = 0
    private var waiter: CheckedContinuation<Bool, Never>?
    private var finished = false
    /// Another app is in front: the teacher's keys belong to it.
    var isAway: () -> Bool = { false }
    /// Why Auto Typing ended by itself.
    var timedOut: DemoTypePatience.End?

    init(everyKey: Bool, onEscape: @escaping () -> Void) {
        self.everyKey = everyKey
        self.onEscape = onEscape
    }

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let pass = Unmanaged.passUnretained(event)
                guard let refcon, event.getIntegerValueField(.eventSourceUserData) != InjectedKeys.marker else { return pass }
                let typeRaw = type.rawValue
                let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
                let isShortcut = !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
                let address = UInt(bitPattern: refcon)
                let swallow = MainActor.assumeIsolated { () -> Bool in
                    guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return false }
                    return Unmanaged<DemoTypeKeys>.fromOpaque(pointer).takeUnretainedValue()
                        .handle(typeRaw: typeRaw, keyCode: keyCode, isShortcut: isShortcut)
                }
                return swallow ? nil : pass
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        finish()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
    }

    /// Waits for the teacher's next key. False once Auto Typing should end.
    func next() async -> Bool {
        if finished { return false }
        if pending > 0 {
            pending -= 1
            return true
        }
        let patience = Task { @MainActor [weak self] in
            var patience = DemoTypePatience(now: ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                guard let end = patience.check(now: ProcessInfo.processInfo.systemUptime, isAway: self.isAway()) else { continue }
                self.timedOut = end
                return self.finish()
            }
        }
        defer { patience.cancel() }
        return await withCheckedContinuation { waiter = $0 }
    }

    func finish() {
        finished = true
        waiter?.resume(returning: false)
        waiter = nil
    }

    private func handle(typeRaw: UInt32, keyCode: Int, isShortcut: Bool) -> Bool {
        switch CGEventType(rawValue: typeRaw) {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .keyUp:
            return swallowed.remove(keyCode) != nil
        case .keyDown where !isShortcut:
            if keyCode == kVK_Escape {
                swallowed.insert(keyCode)
                onEscape()
                return true
            }
            guard everyKey, !finished, !isAway() else { return false }
            swallowed.insert(keyCode)
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: true)
            } else {
                pending = min(pending + 1, 3)
            }
            return true
        default:
            return false
        }
    }
}

/// Everything on the clipboard, so it can be put back.
private struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ board: NSPasteboard) {
        items = (board.pasteboardItems ?? []).map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { contents[type] = item.data(forType: type) }
            return contents
        }
    }

    func restore(to board: NSPasteboard) {
        board.clearContents()
        board.writeObjects(items.map { contents in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        })
    }
}
#endif
