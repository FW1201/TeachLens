import AppKit

/// TeachLens lives in the menu bar and normally shows no main menu, but macOS
/// routes ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z in text fields through one. The clip editor,
/// which opens as a normal app window, also shows it.
@MainActor
enum MainMenu {
    static func install() {
        let main = NSMenu()
        for submenu in [NSMenu(title: "TeachLens"), editMenu(), windowMenu()] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.t("Edit", "編輯"))
        menu.addItem(withTitle: L10n.t("Undo", "還原"), action: Selector(("undo:")), keyEquivalent: "z")
        menu.addItem(withTitle: L10n.t("Redo", "重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("Cut", "剪下"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: L10n.t("Copy", "拷貝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: L10n.t("Paste", "貼上"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: L10n.t("Select All", "全選"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.t("Window", "視窗"))
        menu.addItem(withTitle: L10n.t("Close", "關閉"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }
}
