import CryptoKit
import Foundation
import LintelKit

/// The Tasks lines of a meeting's notes, and the link from an action to one of them (`ActionTaskRef`). Whoever reads
/// the link back (the notes tab, step 2.5) has to use the same lines and the same hash.
enum ActionTaskLines {
    /// The checklist items of the stored notes in their order, done or not, as plain text: the composers write every
    /// task as one (`NotesMarkdown`). The first is task 1.
    static func lines(in notes: String?) -> [String] {
        guard let notes else { return [] }
        return notes.split(whereSeparator: \.isNewline).compactMap { line in
            guard let match = line.wholeMatch(of: /\s*[-*+]\s+\[[ xX]\]\s+(.+)/) else { return nil }
            return plain(match.1)
        }
    }

    /// The lines the actions are given. Notes a provider wrote may hold up to `NotesListLimits.ceiling.tasks`; the
    /// actions get the first `NotesListLimits.short.tasks`, the most such notes held before. The model on this Mac
    /// had no limit, so its notes are read as they are.
    static func offered(in notes: String?, writtenByProvider: Bool) -> [String] {
        let all = lines(in: notes)
        return writtenByProvider ? Array(all.prefix(NotesListLimits.short.tasks)) : all
    }

    /// The link to the task with this 1-based number, when there is one.
    static func reference(to number: Int, in lines: [String]) -> ActionTaskRef? {
        guard lines.indices.contains(number - 1) else { return nil }
        return ActionTaskRef(ordinal: number, textHash: hash(of: lines[number - 1]))
    }

    /// SHA-256 of the line's plain text. Ticking a task does not change it, another wording does.
    static func hash(of line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Without the marks the notes are written with: `\:` is ":", and `**Anna**` is "Anna". An asterisk that was said
    /// stands escaped, so it stays.
    private static func plain(_ text: Substring) -> String {
        var result = ""
        var isEscaped = false
        for character in text {
            if isEscaped {
                // Only punctuation is ever escaped; any other backslash is text.
                if !character.isPunctuation, !character.isSymbol { result.append("\\") }
                result.append(character)
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character != "*" {
                result.append(character)
            }
        }
        if isEscaped { result.append("\\") }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
