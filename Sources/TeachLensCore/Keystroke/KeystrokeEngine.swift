import Foundation

// Swift port of Keyviz's key event store (Legacy/keyviz/src/stores/key_event.ts,
// © Rahul Mula, GPL-3.0). The grouping, history, filter, drag and scroll rules
// follow the original so that TeachLens shows the same combinations Keyviz did.
//
// This file intentionally depends on Foundation only, so the state machine can
// be exercised by the self-test without a window server.

/// A key (or mouse action treated as a key) inside a displayed group.
struct KeystrokeKey: Equatable, Sendable {
    var name: String
    var pressedCount: Int
    /// The last press or release of this key.
    var lastPressedAt: TimeInterval
    /// When the current (or most recent) press began.
    var pressStartedAt: TimeInterval

    init(name: String, at time: TimeInterval) {
        self.name = name
        self.pressedCount = 1
        self.lastPressedAt = time
        self.pressStartedAt = time
    }
}

/// One visual combination, e.g. ⌘ + ⇧ + 4.
struct KeystrokeGroup: Equatable, Sendable {
    var keys: [KeystrokeKey]
    var createdAt: TimeInterval
    /// Stable for as long as this combination's pill is on screen, so older
    /// pills leaving never make the others re-appear.
    var id: Int = 0

    /// Whether anything besides modifiers is part of it (⌘C, ⌥ drag).
    var isComplete: Bool { keys.contains { !KeyName.modifiers.contains($0.name) } }

    var lastActivity: TimeInterval { keys.map(\.lastPressedAt).max() ?? 0 }
}

/// Which presses start a visible group. Mirrors Keyviz's filter setting.
enum KeystrokeFilter: String, Codable, CaseIterable, Sendable {
    /// Show everything that is typed.
    case none
    /// Show only shortcuts: a key pressed while ⌃, ⌥, ⌘ or fn is held, or ⇧
    /// with a key that doesn't type a character (⇧Tab, ⇧ click).
    case modifiers
    /// Show only keys pressed while one of `allowedKeys` is held.
    case custom
}

struct KeystrokeEngineConfig: Equatable, Sendable {
    var filter: KeystrokeFilter = .modifiers
    var allowedKeys: [String] = [KeyName.controlLeft, KeyName.metaLeft, KeyName.alt]
    var showHistory: Bool = false
    var maxHistory: Int = 5
    var showMouseEvents: Bool = true
    /// Seconds a released key stays on screen.
    var lingerDuration: TimeInterval = 3
    /// Points the pointer must travel with a button held before it counts as a drag.
    var dragThreshold: Double = 50
    /// A modifier pressed on its own (⌘ before ⌘C, or a ⌘-click) is only shown
    /// once it has been held this long, so quick taps don't flash a lone ⌘.
    var soloModifierDelay: TimeInterval = 0.35
    /// How long a modifier that was held on its own stays after release.
    var soloModifierLinger: TimeInterval = 1.0
    /// Keys the teacher added as custom shortcuts; they start a visible
    /// combination whatever the filter says.
    var extraKeys: Set<String> = []
    /// Custom shortcuts of ⇧ and a letter, which would otherwise count as typing.
    var shiftShortcuts: Set<Set<String>> = []
}

struct KeystrokeEngine: Sendable {
    static let scrollLinger: TimeInterval = 0.3

    var config: KeystrokeEngineConfig

    private(set) var pressedKeys: [String] = []
    private(set) var groups: [KeystrokeGroup] = []
    /// When each held key went down, to notice releases that never arrived.
    private var pressedSince: [String: TimeInterval] = [:]
    /// The finished combination a new one is about to replace. It stays on
    /// screen while only modifiers are down, so ⌘C followed by ⌘V changes the
    /// pill instead of blinking it away and back.
    private var previous: KeystrokeGroup?
    private var nextGroupID = 1

    // Mouse state
    private(set) var pressedMouseButton: String?
    private var mouseX: Double = 0
    private var mouseY: Double = 0
    private var dragStart: (x: Double, y: Double)?
    private(set) var dragging = false
    private var wheel = 0
    private var lastScrollAt: TimeInterval?

    init(config: KeystrokeEngineConfig = KeystrokeEngineConfig()) {
        self.config = config
    }

    mutating func reset() {
        pressedKeys = []
        pressedSince = [:]
        groups = []
        previous = nil
        pressedMouseButton = nil
        dragStart = nil
        dragging = false
        wheel = 0
        lastScrollAt = nil
    }

    /// Clears what is shown but keeps tracking what is physically held.
    mutating func clearGroups() {
        groups = []
        previous = nil
    }

    // MARK: Keyboard

    mutating func keyDown(_ name: String, at now: TimeInterval) {
        // A repeat of a key that is already down is ignored (Keyviz did the
        // same in the native listener).
        if pressedKeys.contains(name) { return }

        let isModifier = KeyName.modifiers.contains(name)
        // A scroll that was already running belongs to the time before this
        // modifier; the next wheel step counts as "⌘ scroll".
        if isModifier { releaseScroll(at: now) }

        pressedKeys.append(name)
        pressedSince[name] = now
        let pressed = pressedKeys

        // 1. filter
        if isHidden(name) { return }

        let last = groups.count - 1
        var added = [KeystrokeKey(name: name, at: now)]
        // ⌥ pressed in the middle of a drag makes it an "⌥ drag".
        if isModifier, pressed.contains(KeyName.drag),
           last < 0 || !groups[last].keys.contains(where: { $0.name == KeyName.drag }) {
            added.insert(KeystrokeKey(name: KeyName.drag, at: now), at: 0)
        }
        if !config.showHistory, isModifier, last >= 0, groups[last].isComplete,
           groups[last].keys.allSatisfy({ KeyName.modifiers.contains($0.name) || !pressed.contains($0.name) }) {
            previous = groups[last]
        }

        // 2. pressed again
        if last >= 0, groups[last].keys.contains(where: { $0.name == name }) {
            if config.showHistory && groups[last].keys.count > 1 {
                // History mode: repeat the still-held part of the combination as a new group.
                let groupKeys = groups[last].keys
                    .filter { pressed.contains($0.name) }
                    .map { KeystrokeKey(name: $0.name, at: now) }
                append(groupKeys, at: now)
            } else {
                // Replace mode, or history mode with a single key: bump the count.
                var groupKeys: [KeystrokeKey] = []
                for gKey in groups[last].keys {
                    if gKey.name == name {
                        var bumped = gKey
                        bumped.pressedCount += 1
                        bumped.lastPressedAt = now
                        bumped.pressStartedAt = now
                        groupKeys.append(bumped)
                    } else if pressed.contains(gKey.name) {
                        groupKeys.append(gKey)
                    }
                }
                groups[last].keys = groupKeys
            }
        }
        // 3. add to group
        else {
            if last < 0 {
                append(added, at: now)
            } else if pressed.count == 1 {
                if config.showHistory {
                    append(added, at: now)
                } else {
                    // The pill on screen turns into the new combination.
                    groups = [KeystrokeGroup(keys: added, createdAt: now, id: groups[last].id)]
                }
            } else if config.showHistory && groups[last].keys.contains(where: { !pressed.contains($0.name) }) {
                // History mode, partial combination: start a new group with what is still held.
                append(groups[last].keys.filter { pressed.contains($0.name) } + added, at: now)
            } else {
                // Keys released since (Z in "hold ⌘, Z, then X") are no longer
                // part of the combination.
                groups[last].keys.removeAll { !pressed.contains($0.name) }
                groups[last].keys.append(contentsOf: added)
            }
        }

        if !isModifier {
            previous = nil
            // ⌘Tab while dragging a file is "⌘Tab", not "⌘ drag Tab".
            if KeyDisplayMap.display(for: name).category != .mouse {
                groups[groups.count - 1].keys.removeAll { $0.name == KeyName.drag }
            }
        }
        if config.showHistory && groups.count > max(1, config.maxHistory) {
            groups = Array(groups.suffix(max(1, config.maxHistory)))
        }
    }

    /// Adds a group. A modifier that was tapped without completing anything
    /// (⇧ while typing) gives up its place instead of pushing out a real one.
    private mutating func append(_ keys: [KeystrokeKey], at now: TimeInterval) {
        if let last = groups.last, !last.isComplete,
           !last.keys.contains(where: { pressedKeys.contains($0.name) }) || last.keys.allSatisfy({ key in keys.contains { $0.name == key.name } }) {
            groups.removeLast()
        }
        groups.append(KeystrokeGroup(keys: keys, createdAt: now, id: nextGroupID))
        nextGroupID += 1
    }

    mutating func keyUp(_ name: String, at now: TimeInterval) {
        pressedKeys.removeAll { $0 == name }
        pressedSince[name] = nil
        let last = groups.count - 1
        if last >= 0, let index = groups[last].keys.firstIndex(where: { $0.name == name }) {
            groups[last].keys[index].lastPressedAt = now
        }
    }

    func isPressed(_ name: String) -> Bool {
        pressedKeys.contains(name)
    }

    /// Whether the filter hides `name`, judged by what is held together with
    /// it. The order the keys went down in doesn't matter: fast typists press
    /// ⌘S before letting go of the previous letter.
    private func isHidden(_ name: String) -> Bool {
        if config.extraKeys.contains(CustomShortcut.normalized(name)) { return false }
        switch config.filter {
        case .none:
            return false
        case .modifiers:
            if KeyName.modifiers.contains(name) { return false }
            let modifiers = pressedKeys.filter { KeyName.modifiers.contains($0) }
            if modifiers.isEmpty { return true }
            let onlyShift = modifiers.allSatisfy { $0 == KeyName.shiftLeft || $0 == KeyName.shiftRight }
            guard onlyShift, KeyDisplayMap.typesText(name) else { return false }
            return !config.shiftShortcuts.contains([KeyName.shiftLeft, CustomShortcut.normalized(name)])
        case .custom:
            return !pressedKeys.contains { config.allowedKeys.contains($0) }
        }
    }

    // MARK: Staying in step with the keyboard

    /// Matches the held modifiers to the ones an event says were down (left
    /// names). Shortcuts sent by a Stream Deck, a mouse button or a remote
    /// desktop arrive without separate ⌘ or ⇧ key presses.
    mutating func syncModifiers(_ down: Set<String>, at now: TimeInterval) {
        for (left, right) in [(KeyName.controlLeft, KeyName.controlRight), (KeyName.alt, KeyName.alt),
                              (KeyName.shiftLeft, KeyName.shiftRight), (KeyName.metaLeft, KeyName.metaRight)] {
            let held = pressedKeys.contains(left) || pressedKeys.contains(right)
            if down.contains(left), !held {
                keyDown(left, at: now)
            } else if !down.contains(left), held {
                keyUp(left, at: now)
                if right != left { keyUp(right, at: now) }
            }
        }
    }

    /// Lets go of keys and buttons whose release never arrived (macOS paused
    /// the listener, the screen was locked), which would otherwise stay part
    /// of every later combination. Returns true when something was released.
    @discardableResult
    mutating func releaseStuckKeys(at now: TimeInterval, heldFor minimum: TimeInterval = 0.5,
                                   isHeld: (String) -> Bool) -> Bool {
        let stuck = pressedKeys.filter { name in
            name != KeyName.scrollUp && name != KeyName.scrollDown
                && now - (pressedSince[name] ?? now) >= minimum && !isHeld(name)
        }
        for name in stuck {
            keyUp(name, at: now)
            if KeyDisplayMap.display(for: name).category == .mouse {
                pressedMouseButton = nil
                dragStart = nil
                dragging = false
            }
        }
        return !stuck.isEmpty
    }

    // MARK: Mouse

    mutating func mouseMoved(x: Double, y: Double, at now: TimeInterval) {
        mouseX = x
        mouseY = y
        guard let start = dragStart, !dragging else { return }
        let distance = hypot(x - start.x, y - start.y)
        guard distance > config.dragThreshold else { return }

        dragging = true
        let buttonName = pressedMouseButton
        let last = groups.count - 1
        let hasOtherGroupKeys = last >= 0 && groups[last].keys.contains { $0.name != buttonName }
        let dragAllowed = config.filter != .custom || config.allowedKeys.contains(KeyName.drag)
        guard config.showMouseEvents, hasOtherGroupKeys || dragAllowed else { return }

        // Replace the held button with a drag.
        if let buttonName {
            pressedKeys.removeAll { $0 == buttonName }
            pressedSince[buttonName] = nil
            if last >= 0 {
                groups[last].keys.removeAll { $0.name == buttonName }
            }
        }
        keyDown(KeyName.drag, at: now)
    }

    mutating func mouseDown(_ button: String, x: Double, y: Double, at now: TimeInterval) {
        mouseX = x
        mouseY = y
        dragStart = (x, y)
        dragging = false
        if config.showMouseEvents {
            keyDown(button, at: now)
        }
        pressedMouseButton = button
    }

    mutating func mouseUp(_ button: String, at now: TimeInterval) {
        if config.showMouseEvents {
            if dragging && pressedKeys.contains(KeyName.drag) {
                keyUp(KeyName.drag, at: now)
            } else {
                keyUp(button, at: now)
            }
        }
        pressedMouseButton = nil
        dragStart = nil
        dragging = false
    }

    /// `deltaY` > 0 scrolls up.
    mutating func scroll(deltaY: Double, at now: TimeInterval) {
        guard config.showMouseEvents else { return }
        let direction = deltaY > 0 ? 1 : (deltaY < 0 ? -1 : 0)
        guard direction != 0 else { return }

        let rawKey = direction > 0 ? KeyName.scrollUp : KeyName.scrollDown
        let previousKey = wheel > 0 ? KeyName.scrollUp : KeyName.scrollDown
        if wheel != 0 && wheel != direction && pressedKeys.contains(previousKey) {
            keyUp(previousKey, at: now)
        }
        wheel = direction
        lastScrollAt = now
        if !pressedKeys.contains(rawKey) {
            keyDown(rawKey, at: now)
        }
    }

    private mutating func releaseScroll(at now: TimeInterval) {
        guard lastScrollAt != nil else { return }
        if pressedKeys.contains(KeyName.scrollUp) { keyUp(KeyName.scrollUp, at: now) }
        if pressedKeys.contains(KeyName.scrollDown) { keyUp(KeyName.scrollDown, at: now) }
        wheel = 0
        lastScrollAt = nil
    }

    // MARK: Display timing

    /// The groups to draw at `now`. A group of modifiers only (nothing pressed
    /// with them yet) waits for `soloModifierDelay` before it appears and
    /// leaves after `soloModifierLinger`, so typing ⌘C never flashes "⌘" first
    /// and a quick ⌘ tap shows nothing at all. Holding ⌥ to explain it still
    /// shows it.
    ///
    /// With the shortcuts filter, modifiers alone never show: the HUD appears
    /// only once a full combination (modifier plus another key) is pressed.
    func visibleGroups(at now: TimeInterval) -> [KeystrokeGroup] {
        let shown = groups.filter { $0.isComplete || showsAlone($0, at: now) }
        if shown.isEmpty, let previous, now - previous.lastActivity < config.lingerDuration { return [previous] }
        return shown
    }

    private func showsAlone(_ group: KeystrokeGroup, at now: TimeInterval) -> Bool {
        if config.filter == .modifiers { return false }
        let held = group.keys.filter { pressedKeys.contains($0.name) }
        if let firstHeld = held.map(\.pressStartedAt).min() {
            return now - firstHeld >= config.soloModifierDelay
        }
        let longestHold = group.keys.map { $0.lastPressedAt - $0.pressStartedAt }.max() ?? 0
        return longestHold >= config.soloModifierDelay && now - group.lastActivity < config.soloModifierLinger
    }

    // MARK: Time

    /// Expires released keys and scroll gestures. Returns true when `groups`
    /// changed and the view should refresh.
    @discardableResult
    mutating func tick(at now: TimeInterval) -> Bool {
        let before = groups, previousBefore = previous

        if let lastScrollAt, now - lastScrollAt > Self.scrollLinger { releaseScroll(at: now) }
        if let kept = previous,
           now - kept.lastActivity >= config.lingerDuration || groups.contains(where: { !$0.isComplete && showsAlone($0, at: now) }) {
            previous = nil
        }

        // A combination leaves as a whole: it stays while any of its keys is
        // held and for `lingerDuration` after the last one is released, so
        // holding ⌘ after ⌘Z doesn't shrink the pill to a lone "⌘".
        groups = groups.filter { group in
            group.keys.contains { pressedKeys.contains($0.name) }
                || now - group.lastActivity < config.lingerDuration
        }
        return groups != before || previous != previousBefore
    }
}
