import Foundation

// The exact words of a note as they are read (spec `2026-12-23-voice-notes`, "The note without Claude"): paragraphs
// with the time of their first word, as Markdown that shows every word as it was recognised. Pure, no I/O.

/// One paragraph of the words.
public struct WordsParagraph: Sendable, Equatable {
    /// The sentences of the paragraph, one space between them.
    public var text: String
    /// When its first word was said, from the start of the recording.
    public var startMs: Int

    public init(text: String, startMs: Int) {
        self.text = text
        self.startMs = startMs
    }
}

public enum SpokenWords {
    /// The paragraphs of the sentences, in their order.
    public static func paragraphs(of sentences: [NoteSentence]) -> [WordsParagraph] {
        var result: [WordsParagraph] = []
        var previous: Int?
        for sentence in sentences where !sentence.text.isEmpty {
            if previous == sentence.paragraph, !result.isEmpty {
                result[result.count - 1].text += " " + sentence.text
            } else {
                result.append(
                    WordsParagraph(text: sentence.text, startMs: sentence.words.first?.startMs ?? sentence.startMs))
                previous = sentence.paragraph
            }
        }
        return result
    }

    /// The paragraphs as Markdown, one block each. What was said is never Markdown, so it is escaped where it would
    /// be read as such, and only there: a copy of everyday speech carries no backslash.
    public static func markdown(_ paragraphs: [WordsParagraph]) -> String {
        paragraphs.map { escape($0.text) }.joined(separator: "\n\n")
    }

    /// Works on unicode scalars: a combining mark after a special must not hide it from the escape.
    static func escape(_ paragraph: String) -> String {
        let scalars = Array(paragraph.unicodeScalars)
        var escaped = Set(blockStart(scalars))
        for (index, scalar) in scalars.enumerated() {
            switch scalar {
            // Emphasis, code, links, HTML, strikethrough and the escape itself, wherever they stand.
            case "\\", "`", "*", "_", "[", "]", "<", "~": escaped.insert(index)
            case "&" where startsEntity(scalars, at: index): escaped.insert(index)
            // Links a viewer makes of an address: "scheme://" and "www.".
            case ":" where scalars.dropFirst(index + 1).prefix(2).elementsEqual(["/", "/"]): escaped.insert(index)
            case "." where index >= 3 && scalars[(index - 3)..<index].allSatisfy { $0 == "w" || $0 == "W" }:
                escaped.insert(index)
            default: break
            }
        }
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if escaped.contains(index) { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }

    /// The position of the scalar that would make the paragraph a heading, a quote or a list.
    private static func blockStart(_ scalars: [Unicode.Scalar]) -> [Int] {
        func endsAt(_ index: Int) -> Bool { index >= scalars.count || scalars[index] == " " }
        guard let first = scalars.first else { return [] }
        switch first {
        case ">": return [0]
        case "#":
            let hashes = scalars.prefix { $0 == "#" }.count
            return hashes <= 6 && endsAt(hashes) ? [0] : []
        case "-", "+": return endsAt(1) || scalars[1] == first ? [0] : []
        default:
            let digits = scalars.prefix { ("0"..."9").contains($0) }.count
            guard (1...9).contains(digits), digits < scalars.count, scalars[digits] == "." || scalars[digits] == ")",
                endsAt(digits + 1)
            else { return [] }
            return [digits]
        }
    }

    /// Whether `&` begins a character reference such as `&amp;` or `&#38;`.
    private static func startsEntity(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        var end = index + 1
        if end < scalars.count, scalars[end] == "#" { end += 1 }
        let start = end
        while end < scalars.count, scalars[end].properties.isAlphabetic || ("0"..."9").contains(scalars[end]) {
            end += 1
        }
        return end > start && end < scalars.count && scalars[end] == ";"
    }
}
