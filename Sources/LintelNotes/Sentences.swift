import Foundation

// The note without a language model (spec `2026-12-23-voice-notes`, "The note without Claude"): recognised segments
// become sentences and paragraphs. Pure, no I/O. Nothing is cleaned: fillers and repetitions stay, because these are
// the exact words. Every word of the input is in exactly one sentence, in the order it was said.

/// One word with its times, when the speech model gives them.
public struct SpokenWord: Sendable, Equatable {
    public var text: String
    public var startMs: Int
    public var endMs: Int

    public init(text: String, startMs: Int, endMs: Int) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// One recognised segment. Times are from the start of the recording.
public struct SpokenSegment: Sendable, Equatable {
    public var text: String
    public var startMs: Int
    public var endMs: Int
    /// `nil` when the model has no word times: the segment's time is then shared out by characters.
    public var words: [SpokenWord]?

    public init(text: String, startMs: Int, endMs: Int, words: [SpokenWord]? = nil) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.words = words
    }
}

/// The times of one word of a sentence.
public struct WordTime: Sendable, Equatable {
    public var startMs: Int
    public var endMs: Int
    /// Where the word begins in the sentence's text, in characters.
    public var offset: Int

    public init(startMs: Int, endMs: Int, offset: Int) {
        self.startMs = startMs
        self.endMs = endMs
        self.offset = offset
    }
}

public struct NoteSentence: Sendable, Equatable {
    /// The words joined with one space each.
    public var text: String
    /// Starts at 0 and never goes down.
    public var paragraph: Int
    public var startMs: Int
    public var endMs: Int
    public var words: [WordTime]

    public init(text: String, paragraph: Int, startMs: Int, endMs: Int, words: [WordTime]) {
        self.text = text
        self.paragraph = paragraph
        self.startMs = startMs
        self.endMs = endMs
        self.words = words
    }
}

public enum SpokenText {
    /// A sentence of more words than this is cut at the comma nearest its middle.
    static let longSentenceWords = 32
    /// A new paragraph starts at the first sentence end after this many characters...
    static let paragraphCharacters = 330
    /// ...or at a pause of at least this long...
    static let pauseMs = 2_000
    /// ...once the paragraph has this many characters.
    static let pausedParagraphCharacters = 120
    static let titleWords = 6

    private struct Word {
        var text: String
        var startMs: Int
        var endMs: Int
    }

    /// Sentences and their paragraphs. The segments are joined first and split afterwards, so a number or a date
    /// that the recording cut in two stays in one sentence.
    public static func sentences(from segments: [SpokenSegment]) -> [NoteSentence] {
        let words = segments.flatMap(Self.words(of:))
        var sentences: [[Word]] = []
        var current: [Word] = []
        for (index, word) in words.enumerated() {
            current.append(word)
            let next = index + 1 < words.count ? words[index + 1].text : nil
            if next == nil || endsSentence(word.text, before: next) {
                sentences.append(current)
                current = []
            }
        }
        return paragraphs(sentences.flatMap(Self.cutLong))
    }

    /// The first six words of the note, or `nil` for a note with no words.
    public static func title(of sentences: [NoteSentence]) -> String? {
        var words: [Substring] = []
        for sentence in sentences {
            words += sentence.text.split(whereSeparator: \.isWhitespace)
            if words.count >= titleWords { break }
        }
        return words.isEmpty ? nil : words.prefix(titleWords).joined(separator: " ")
    }

    // MARK: Words

    private static func words(of segment: SpokenSegment) -> [Word] {
        let tokens = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        if let timed = segment.words, timed.count == tokens.count {
            return zip(tokens, timed).map { Word(text: $0, startMs: $1.startMs, endMs: $1.endMs) }
        }
        // No word times (or they do not match the text, which is what is kept): share the segment's time out by
        // characters, the space after a word included.
        let total = tokens.reduce(0) { $0 + $1.count + 1 } - 1
        let length = max(0, segment.endMs - segment.startMs)
        var at = 0
        return tokens.map { token in
            let start = segment.startMs + length * at / max(1, total)
            let end = segment.startMs + length * (at + token.count) / max(1, total)
            at += token.count + 1
            return Word(text: token, startMs: start, endMs: end)
        }
    }

    // MARK: Sentence ends

    /// Abbreviations that end with a full stop and do not end a sentence (Polish and English), lower case, without
    /// the last stop. A missed one only cuts a sentence in two; no word is lost either way.
    private static let abbreviations: Set<String> = [
        "np", "itp", "itd", "tzn", "tj", "tzw", "m.in", "ul", "al", "os", "pl", "godz", "min", "sek", "dr", "mgr",
        "inż",
        "prof", "hab", "doc", "św", "tys", "mln", "mld", "ok", "wg", "ww", "jw", "nr", "str", "tel", "pkt", "ust",
        "art", "zob", "por", "ds", "ws", "dot", "r", "s", "t", "e.g", "i.e", "mr", "mrs", "ms", "vs", "approx", "dept",
        "inc", "ltd", "st", "jr", "sr", "a.m", "p.m",
    ]

    private static let closers: Set<Character> = ["\"", "'", ")", "]", "»", "”", "’"]
    private static let openers: Set<Character> = ["\"", "'", "(", "[", "«", "„", "“", "‘"]

    static func endsSentence(_ word: String, before next: String?) -> Bool {
        var trimmed = Substring(word)
        while let last = trimmed.last, closers.contains(last) { trimmed = trimmed.dropLast() }
        guard let mark = trimmed.last else { return false }
        if mark == "!" || mark == "?" { return true }
        guard mark == "." || mark == "…" else { return false }
        guard let next else { return true }
        // The recogniser capitalises a new sentence: a small letter after a stop means the sentence goes on.
        if next.drop(while: openers.contains).first?.isLowercase == true { return false }
        if mark == "…" { return true }
        let body = trimmed.dropLast().drop(while: openers.contains)
        // A date or a time said in two parts: "12. 05".
        if !body.isEmpty, body.allSatisfy(\.isNumber), next.first?.isNumber == true { return false }
        // An initial: "J. Kowalski".
        if body.count == 1, body.first?.isUppercase == true { return false }
        return !abbreviations.contains(body.lowercased())
    }

    private static func cutLong(_ sentence: [Word]) -> [[Word]] {
        guard sentence.count > longSentenceWords else { return [sentence] }
        // The index of the last word of the left part.
        let commas = sentence.indices.dropLast().filter { sentence[$0].text.hasSuffix(",") }
        let middle = sentence.count / 2
        guard let cut = commas.min(by: { abs($0 + 1 - middle) < abs($1 + 1 - middle) }) else { return [sentence] }
        return cutLong(Array(sentence[...cut])) + cutLong(Array(sentence[(cut + 1)...]))
    }

    // MARK: Paragraphs

    private static func paragraphs(_ sentences: [[Word]]) -> [NoteSentence] {
        var result: [NoteSentence] = []
        var paragraph = 0
        var length = 0
        var previousEnd: Int?
        for words in sentences {
            guard let first = words.first, let last = words.last else { continue }
            let paused = previousEnd.map { first.startMs - $0 >= pauseMs } ?? false
            if length >= paragraphCharacters || (paused && length >= pausedParagraphCharacters) {
                paragraph += 1
                length = 0
            }
            var offset = 0
            var times: [WordTime] = []
            for word in words {
                times.append(WordTime(startMs: word.startMs, endMs: word.endMs, offset: offset))
                offset += word.text.count + 1
            }
            let text = words.map(\.text).joined(separator: " ")
            length += (length == 0 ? 0 : 1) + text.count
            result.append(
                NoteSentence(
                    text: text, paragraph: paragraph, startMs: first.startMs, endMs: max(first.startMs, last.endMs),
                    words: times))
            previousEnd = last.endMs
        }
        return result
    }
}
