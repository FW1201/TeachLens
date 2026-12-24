import Foundation

/// Breaks running speech into caption lines. Lines are filled from the start
/// of the sentence, so words stay on their line while new ones arrive, and the
/// newest words are always on the last line.
struct CaptionLines {
    var maximumWidth: CGFloat
    /// Width of a piece of text in points.
    var width: (String) -> CGFloat

    /// The last `count` lines of `text`, separated by line breaks.
    func last(_ count: Int, of text: String) -> String {
        lines(text).suffix(count).joined(separator: "\n")
    }

    func lines(_ text: String) -> [String] {
        var lines: [String] = []
        var line = "", used: CGFloat = 0
        let space = width(" ")
        for piece in Self.pieces(text) {
            let needed = width(piece.text)
            let gap = piece.spaceBefore && !line.isEmpty ? space : 0
            if used + gap + needed <= maximumWidth {
                line += (gap > 0 ? " " : "") + piece.text
                used += gap + needed
                continue
            }
            if !line.isEmpty { lines.append(line) }
            line = piece.text
            used = needed
            guard needed > maximumWidth else { continue }
            // One word wider than the whole line: break it anywhere.
            line = ""
            used = 0
            for character in piece.text {
                let one = width(String(character))
                if used + one > maximumWidth, !line.isEmpty {
                    lines.append(line)
                    line = ""
                    used = 0
                }
                line.append(character)
                used += one
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    struct Piece: Equatable {
        var text: String
        var spaceBefore: Bool
    }

    private static let closing = Set("，。、！？；：）」』》】…,.!?;:)]}%”’")
    private static let opening = Set("（「『《【([{“‘")

    /// Parts that stay together: a word, or one Chinese or Japanese character,
    /// with the punctuation that belongs to it.
    static func pieces(_ text: String) -> [Piece] {
        var pieces: [Piece] = []
        var spaceBefore = false
        // Whether the next character may join the last piece.
        var joins = false
        for character in text {
            if character.isWhitespace {
                spaceBefore = !pieces.isEmpty
                joins = false
                continue
            }
            let wide = isWide(character)
            if !pieces.isEmpty, !spaceBefore, joins || closing.contains(character) {
                let afterOpening = pieces[pieces.count - 1].text.last.map(opening.contains) ?? false
                if closing.contains(character) || afterOpening || (!wide && !opening.contains(character)) {
                    pieces[pieces.count - 1].text.append(character)
                    joins = !wide
                    continue
                }
            }
            pieces.append(Piece(text: String(character), spaceBefore: spaceBefore))
            spaceBefore = false
            joins = !wide
        }
        return pieces
    }

    /// Characters a line may break next to without a space.
    private static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value)
    }
}
