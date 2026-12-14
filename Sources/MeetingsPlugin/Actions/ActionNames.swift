import Foundation
import LintelKit

/// Whom a few words of one line are for: "Oli jednak nie wyślę", "to Ola", "send Ola the report". Somebody who is only
/// called ("Ola, wyślę ofertę"), who asked for it or who does it instead ("jednak wyśle Ola") is not who it is for. In
/// Polish the case says it, in English the word before the name. Pure.
struct ActionNames: Sendable, Equatable {
    struct Word: Sendable, Equatable {
        /// Folded, and the same word in lower case as it was said: "Olą" folds to "ola".
        var text: String
        var written: String
        var isCapitalised: Bool
        /// Punctuation, or the beginning of the line, stands before it.
        var startsClause: Bool
    }

    private let words: [Word]
    private let isEnglish: Bool

    init(words: [Word], isEnglish: Bool) {
        self.words = words
        // A short meeting, or one in two languages, does not say it for every line.
        self.isEnglish = isEnglish || words.contains { Self.englishWords.contains($0.text) }
    }

    /// Any text, also the model's own.
    init(text: String) {
        let folded = ActionText.folded(text)
        self.init(
            words: zip(folded.tokens, folded.ranges).map { token, range in
                let written = String(text.unicodeScalars[range])
                return Word(
                    text: token, written: written.lowercased(), isCapitalised: Self.isCapitalised(written),
                    startsClause: false)
            }, isEnglish: false)
    }

    static func isCapitalised(_ word: String) -> Bool {
        word.unicodeScalars.first?.properties.isUppercase == true
    }

    // MARK: Who

    /// Those of `people` (the words of each full name) these words are for, as places in the list. Of two with one first
    /// name, the one whose surname was said too.
    func recipients(among people: [[String]]) -> Set<Int> { find(people, anywhere: false) }

    /// Those of `people` who are named here at all, in whatever role.
    func mentioned(among people: [[String]]) -> Set<Int> { find(people, anywhere: true) }

    /// Those of `people` the thing itself is for or about: "ofertę dla Oli", "the report for Ola".
    func subjects(among people: [[String]]) -> Set<Int> {
        Set(
            people.indices.filter { person in
                words.indices.contains { index in
                    ["dla", "o", "for", "about"].contains(lead(of: index))
                        && people[person].contains { isHeard(index, as: $0) }
                }
            })
    }

    private func find(_ people: [[String]], anywhere: Bool) -> Set<Int> {
        guard !people.isEmpty else { return [] }
        var places = Array(repeating: Set<Int>(), count: people.count)
        var lastRecipient: Int?
        for index in words.indices {
            let heard = people.indices.filter { person in people[person].contains { isHeard(index, as: $0) } }
            guard !heard.isEmpty else { continue }
            let isFor =
                anywhere || continuesList(index, after: lastRecipient)
                || isRecipient(index, names: heard.flatMap { people[$0] })
            guard isFor else { continue }
            lastRecipient = index
            for person in heard { places[person].insert(index) }
        }
        return Set(
            people.indices.filter { person in
                !places[person].isEmpty && !places.contains { $0.isStrictSuperset(of: places[person]) }
            })
    }

    /// "Ale" begins many sentences and is a form of "Ala"; a short word in small letters is no name.
    private func isHeard(_ index: Int, as name: String) -> Bool {
        let word = words[index]
        guard word.text.first == name.first, word.text != "ale" || name == "ale",
            word.isCapitalised
                || name.count > 4 && !ActionGuard.ordinaryNames.contains(name)
        else { return false }
        return isEnglish ? word.text == name : ActionText.isForm(word.text, of: name)
    }

    /// "To Tomek, Ola and Kate": the next name of a list is like the one before it. In Polish each has its case.
    private func continuesList(_ index: Int, after last: Int?) -> Bool {
        guard isEnglish, let last else { return false }
        return last == index - 1 || last == index - 2 && ["and", "or"].contains(words[index - 1].text)
    }

    private func isRecipient(_ index: Int, names: [String]) -> Bool {
        let word = words[index]
        let before = lead(of: index)
        if isEnglish {
            // "Ola's report" is a report, not Ola.
            let isOwner = index + 1 < words.count && words[index + 1].text == "s" && !words[index + 1].startsClause
            return !isOwner && Self.englishLeads.contains(before)
        }
        if Self.polishLeads.contains(before) { return true }
        if Self.otherRoles.contains(before) { return false }
        // Who is called or does it: "Ola", "Olu", "Tomku". Nothing but an ending tells "Olą" from "Ola".
        guard !names.contains(word.text) || word.written.hasSuffix("ą") || word.written.hasSuffix("ę") else {
            return false
        }
        return !word.text.hasSuffix("u") && !word.text.hasSuffix("o")
    }

    /// The word before it in the same clause, over "the" and "pan".
    private func lead(of index: Int) -> String {
        var index = index
        while index > 0, !words[index].startsClause {
            index -= 1
            if !Self.articles.contains(words[index].text) { return words[index].text }
        }
        return ""
    }

    private static let articles: Set<String> = [
        "the", "a", "an", "our", "my", "mr", "mrs", "ms", "dr", "pan", "pana", "panu", "panem", "pani", "pania",
    ]
    private static let polishLeads: Set<String> = ["do", "dla", "z", "ze"]
    /// Before a name these make it something else than whom it is for: "od Oli", "u Oli".
    private static let otherRoles: Set<String> = ["od", "o", "u", "przez", "po", "przed", "bez", "wedlug"]
    /// Words no Polish sentence has.
    private static let englishWords: Set<String> = [
        "the", "ll", "won", "will", "not", "cannot", "going", "it", "send", "for", "with", "and",
    ]
    private static let englishLeads: Set<String> = [
        "to", "for", "with", "send", "sending", "give", "giving", "email", "emailing", "invite", "inviting",
        "write", "message", "assign",
    ]

    // MARK: The same person

    /// "Ola" and "Ola Nowak", "Tomek" and "Tomkowi".
    static func areSame(_ first: [String], _ second: [String]) -> Bool {
        ActionText.couldName(first, second) || ActionText.couldName(second, first)
    }
}
