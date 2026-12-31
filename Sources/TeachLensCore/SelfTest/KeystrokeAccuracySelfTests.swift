#if DEBUG
import Foundation

/// Which shortcuts the engine shows, in the situations a real class produces:
/// overlapping keys, drags, lost releases, shortcuts sent by other devices.
/// Foundation only, so it also runs without a window server.
enum KeystrokeAccuracySelfTests {
    static func run() throws {
        try testOverlappingLetterDoesNotHideShortcut()
        try testShortcutDuringDragAndScroll()
        try testTypingWithShiftStaysHidden()
        try testLostReleaseIsRepaired()
        try testShortcutsWithoutModifierEvents()
        try testPillStaysBetweenShortcuts()
        try testHistoryKeepsIdentity()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Keystroke accuracy: " + message) }
    }

    private static func shown(_ e: KeystrokeEngine, _ t: TimeInterval) -> [[String]] {
        e.visibleGroups(at: t).map { $0.keys.map(\.name) }
    }

    private static let command = KeyName.metaLeft, option = KeyName.alt, shift = KeyName.shiftLeft

    /// Presses and releases `modifiers` + `key`, 0.1 s apart.
    private static func tap(_ e: inout KeystrokeEngine, _ modifiers: [String], _ key: String, at t: TimeInterval) {
        for m in modifiers { e.keyDown(m, at: t) }
        e.keyDown(key, at: t + 0.1)
        e.keyUp(key, at: t + 0.2)
        for m in modifiers { e.keyUp(m, at: t + 0.25) }
    }

    private static func testOverlappingLetterDoesNotHideShortcut() throws {
        var e = KeystrokeEngine()
        e.keyDown("KeyA", at: 0)
        e.keyDown(command, at: 0.05)
        e.keyDown("KeyS", at: 0.12)
        try expect(shown(e, 0.12) == [[command, "KeyS"]], "⌘S should show while the last letter is still down, got \(shown(e, 0.12))")
        e.keyUp("KeyA", at: 0.15)
        try expect(shown(e, 0.2) == [[command, "KeyS"]], "Letting go of the letter should change nothing")
    }

    private static func testShortcutDuringDragAndScroll() throws {
        var drag = KeystrokeEngine()
        drag.mouseDown(KeyName.mouseLeft, x: 0, y: 0, at: 0)
        drag.mouseMoved(x: 90, y: 0, at: 0.1)
        try expect(shown(drag, 0.1).isEmpty, "A plain drag is not a shortcut")
        drag.keyDown(option, at: 0.3)
        try expect(Set(shown(drag, 0.3).first ?? []) == [option, KeyName.drag], "⌥ pressed mid-drag is an ⌥ drag, got \(shown(drag, 0.3))")
        drag.keyUp(option, at: 0.5)
        drag.keyDown(command, at: 0.6)
        drag.keyDown("Tab", at: 0.7)
        try expect(shown(drag, 0.7) == [[command, "Tab"]], "⌘Tab while dragging is ⌘Tab, got \(shown(drag, 0.7))")

        var scroll = KeystrokeEngine()
        for i in 0..<30 { scroll.scroll(deltaY: -3, at: Double(i) * 0.016) }
        scroll.keyDown(command, at: 0.5)
        scroll.keyDown("KeyC", at: 0.55)
        try expect(shown(scroll, 0.55) == [[command, "KeyC"]], "⌘C right after scrolling should show, got \(shown(scroll, 0.55))")

        var zoom = KeystrokeEngine()
        zoom.scroll(deltaY: 3, at: 0)
        zoom.keyDown(command, at: 0.05)
        zoom.scroll(deltaY: 3, at: 0.1)
        try expect(shown(zoom, 0.1) == [[command, KeyName.scrollUp]], "Scrolling on with ⌘ held is ⌘ scroll, got \(shown(zoom, 0.1))")
    }

    private static func testTypingWithShiftStaysHidden() throws {
        for key in ["KeyH", "Num1", "Slash", "Comma", "Kp5", "Space"] {
            var e = KeystrokeEngine()
            e.keyDown(shift, at: 0)
            e.keyDown(key, at: 0.08)
            try expect(shown(e, 0.08).isEmpty, "⇧ + \(key) is typing, got \(shown(e, 0.08))")
        }
        for key in ["Tab", "LeftArrow", "F5", "Return"] {
            var e = KeystrokeEngine()
            e.keyDown(shift, at: 0)
            e.keyDown(key, at: 0.08)
            try expect(shown(e, 0.08) == [[shift, key]], "⇧ + \(key) is a shortcut")
        }
        var e = KeystrokeEngine()
        e.keyDown(shift, at: 0)
        e.keyDown(command, at: 0.05)
        e.keyDown("Num4", at: 0.1)
        try expect(shown(e, 0.1) == [[shift, command, "Num4"]], "⇧⌘4 is a shortcut")
        var click = KeystrokeEngine()
        click.keyDown(shift, at: 0)
        click.mouseDown(KeyName.mouseLeft, x: 0, y: 0, at: 0.1)
        try expect(shown(click, 0.1) == [[shift, KeyName.mouseLeft]], "⇧ click still shows")

        // Typing a sentence after ⌘C leaves ⌘C on screen for its normal time.
        var typing = KeystrokeEngine()
        tap(&typing, [command], "KeyC", at: 0)
        tap(&typing, [shift], "KeyH", at: 1)
        typing.tick(at: 1.5)
        try expect(shown(typing, 1.5) == [[command, "KeyC"]], "Typing a capital should not take ⌘C away")
        typing.tick(at: 3.4)
        try expect(shown(typing, 3.4).isEmpty, "⌘C should leave after its linger time")
    }

    private static func testLostReleaseIsRepaired() throws {
        // The release of a click never arrives (listener paused, screen locked).
        var e = KeystrokeEngine()
        e.mouseDown(KeyName.mouseLeft, x: 0, y: 0, at: 0)
        e.keyDown(command, at: 5)
        e.keyDown("KeyC", at: 5.1)
        try expect(shown(e, 5.1) == [[command, "KeyC"]], "A stuck click must not hide later shortcuts")

        var keys = KeystrokeEngine()
        keys.keyDown(command, at: 0)
        keys.keyDown("KeyQ", at: 0.1)
        try expect(!keys.releaseStuckKeys(at: 0.3) { _ in false }, "Fresh presses are left alone")
        try expect(!keys.releaseStuckKeys(at: 2) { _ in true }, "Keys that really are down are left alone")
        try expect(keys.releaseStuckKeys(at: 2) { _ in false } && keys.pressedKeys.isEmpty, "Keys that are up should be released")
        keys.tick(at: 5.5)
        try expect(keys.groups.isEmpty, "A repaired combination should leave the screen")
    }

    private static func testShortcutsWithoutModifierEvents() throws {
        // A Stream Deck sends one key press whose flags say ⌘⇧ were down.
        var e = KeystrokeEngine()
        e.syncModifiers([command, shift], at: 0)
        e.keyDown("Num5", at: 0)
        try expect(Set(shown(e, 0).first ?? []) == [command, shift, "Num5"], "⇧⌘5 from another device should show, got \(shown(e, 0))")
        e.keyUp("Num5", at: 0.02)
        e.syncModifiers([], at: 0.5)
        e.keyDown("KeyA", at: 0.5)
        try expect(!e.isPressed(command), "Modifiers should clear with the next event")
        // A held right ⌘ satisfies the flag; no second ⌘ is added.
        var right = KeystrokeEngine()
        right.keyDown(KeyName.metaRight, at: 0)
        right.syncModifiers([command], at: 0.1)
        right.keyDown("KeyC", at: 0.1)
        try expect(shown(right, 0.1) == [[KeyName.metaRight, "KeyC"]], "Right ⌘ should not be doubled")
    }

    private static func testPillStaysBetweenShortcuts() throws {
        var e = KeystrokeEngine()
        tap(&e, [command], "KeyC", at: 0)
        let id = e.visibleGroups(at: 0.9).first?.id
        e.keyDown(command, at: 1)
        e.tick(at: 1.05)
        try expect(shown(e, 1.05) == [[command, "KeyC"]], "⌘C should stay until the next shortcut is complete, got \(shown(e, 1.05))")
        e.keyDown("KeyV", at: 1.12)
        try expect(shown(e, 1.12) == [[command, "KeyV"]] && e.visibleGroups(at: 1.12).first?.id == id,
                   "The same pill should turn into ⌘V")
        e.keyUp("KeyV", at: 1.2)
        e.keyUp(command, at: 1.25)
        e.tick(at: 6)
        tap(&e, [command], "KeyZ", at: 7)
        try expect(e.visibleGroups(at: 7.3).first?.id != id, "A pill that comes back later is a new one")

        // Showing every key: holding ⌘ to explain it replaces the old pill for good.
        var config = KeystrokeEngineConfig()
        config.filter = .none
        var all = KeystrokeEngine(config: config)
        tap(&all, [command], "KeyC", at: 0)
        all.keyDown(command, at: 1)
        all.tick(at: 1.5)
        try expect(shown(all, 1.5) == [[command]], "A held ⌘ should show when every key is shown")
        all.keyUp(command, at: 1.6)
        all.tick(at: 2.7)
        try expect(shown(all, 2.7).isEmpty, "The old ⌘C should not come back")
    }

    private static func testHistoryKeepsIdentity() throws {
        var config = KeystrokeEngineConfig()
        config.showHistory = true
        config.maxHistory = 3
        var e = KeystrokeEngine(config: config)
        tap(&e, [command], "KeyC", at: 0)
        tap(&e, [command], "KeyV", at: 2)
        let ids = e.visibleGroups(at: 2.5).map(\.id)
        try expect(ids.count == 2 && Set(ids).count == 2, "Two shortcuts should have two pills")
        e.tick(at: 3.5)
        try expect(e.visibleGroups(at: 3.5).map(\.id) == [ids[1]], "The remaining pill should keep its identity")
        // Capitals typed in between don't push real shortcuts out.
        for i in 0..<6 { tap(&e, [shift], "KeyH", at: 3.6 + Double(i) * 0.1) }
        try expect(shown(e, 4.4) == [[command, "KeyV"]], "Typing should not evict history, got \(shown(e, 4.4))")
    }
}
#endif
