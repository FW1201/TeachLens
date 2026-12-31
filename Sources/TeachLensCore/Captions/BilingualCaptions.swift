import AppKit
import AVFoundation
import CoreMedia
import Speech

/// One recognised word (or Chinese character) with its place in the audio.
struct SpokenWord: Equatable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
    var confidence: Double

    var middle: TimeInterval { (start + end) / 2 }
}

/// Names teachers say often. Most are no ordinary words, so the dictionary
/// doesn't know them and the models split or misspell them.
enum SpokenNames {
    static let all = ["Google", "Gmail", "PowerPoint", "YouTube", "Canva", "iPad", "iPhone", "PDF",
                      "JavaScript", "Instagram", "Facebook", "Moodle", "GitHub"] + ai
    /// AI companies, models, tools and terms.
    static let ai = ["AI", "Claude", "Claude Code", "Anthropic", "ChatGPT", "OpenAI", "GPT", "Codex", "Sora",
                     "Gemini", "Antigravity", "NotebookLM", "Copilot", "Perplexity", "DeepSeek", "Grok", "Llama", "Ollama",
                     "Mistral", "Qwen", "Midjourney", "Suno", "Hugging Face", "Stable Diffusion",
                     "LLM", "API", "MCP"]

    /// Names the models hear as several words, or as another one.
    private static let phrases: [(heard: [String], name: String)] = [
        (["chat", "gpt"], "ChatGPT"), (["open", "ai"], "OpenAI"), (["notebook", "lm"], "NotebookLM"),
        (["co", "pilot"], "Copilot"), (["anti", "gravity"], "Antigravity"), (["deep", "seek"], "DeepSeek"),
        (["mid", "journey"], "Midjourney"), (["git", "hub"], "GitHub"), (["hugging", "face"], "Hugging Face"),
        (["stable", "diffusion"], "Stable Diffusion"),
        (["claude", "code"], "Claude Code"), (["cloud", "code"], "Claude Code"),
    ] + ["quad", "kad", "cot", "clod", "clawed", "could", "court"].map { ([$0, "code"], "Claude Code") }
    /// Spellings that are no words and mean one name.
    private static let misheard = ["clod": "Claude", "claud": "Claude", "clourd": "Claude", "cload": "Claude",
                                   "clogcode": "Claude Code", "clodcode": "Claude Code", "cloudcode": "Claude Code",
                                   "claudecode": "Claude Code", "cocode": "Claude Code", "clocode": "Claude Code",
                                   "cloccode": "Claude Code", "clockcode": "Claude Code", "clacode": "Claude Code",
                                   "kodaks": "Codex", "codax": "Codex", "coldax": "Codex", "coldex": "Codex",
                                   "grock": "Grok", "geminar": "Gemini", "jamina": "Gemini", "jemina": "Gemini",
                                   "nobook": "Notebook", "crome": "Chrome"]

    private static let exact: [String: String] = Dictionary(
        all.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }).merging(misheard) { first, _ in first }

    /// The name written right, when `word` is one, whatever its capitals.
    static func name(_ word: String) -> String? { exact[word.lowercased()] }

    /// A name `word`, which is in no dictionary, nearly spells.
    static func near(_ word: String) -> String? {
        guard word.count >= 5 else { return nil }
        return all.first { $0.count >= 5 && EnglishSpelling.distance($0, word) <= ($0.count >= 8 ? 2 : 1) }
    }

    /// Through a loudspeaker "Claude" sounds like one of these to the Chinese
    /// model and like one of those to the English one. Someone who really says
    /// "court" is heard by both, so a name needs a word from each.
    static func isClaude(chinese: String, english: String) -> Bool {
        let word = chinese.lowercased()
        return (word.hasPrefix("cl") || ["court", "could", "coud", "cor", "cord", "core", "car"].contains(word))
            && ["quad", "kad", "cot", "clod", "clawed", "flawed", "klaud", "claude"].contains(english.lowercased())
    }

    /// Whether both start with the same sound.
    static func soundsAlike(_ one: String, _ other: String) -> Bool {
        func sound(_ word: String) -> Character? {
            word.lowercased().first.map { ["j": "g", "k": "c", "q": "c"][$0] ?? $0 }
        }
        return sound(one) == sound(other)
    }

    /// Small Chinese words between names that were heard as English ones:
    /// "Google the Antigravity" is "Google 的 Antigravity", "OpenAI Hi
    /// Anthropic" is "OpenAI 和 Anthropic".
    static func tidied(_ words: [String], after last: Character?) -> [String] {
        func isName(_ index: Int) -> Bool { words.indices.contains(index) && name(BilingualMerge.bare(words[index])) != nil }
        return words.enumerated().compactMap { index, word in
            guard isName(index + 1) else { return word }
            let bare = BilingualMerge.bare(word).lowercased()
            if index == 0, last == "的", ["the", "de", "te", "da", "death", "deth"].contains(bare) { return nil }
            guard isName(index - 1) else { return word }
            if ["the", "de", "te"].contains(bare) { return "的" }
            return ["hi", "he", "ha", "her"].contains(bare) ? "和" : word
        }
    }

    /// Puts names that were heard in pieces back together.
    static func joined(_ words: [SpokenWord]) -> [SpokenWord] {
        var result: [SpokenWord] = []
        var index = 0
        while index < words.count {
            let phrase = phrases.first { phrase in
                index + phrase.heard.count <= words.count && phrase.heard.indices.allSatisfy {
                    BilingualMerge.bare(words[index + $0].text).lowercased() == phrase.heard[$0]
                        && ($0 == 0 || words[index + $0].start - words[index + $0 - 1].end < 0.4)
                }
            }
            if let phrase {
                let parts = words[index..<index + phrase.heard.count]
                result.append(SpokenWord(text: phrase.name, start: parts.first!.start, end: parts.last!.end,
                                         confidence: parts.map(\.confidence).max()!))
                index += parts.count
            } else {
                result.append(words[index])
                index += 1
            }
        }
        return result
    }

    /// The same for a finished sentence.
    static func joined(in text: String) -> String {
        phrases.reduce(text) { text, phrase in
            text.replacingOccurrences(of: "(?i)(?<![A-Za-z])" + phrase.heard.joined(separator: "[ -]+") + "(?![A-Za-z])",
                                      with: phrase.name, options: .regularExpression)
        }
    }
}

/// Joins what a Chinese and an English model heard in the same audio. The
/// Chinese model hears whole mixed sentences but misspells the English words;
/// the English model spells them, and turns the Chinese into nonsense. So the
/// Chinese sentence is kept, and only its English parts are looked at again.
struct BilingualMerge {
    /// True for a correctly spelled English word.
    var isWord: (String) -> Bool
    /// The likely spelling of a misspelled word, or the right capitals of a name.
    var correction: (String) -> String?

    func text(chinese: [SpokenWord], english heard: [SpokenWord]) -> String {
        let english = SpokenNames.joined(heard)
        var used: Set<TimeInterval> = []
        var result = ""
        var index = 0
        while index < chinese.count {
            guard Self.isLatin(chinese[index].text) else {
                Self.append(chinese[index].text, to: &result)
                index += 1
                continue
            }
            var span: [SpokenWord] = []
            while index < chinese.count, Self.isLatin(chinese[index].text) {
                span.append(chinese[index])
                index += 1
            }
            // Room for a word the Chinese model missed, up to its Chinese neighbours.
            let before = index > span.count ? chinese[index - span.count - 1].end - 0.05 : -1
            let after = index < chinese.count ? chinese[index].start + 0.05 : .infinity
            let from = max(before, span[0].start - 0.4), to = min(after, span[span.count - 1].end + 0.4)
            // A word that reaches far into the Chinese is a Chinese syllable: 是 sounds like "should".
            // A name is no Chinese syllable, but its time may include the Chinese around it.
            let length = span[span.count - 1].end - span[0].start
            let candidates = english.filter { word in
                let shared = min(word.end, to) - max(word.start, from)
                if SpokenNames.name(Self.bare(word.text)) != nil {
                    guard shared >= (word.end - word.start) * 0.7 || shared >= length * 0.5 else { return false }
                    // A name spread over a long time may belong to another place.
                    let fits = word.end - word.start < 1.4
                        || span.contains { SpokenNames.soundsAlike(Self.bare($0.text), Self.bare(word.text)) }
                    return fits && shared > 0.1 && used.insert(word.start).inserted
                }
                return shared >= (word.end - word.start) * 0.7 && word.middle > from && word.middle < to
            }
            var words = SpokenNames.tidied(better(of: span, english: candidates), after: result.last)
            // Between Chinese words it is the text for an AI, not the dance.
            if words.count == 1, Self.bare(words[0]).lowercased() == "prom", span.count < chinese.count {
                words[0] = words[0].replacingOccurrences(of: "(?i)prom", with: "prompt", options: .regularExpression)
            }
            for word in words { Self.append(word, to: &result) }
        }
        // "Meet" after "Google" is heard as a Chinese or English syllable.
        for wrong in ["Google Me", "Google me", "Google Mit", "Google mit", "Google meat"] where result.contains(wrong) {
            result = result.replacingOccurrences(of: "\\b\(wrong)\\b(?! [A-Za-z])", with: "Google Meet",
                                                 options: .regularExpression)
        }
        return Self.taiwanese(SpokenNames.joined(in: result))
    }

    /// The spelling to show for one run of English inside the sentence.
    private func better(of span: [SpokenWord], english: [SpokenWord]) -> [String] {
        // "B" in "the answer is B" is a letter, not "be".
        if span.count == 1, Self.bare(span[0].text).count == 1 { return [span[0].text] }
        let from = span[0].start - 0.15, to = span[span.count - 1].end + 0.1
        let english = english.map { word in
            guard span.contains(where: { SpokenNames.isClaude(chinese: Self.bare($0.text), english: Self.bare(word.text)) }) else { return word }
            // Two models that hear the same sound are surer than either of them.
            return SpokenWord(text: "Claude", start: word.start, end: word.end, confidence: max(word.confidence, 0.4))
        }
        var heard = english.filter { word in
            if SpokenNames.name(Self.bare(word.text)) != nil { return word.confidence >= 0.15 }
            // Nobody takes that long for a word: it is Chinese the model gave up on.
            guard word.end - word.start < 1.4 else { return false }
            // Chinese syllables sound like English words; at the edges only a
            // word the model is sure of counts.
            let inside = word.middle > from && word.middle < to
            let bare = Self.bare(word.text)
            // Both models heard nearly the same letters: "prom" and "prompt".
            let alike = inside && span.contains { Self.isAlike(Self.bare($0.text), bare) }
            return word.confidence >= (alike ? 0.15 : inside ? 0.3 : 0.7) && isWord(bare)
        }
        // 的, 案 and 是 sound like "the", "and" and "she".
        let small: Set<String> = ["the", "and", "a", "an", "of", "to", "in", "she"]
        func isStray(_ word: SpokenWord?) -> Bool {
            word.map { $0.confidence < 0.75 && small.contains(Self.bare($0.text).lowercased()) } ?? false
        }
        while isStray(heard.first) { heard.removeFirst() }
        while isStray(heard.last) { heard.removeLast() }
        // Keep the 和 that the English model skipped between two names.
        for word in span where word.confidence < 0.6 && ["hi", "he", "ha", "her"].contains(Self.bare(word.text).lowercased()) {
            guard let next = heard.firstIndex(where: { $0.start > word.middle }), next > 0, heard[next - 1].end < word.end,
                  SpokenNames.name(Self.bare(heard[next].text)) != nil,
                  SpokenNames.name(Self.bare(heard[next - 1].text)) != nil else { continue }
            heard.insert(word, at: next)
        }
        // A word heard for part of the time can't stand in for all of it. The
        // Chinese model counts the silence around a word, so half is enough.
        let spoken = span.reduce(0) { $0 + $1.end - $1.start }
        let covered = heard.reduce(0) { $0 + $1.end - $1.start }
        let completes = heard.count == 1 && span.count == 1 && Self.isAlike(Self.bare(span[0].text), Self.bare(heard[0].text))
        // The Chinese model is surer of its English than it should be.
        let sure = heard.allSatisfy { $0.confidence >= 0.7 || SpokenNames.name(Self.bare($0.text)) != nil }
        // Unless it is a real word it heard clearly: "code", not "called".
        let clear = span.allSatisfy { $0.confidence >= 0.7 && isWord(Self.bare($0.text)) }
        let named = heard.contains { SpokenNames.name(Self.bare($0.text)) != nil }
        if covered >= spoken * (sure ? 0.25 : 0.45) || completes,
           completes || score(heard) > score(span) * (named ? 0.4 : clear ? 1 : 0.55) {
            var words = heard.map { word in
                let bare = Self.bare(word.text)
                return correction(bare) ?? bare
            }
            // Punctuation comes from the sentence, not from the English guess.
            words[words.count - 1] += Self.trailingPunctuation(span[span.count - 1].text)
            return words
        }
        return span.map { word in
            let bare = Self.bare(word.text)
            guard let better = correction(bare), better != bare else { return word.text }
            return word.text.replacingOccurrences(of: bare, with: better)
        }
    }

    /// How sure the model was; a word that doesn't exist counts for little.
    private func score(_ words: [SpokenWord]) -> Double {
        guard !words.isEmpty else { return 0 }
        return words.reduce(0) { $0 + $1.confidence * (isWord(Self.bare($1.text)) || SpokenNames.name(Self.bare($1.text)) != nil ? 1 : 0.3) } / Double(words.count)
    }

    /// `long` starts like `short` and only goes on.
    static func isAlike(_ short: String, _ long: String) -> Bool {
        (short.count >= 4 || short.lowercased() == "cod") && long.count > short.count && long.count <= short.count + 3 && long.lowercased().hasPrefix(short.lowercased())
    }

    static func isLatin(_ text: String) -> Bool {
        guard let first = text.first(where: { $0.isLetter }) else { return false }
        return first.isASCII
    }

    private static func isPunctuation(_ character: Character) -> Bool {
        character.isPunctuation || character.isWhitespace
    }

    static func bare(_ text: String) -> String {
        var part = Substring(text)
        while let last = part.last, isPunctuation(last) { part.removeLast() }
        while let first = part.first, isPunctuation(first) { part.removeFirst() }
        return String(part)
    }

    private static func trailingPunctuation(_ text: String) -> String {
        String(text.reversed().prefix { isPunctuation($0) }.reversed()).trimmingCharacters(in: .whitespaces)
    }

    /// Adds a piece with a space next to English words only.
    private static func append(_ piece: String, to result: inout String) {
        let text = piece.trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return }
        if let last = result.last, !isPunctuation(first), last.isASCII || first.isASCII, !last.isWhitespace,
           last.isLetter || last.isNumber || ",.!?;:".contains(last),
           !(last.isNumber && first.isNumber) {
            result += " "
        }
        result += text
    }

    /// The model writes 迴 for every 回; Taiwan keeps it for a few words. It
    /// also mixes in characters Taiwan writes otherwise.
    static func taiwanese(_ original: String) -> String {
        var text = original
        for (wrong, right) in [("裏麵", "裡面"), ("裏", "裡"), ("賬", "帳"), ("復習", "複習"), ("寫程序", "寫程式")] {
            text = text.replacingOccurrences(of: wrong, with: right)
        }
        guard text.contains("迴") else { return text }
        let keep: Set<String> = ["迴圈", "迴路", "迴避", "迴旋", "迴轉", "迴響", "迴盪", "迴廊", "迴歸", "迴紋"]
        let before: Set<Character> = ["輪", "巡", "迂", "遞"]
        let characters = Array(text)
        return String(characters.enumerated().map { index, character in
            guard character == "迴" else { return character }
            if index > 0, before.contains(characters[index - 1]) { return character }
            if index + 1 < characters.count, keep.contains(String([character, characters[index + 1]])) { return character }
            return "回"
        })
    }
}

/// English spelling from the Mac's own dictionary, remembered between results.
@MainActor
final class EnglishSpelling {
    static let shared = EnglishSpelling()
    private var words: [String: Bool] = [:]
    private var corrections: [String: String?] = [:]

    func isWord(_ word: String) -> Bool {
        if let known = words[word] { return known }
        let range = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false,
                                                        inSpellDocumentWithTag: 0, wordCount: nil)
        let good = !word.isEmpty && range.length == 0
        if words.count > 4000 { words.removeAll() }
        words[word] = good
        return good
    }

    func correction(_ word: String) -> String? {
        if let known = corrections[word] { return known }
        let best = findCorrection(word)
        if corrections.count > 4000 { corrections.removeAll() }
        corrections[word] = .some(best)
        return best
    }

    private func findCorrection(_ word: String) -> String? {
        if let name = SpokenNames.name(word) { return name }
        if !isWord(word.lowercased()), let name = SpokenNames.near(word) { return name }
        guard !isWord(word), word.count >= 4 else { return nil }
        // "th" and "ph" are heard as "f": "empafize" is "empathize".
        for sound in ["th", "ph"] {
            let other = word.replacingOccurrences(of: "f", with: sound)
            if other != word, isWord(other) { return other }
        }
        let guesses = NSSpellChecker.shared.guesses(
            forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: "en",
            inSpellDocumentWithTag: 0) ?? []
        return Self.best(of: guesses, for: word)
    }

    /// The closest guess. Models drop letters more often than they add them, so
    /// of two equally close ones the longer is taken: "aray" is "array", not "away".
    nonisolated static func best(of guesses: [String], for word: String) -> String? {
        func rank(_ guess: String) -> (Int, Int, Int) {
            (guess.first?.lowercased() == word.first?.lowercased() ? 0 : 1, distance(guess, word), -guess.count)
        }
        return guesses.filter { isClose($0, to: word) }.min { rank($0) < rank($1) }
    }

    /// Same first letter, at most two letters different, or only a missing space.
    nonisolated static func isClose(_ guess: String, to word: String) -> Bool {
        guard !guess.contains("-") else { return false }
        if guess.contains(" ") { return guess.replacingOccurrences(of: " ", with: "").lowercased() == word.lowercased() }
        let sameStart = guess.first?.lowercased() == word.first?.lowercased()
        return distance(guess, word) <= (sameStart ? 2 : 1)
    }

    /// Letters to change, add or remove, whatever their case.
    nonisolated static func distance(_ one: String, _ other: String) -> Int {
        let a = Array(one.lowercased()), b = Array(other.lowercased())
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var previous = row[0]
            row[0] = i + 1
            for j in 0..<b.count {
                let cost = min(row[j + 1] + 1, row[j] + 1, previous + (a[i] == b[j] ? 0 : 1))
                previous = row[j + 1]
                row[j + 1] = cost
            }
        }
        return row[b.count]
    }

    var merge: BilingualMerge {
        BilingualMerge(isWord: { word in MainActor.assumeIsolated { EnglishSpelling.shared.isWord(word) } },
                       correction: { word in MainActor.assumeIsolated { EnglishSpelling.shared.correction(word) } })
    }
}

/// Cuts what a model returns into English words and single Chinese characters.
/// A piece may be half a word, one word or a whole mixed phrase.
struct SpokenWordBuilder {
    private(set) var words: [SpokenWord] = []
    /// The last word may go on in the next piece.
    private var open = false

    mutating func add(_ text: String, start: TimeInterval, end: TimeInterval, confidence: Double) {
        let characters = Array(text)
        guard !characters.isEmpty else { return }
        let step = max(0, end - start) / Double(characters.count)
        for (index, character) in characters.enumerated() {
            let from = start + step * Double(index), to = from + step
            if character.isWhitespace {
                open = false
            } else if character.isPunctuation, !words.isEmpty, character != "'" {
                words[words.count - 1].text.append(character)
                open = false
            } else if character.isASCII, open {
                words[words.count - 1].text.append(character)
                words[words.count - 1].end = to
                words[words.count - 1].confidence = min(words[words.count - 1].confidence, confidence)
            } else {
                words.append(SpokenWord(text: String(character), start: from, end: to, confidence: confidence))
                open = character.isASCII
            }
        }
    }
}

/// The sound of one sentence, in the format the speech models want.
struct SentenceAudio: @unchecked Sendable {
    // The buffers are never written to again.
    var buffers: [AVAudioPCMBuffer] = []

    var frames: Int { buffers.reduce(0) { $0 + Int($1.frameLength) } }

    /// Which buffer starts the next sentence: the quietest place near the end,
    /// so that a word someone just began isn't cut in two.
    static func quietest(_ levels: [Double], within count: Int) -> Int {
        guard levels.count > 2 else { return levels.count }
        let first = max(1, levels.count - count)
        var best = levels.count, lowest = Double.infinity
        for index in first..<levels.count {
            let around = levels[index - 1] + levels[index] + (index + 1 < levels.count ? levels[index + 1] : levels[index])
            // Between equally quiet places the later one keeps more context.
            if around <= lowest { (best, lowest) = (index, around) }
        }
        return best
    }

    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum = 0.0
        if let samples = buffer.int16ChannelData?[0] {
            for i in 0..<count { sum += abs(Double(samples[i])) / 32768 }
        } else if let samples = buffer.floatChannelData?[0] {
            for i in 0..<count { sum += abs(Double(samples[i])) }
        }
        return sum / Double(count)
    }
}

/// Notices when a speaker pauses, whatever the noise in the room.
struct PauseDetector: Sendable {
    private var floor = 0.002
    private(set) var quietFor: TimeInterval = 0

    mutating func add(level: Double, duration: TimeInterval) {
        // The floor follows silence at once and noise slowly.
        floor = level < floor ? max(0.0005, level) : min(0.02, floor + (level - floor) * min(1, duration * 0.05))
        quietFor = level > max(0.003, floor * 3) ? 0 : quietFor + duration
    }
}

/// Converts microphone buffers for the live model and keeps the sentence that
/// is being spoken. Called from the audio thread.
@available(macOS 26.0, *)
private final class AnalyzerFeed: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var sentence = SentenceAudio()
    private var hasSpeech = false
    private var pause = PauseDetector()

    init(format: AVAudioFormat) { self.format = format }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        // Another microphone may speak another format.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        let frames = Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 64) else { return }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = buffer
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard error == nil, output.frameLength > 0 else { return }
        sentence.buffers.append(output)
        pause.add(level: SentenceAudio.level(output), duration: Double(output.frameLength) / format.sampleRate)
        input?.yield(AnalyzerInput(buffer: output))
        // Nobody has spoken yet: keep only the last seconds.
        if !hasSpeech, sentence.frames > Int(format.sampleRate * 10) {
            sentence.buffers.removeFirst(sentence.buffers.count / 2)
        }
    }

    func heardSpeech() {
        lock.lock(); defer { lock.unlock() }
        hasSpeech = true
    }

    /// The speaker said something and then paused.
    var sentenceEnded: Bool {
        lock.lock(); defer { lock.unlock() }
        return hasSpeech && pause.quietFor > 0.7
    }

    /// Ends the sentence and sends what came after it to the next live model.
    func next(_ input: AsyncStream<AnalyzerInput>.Continuation?) -> SentenceAudio? {
        lock.lock(); defer { lock.unlock() }
        self.input?.finish()
        self.input = input
        var done: SentenceAudio?
        if hasSpeech {
            let perBuffer = Double(sentence.frames) / Double(max(1, sentence.buffers.count)) / format.sampleRate
            let cut = input == nil ? sentence.buffers.count
                : SentenceAudio.quietest(sentence.buffers.map(SentenceAudio.level), within: Int(1.5 / max(perBuffer, 0.005)))
            done = SentenceAudio(buffers: Array(sentence.buffers[..<cut]))
            sentence.buffers.removeFirst(cut)
        }
        hasSpeech = false
        for buffer in sentence.buffers { input?.yield(AnalyzerInput(buffer: buffer)) }
        return done
    }
}

/// Live recognition of Chinese and English in the same sentence, on this Mac.
///
/// While someone speaks, the Chinese model shows words after about a second.
/// It guesses at the English. When the sentence is done, both models listen to
/// it once more in full, which takes a fraction of a second, and the better
/// text replaces the first one.
@available(macOS 26.0, *)
@MainActor
final class BilingualRecognizer {
    private var feed: AnalyzerFeed?
    private var analyzer: SpeechAnalyzer?
    private var tasks: [Task<Void, Never>] = []
    private var turn = 0
    private var settled = ""
    private var stopped = false

    private let onText: (String) -> Void
    private let onFailure: () -> Void

    init(onText: @escaping (String) -> Void, onFailure: @escaping () -> Void) {
        self.onText = onText
        self.onFailure = onFailure
    }

    private static let chinese = Locale(identifier: "zh-TW"), english = Locale(identifier: "en-US")

    private static func live() -> SpeechTranscriber {
        SpeechTranscriber(locale: chinese, transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    private static func careful(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// `onReady` gets the block that takes microphone buffers; `onDownload` is
    /// called first when macOS has to fetch a language.
    func start(onDownload: @escaping () -> Void,
               onReady: @escaping (@escaping @Sendable (AVAudioPCMBuffer) -> Void) -> Void) {
        tasks.append(Task { [weak self] in
            do {
                let modules = [Self.careful(Self.chinese), Self.careful(Self.english)]
                if let request = try await AssetInventory.assetInstallationRequest(supporting: modules + [Self.live()]) {
                    onDownload()
                    try await request.downloadAndInstall()
                }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
                    throw CocoaError(.featureUnsupported)
                }
                guard let self, !self.stopped else { return }
                let feed = AnalyzerFeed(format: format)
                self.feed = feed
                _ = self.listen()
                onReady { feed.append($0) }
            } catch {
                self?.fail()
            }
        })
    }

    /// Starts a live model for the next sentence and returns the finished one.
    private func listen() -> SentenceAudio? {
        turn += 1
        let turn = turn
        settled = ""
        let transcriber = Self.live()
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let done = feed?.next(input)
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        tasks.removeAll { $0.isCancelled }
        tasks.forEach { $0.cancel() }
        tasks = [
            Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self, self.turn == turn, !self.stopped else { return }
                        self.heard(String(result.text.characters), isFinal: result.isFinal)
                    }
                } catch {
                    if self?.turn == turn { self?.fail() }
                }
            },
            Task { [weak self] in
                do {
                    try await analyzer.start(inputSequence: stream)
                } catch {
                    if self?.turn == turn { self?.fail() }
                }
            },
        ]
        return done
    }

    private func heard(_ text: String, isFinal: Bool) {
        let all = settled + text
        if isFinal { settled = all }
        var words = SpokenWordBuilder()
        words.add(all, start: 0, end: 1, confidence: 1)
        let shown = EnglishSpelling.shared.merge.text(chinese: words.words, english: [])
        guard shown.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        feed?.heardSpeech()
        onText(shown)
    }

    var sentenceEnded: Bool { feed?.sentenceEnded ?? false }

    /// The sentence so far is done. `refined` gets its better text, if any.
    func finishSentence(stopping: Bool = false, refined: @escaping @MainActor (String) -> Void) {
        guard !stopped, let feed else { return }
        let audio = stopping ? feed.next(nil) : listen()
        guard let audio, !audio.buffers.isEmpty else { return }
        Task { @MainActor in
            if let text = try? await Self.text(of: audio), !text.isEmpty { refined(text) }
        }
    }

    /// Both models listen to a whole sentence.
    private static func text(of audio: SentenceAudio) async throws -> String {
        async let first = words(of: audio, locale: chinese)
        async let second = words(of: audio, locale: english)
        let (chinese, english) = try await (first, second)
        return EnglishSpelling.shared.merge.text(chinese: chinese, english: english)
    }

    nonisolated private static func words(of audio: SentenceAudio, locale: Locale) async throws -> [SpokenWord] {
        let transcriber = await careful(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        for buffer in audio.buffers { input.yield(AnalyzerInput(buffer: buffer)) }
        input.finish()
        async let collected: [SpokenWord] = {
            var builder = SpokenWordBuilder()
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    builder.add(String(result.text[run.range].characters), start: range.start.seconds,
                                end: range.end.seconds, confidence: run.transcriptionConfidence ?? 0.5)
                }
            }
            return builder.words
        }()
        if let end = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collected
    }

    private func fail() {
        guard !stopped else { return }
        stop()
        onFailure()
    }

    func stop() {
        stopped = true
        _ = feed?.next(nil)
        tasks.forEach { $0.cancel() }
        tasks = []
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }
}
