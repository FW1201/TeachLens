import Foundation

/// Small text helpers for recognised and copied text.
enum RecognizedText {
    /// Puts a paragraph that was broken over several lines back on one line.
    /// Chinese lines join directly, others with a space, and a word hyphenated
    /// at the line end is made whole. A blank line still starts a paragraph.
    static func joined(_ text: String) -> String {
        var paragraphs: [String] = []
        var current = ""
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = ""
            } else {
                current = current.isEmpty ? line : join(current, line)
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs.joined(separator: "\n")
    }

    private static func join(_ first: String, _ second: String) -> String {
        guard let end = first.last, let start = second.first else { return first + second }
        if isWide(end) || isWide(start) { return first + second }
        if end == "-", let before = first.dropLast().last, before.isLetter, start.isLowercase {
            return first.dropLast() + second
        }
        return first + " " + second
    }

    /// Whether the text has Chinese characters, punctuation aside.
    static func hasChinese(_ text: String) -> Bool { text.contains(where: isChinese) }

    /// `line` with the Chinese characters that only `other`, a second reading
    /// of the same line, has. When the two differ in any other way, or by more
    /// than a few characters, `line` stays as it is.
    static func completed(_ line: String, from other: String) -> String {
        let added = other.count - line.count
        guard added > 0, added <= max(1, line.count / 4) else { return line }
        var rest = line[...]
        for character in other {
            if character == rest.first {
                rest.removeFirst()
            } else if !isChinese(character) {
                return line
            }
        }
        return rest.isEmpty ? other : line
    }

    private static func isChinese(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3400...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0x20000...0x3FFFF).contains(value)
    }

    /// Chinese, Japanese and their punctuation need no space between lines.
    private static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value)
            || (0xFF00...0xFF60).contains(value) || (0x20000...0x3FFFF).contains(value)
    }

    /// The first web link in the text, if any.
    static func link(in text: String) -> String? {
        for word in text.components(separatedBy: .whitespacesAndNewlines) {
            guard let start = word.range(of: "https?://", options: [.regularExpression, .caseInsensitive]) else { continue }
            // Stop at Chinese text or closing punctuation written against the link.
            let link = word[start.lowerBound...].prefix { $0.isASCII && !"<>\"".contains($0) }
            let trimmed = link.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}'"))
            if let url = URL(string: trimmed), url.host?.isEmpty == false { return trimmed }
        }
        return nil
    }

    /// One short line for a menu.
    static func menuTitle(_ text: String, limit: Int = 28) -> String {
        let line = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > limit ? line.prefix(limit) + "…" : line
    }
}
