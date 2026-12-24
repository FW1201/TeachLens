import Foundation

/// Texts a teacher pastes again and again: a class link, a form, instructions.
struct TextSnippets {
    static let key = "textSnippets"
    static let limit = 30

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var all: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    /// Adds a text at the end. False when it is empty, already there, or the
    /// list is full.
    @discardableResult
    func add(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = all
        guard !text.isEmpty, !list.contains(text), list.count < Self.limit else { return false }
        list.append(text)
        defaults.set(list, forKey: Self.key)
        return true
    }

    func remove(_ text: String) {
        defaults.set(all.filter { $0 != text }, forKey: Self.key)
    }
}
