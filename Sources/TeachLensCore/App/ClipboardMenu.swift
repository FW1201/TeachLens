import AppKit
import SwiftUI

/// "Clipboard" in the toolbar and the menu bar: recent captures, the teacher's
/// saved texts and a QR code for the copied link. Described once, drawn as a
/// SwiftUI menu in the toolbar and as an NSMenu in the menu bar.
@MainActor
enum ClipboardMenu {
    struct Entry: Identifiable {
        enum Kind {
            case action(() -> Void)
            case submenu([Entry])
            case note
            case separator
        }

        let id = UUID()
        var title = ""
        var symbol: String?
        var image: NSImage?
        let kind: Kind

        static func action(_ title: String, _ symbol: String?, image: NSImage? = nil, _ run: @escaping () -> Void) -> Entry {
            Entry(title: title, symbol: symbol, image: image, kind: .action(run))
        }
        static func submenu(_ title: String, _ symbol: String, _ entries: [Entry]) -> Entry {
            Entry(title: title, symbol: symbol, kind: .submenu(entries))
        }
        static func note(_ title: String) -> Entry { Entry(title: title, kind: .note) }
        static var separator: Entry { Entry(kind: .separator) }
    }

    static func entries() -> [Entry] {
        [
            .submenu(L10n.t("Recent Captures", "最近擷取"), "clock.arrow.circlepath", recentEntries()),
            .submenu(L10n.t("Saved Texts", "常用文字"), "text.quote", snippetEntries()),
            .separator,
            .action(L10n.t("Copied Link as QR Code", "剪貼簿連結轉 QR 碼"), "qrcode") { QRCodeWindow.shared.showClipboard() },
        ]
    }

    private static func recentEntries() -> [Entry] {
        let results = CaptureResults.shared
        guard !results.items.isEmpty else { return [.note(L10n.t("Nothing captured yet", "還沒有擷取內容"))] }
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        var list = results.items.map { item -> Entry in
            switch item.content {
            case .picture:
                let title = [L10n.t("Screenshot", "截圖"), time.string(from: item.date), item.pixelSize.map { "\(Int($0.width)) × \(Int($0.height))" }]
                    .compactMap { $0 }.joined(separator: "  ")
                return .action(title, "photo", image: item.thumbnail.map(menuImage)) { results.copyAgain(item) }
            case .text(let text):
                return .action(RecognizedText.menuTitle(text), "text.alignleft") { results.copyAgain(item) }
            }
        }
        list.append(.separator)
        list.append(.action(L10n.t("Clear", "清除紀錄"), "trash") { results.forgetAll() })
        return list
    }

    private static func snippetEntries() -> [Entry] {
        let store = TextSnippets()
        let texts = store.all
        var list = texts.map { text in
            Entry.action(RecognizedText.menuTitle(text), RecognizedText.link(in: text) == nil ? "text.alignleft" : "link") {
                CaptureResults.setClipboard(text)
                GlassToast.shared.show(symbol: "doc.on.clipboard", title: L10n.t("Copied — paste with ⌘V", "已複製，按 ⌘V 貼上"),
                                       message: RecognizedText.menuTitle(text, limit: 40), tint: .green)
            }
        }
        if list.isEmpty { list.append(.note(L10n.t("Copy a text, then add it here", "先複製文字，再加進來"))) }
        list.append(.separator)
        list.append(.action(L10n.t("Add Copied Text", "加入剪貼簿的文字"), "plus") { addClipboardText() })
        if !texts.isEmpty {
            list.append(.submenu(L10n.t("Remove", "移除"), "minus", texts.map { text in
                .action(RecognizedText.menuTitle(text), "minus.circle") { store.remove(text) }
            }))
        }
        return list
    }

    private static func addClipboardText() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        let store = TextSnippets()
        if store.add(text) {
            GlassToast.shared.show(symbol: "text.quote", title: L10n.t("Added to Saved Texts", "已加入常用文字"),
                                   message: RecognizedText.menuTitle(text, limit: 40), tint: .green)
        } else {
            let message: String
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                message = L10n.t("The clipboard has no text.", "剪貼簿裡沒有文字。")
            } else if store.all.count >= TextSnippets.limit {
                message = L10n.t("The list is full (\(TextSnippets.limit)).", "最多 \(TextSnippets.limit) 則，請先移除幾則。")
            } else {
                message = L10n.t("It is already in the list.", "清單裡已經有這段文字。")
            }
            GlassToast.shared.show(symbol: "text.quote", title: L10n.t("Not added", "沒有加入"), message: message, tint: .orange)
        }
    }

    private static func menuImage(_ thumbnail: NSImage) -> NSImage {
        let copy = thumbnail.copy() as? NSImage ?? thumbnail
        let ratio = min(44 / max(1, thumbnail.size.width), 28 / max(1, thumbnail.size.height))
        copy.size = NSSize(width: thumbnail.size.width * ratio, height: thumbnail.size.height * ratio)
        return copy
    }
}

/// The entries as SwiftUI menu items.
struct ClipboardMenuItems: View {
    let entries: [ClipboardMenu.Entry]
    let willRun: () -> Void

    var body: some View {
        ForEach(entries) { entry in
            switch entry.kind {
            case .action(let run):
                Button {
                    willRun()
                    run()
                } label: {
                    if let image = entry.image {
                        // The picture tells the captures apart, so it is always shown.
                        Label { Text(entry.title) } icon: { Image(nsImage: image) }.labelStyle(.titleAndIcon)
                    } else {
                        Label(entry.title, systemImage: entry.symbol ?? "circle")
                    }
                }
            case .submenu(let children):
                Menu {
                    ClipboardMenuItems(entries: children, willRun: willRun)
                } label: {
                    Label(entry.title, systemImage: entry.symbol ?? "circle")
                }
            case .note:
                Text(entry.title)
            case .separator:
                Divider()
            }
        }
    }
}

/// The entries as an NSMenu, rebuilt each time it opens.
@MainActor
final class ClipboardNSMenu: NSObject, NSMenuDelegate {
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fill(menu, with: ClipboardMenu.entries())
    }

    private func fill(_ menu: NSMenu, with entries: [ClipboardMenu.Entry]) {
        for entry in entries {
            if case .separator = entry.kind {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.image = entry.image ?? AppDelegate.menuSymbol(entry.symbol)
            if entry.image != nil { item.alwaysShowImage() }
            switch entry.kind {
            case .action(let run):
                item.action = #selector(runEntry(_:))
                item.target = self
                item.representedObject = MenuAction(run: run)
            case .submenu(let children):
                let submenu = NSMenu()
                fill(submenu, with: children)
                item.submenu = submenu
            case .note:
                item.isEnabled = false
            case .separator:
                break
            }
            menu.addItem(item)
        }
    }

    @objc private func runEntry(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuAction)?.run()
    }

    private final class MenuAction: NSObject {
        let run: () -> Void
        init(run: @escaping () -> Void) { self.run = run }
    }
}

private extension NSMenuItem {
    /// macOS 27 hides pictures in menus unless asked. Set by name, because the
    /// macOS 26 SDK that builds the releases doesn't have the property yet.
    func alwaysShowImage() {
        guard responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        setValue(1, forKey: "preferredImageVisibility")
    }
}
