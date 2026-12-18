import Foundation
import LintelKit

/// Whom a few words of one line are for: "Oli jednak nie wyślę", "to Ola", "send Ola the report". Somebody who is only
/// called ("Ola, wyślę ofertę"), who asked for it, who does it instead ("jednak wyśle Ola") or whom somebody talked to
/// ("po rozmowie z Olą", "after talking to Ola") is not who it is for. In Polish the case says it, in English the word
/// before the name. Pure.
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
    /// A mail or a message: "z Olą" and "with Ola" is company, unless the verb shares. An event is with its guests.
    private let isSent: Bool
    private let isEvent: Bool
    /// The words of a statement with a verb that shares, found once: a name is looked up here.
    private let shared: Set<Int>

    init(words: [Word], isEnglish: Bool, kind: ActionKind? = nil) {
        self.words = words
        isSent = kind == .mail || kind == .message
        isEvent = kind == .event
        // A short meeting, or one in two languages, does not say it for every line.
        self.isEnglish = isEnglish || words.contains { Self.englishWords.contains($0.text) }
        shared = isSent ? Self.sharedWords(of: words) : []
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
    ///
    /// `listed`: whom the model says. Of several people only those it lists count, with the list they are said in
    /// ("Tomkowi i Oli"); when it lists none of them, all do.
    func recipients(among people: [[String]], listed: [[String]] = []) -> Set<Int> {
        let places = recipientPlaces(of: people)
        let all = Self.people(at: places)
        let confirmed = all.filter { person in listed.contains { ActionNames.areSame($0, people[person]) } }
        if confirmed.isEmpty { return all }
        let said = inOneList(with: Set(confirmed.flatMap { places[$0] }), of: Set(places.joined()))
        return all.filter { !places[$0].isDisjoint(with: said) }
    }

    /// Those of `people` a promise made in the words `quote` is for: named in these words or after them in their clause,
    /// before them with no conjunction between ("Oli jutro | wyślę ofertę", but not "obiecałam Oli i | wyślę ofertę"),
    /// or alone in the clause after them ("…, ale Oli"). Somebody named elsewhere in the sentence is only spoken about.
    /// These words begin in the clause of the quote.
    func recipients(among people: [[String]], ofPromise quote: Range<Int>) -> Set<Int> {
        let places = recipientPlaces(of: people)
        func isName(_ index: Int) -> Bool { people.contains { isHeard(index, asOneOf: $0) } }

        var end = quote.upperBound
        while end < words.count, !words[end].startsClause { end += 1 }
        var next = end
        while next < words.count, next == end || !words[next].startsClause,
            isName(next) || Self.betweenNames.contains(words[next].text) || Self.corrections.contains(words[next].text)
        { next += 1 }
        if next == words.count || words[next].startsClause { end = next }

        var start = quote.lowerBound
        while start > 0, !Self.isConjunction(words, start - 1) { start -= 1 }

        let all = Set(places.joined())
        let said = inOneList(with: all.filter { $0 >= start && $0 < end }, of: all.filter { $0 < end })
        return Self.people(at: places.map { $0.intersection(said) })
    }

    /// Those of `people` whose thing it may be: "oferty Tomka". Whether that is the offer for Tomek, the ending does not
    /// say.
    func owners(among people: [[String]]) -> Set<Int> {
        guard isSent, !isEnglish else { return [] }
        return Self.people(
            at: people.map { person in
                Set(
                    words.indices.filter { index in
                        isHeard(index, asOneOf: person) && words[index].written.hasSuffix("a")
                            && !person.contains(words[index].text) && !Self.otherRoles.contains(lead(of: index).text)
                    })
            })
    }

    /// Those of `people` who are named here at all, in whatever role.
    func mentioned(among people: [[String]]) -> Set<Int> {
        Self.people(at: people.map { person in Set(words.indices.filter { isHeard($0, asOneOf: person) }) })
    }

    /// "Jej", "do niego", "she", "której": somebody named before, and the words do not say who.
    var hasPronoun: Bool {
        words.contains { Self.pronouns.contains($0.text) || !isEnglish && Self.polishPronouns.contains($0.text) }
    }

    /// Those of `people` the thing itself is for or about: "ofertę dla Oli", "the report for Ola".
    func subjects(among people: [[String]]) -> Set<Int> {
        Set(
            people.indices.filter { person in
                words.indices.contains { index in
                    ["dla", "o", "for", "about"].contains(lead(of: index).text)
                        && isHeard(index, asOneOf: people[person])
                }
            })
    }

    /// Where each of `people` is named as a recipient.
    private func recipientPlaces(of people: [[String]]) -> [Set<Int>] {
        var places = Array(repeating: Set<Int>(), count: people.count)
        var lastRecipient: Int?
        for index in words.indices {
            let heard = people.indices.filter { isHeard(index, asOneOf: people[$0]) }
            guard !heard.isEmpty,
                continuesList(index, after: lastRecipient)
                    || isRecipient(index, names: heard.flatMap { people[$0] })
            else { continue }
            lastRecipient = index
            for person in heard { places[person].insert(index) }
        }
        return places
    }

    /// The people who are somewhere, as places in the list, without those of whom less was said than of another there.
    private static func people(at places: [Set<Int>]) -> Set<Int> {
        Set(
            places.indices.filter { person in
                !places[person].isEmpty && !places.contains { $0.isStrictSuperset(of: places[person]) }
            })
    }

    /// These of the `places`, and those joined with them by nothing but "i", "and" or a comma.
    private func inOneList(with some: Set<Int>, of places: Set<Int>) -> Set<Int> {
        var result = some
        var last: Int?
        func join(_ index: Int) {
            if let last, result.contains(last),
                words[min(last, index) + 1..<max(last, index)].allSatisfy({ Self.betweenNames.contains($0.text) })
            {
                result.insert(index)
            }
            last = index
        }
        let ordered = places.sorted()
        ordered.forEach(join)
        last = nil
        ordered.reversed().forEach(join)
        return result
    }

    private func isHeard(_ index: Int, asOneOf names: [String]) -> Bool {
        names.contains { isHeard(index, as: $0) }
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
        let (before, place) = lead(of: index)
        let isShared = shared.contains(index)
        if (place.map { isTalk(before: $0) } ?? false) || isSent && !isShared && Self.company.contains(before) {
            return false
        }
        if isEnglish {
            // "Ola's report" is a report, not Ola.
            let isOwner = index + 1 < words.count && words[index + 1].text == "s" && !words[index + 1].startsClause
            return !isOwner && Self.englishLeads.contains(before)
        }
        // "Obiecałam Tomkowi, że…": whom it was said to.
        if index + 1 < words.count, words[index + 1].written == "że" { return false }
        if Self.polishLeads.contains(before) { return true }
        if Self.otherRoles.contains(before) { return false }
        // Who is called or does it: "Ola", "Olu", "Tomku". Nothing but an ending tells "Olą" from "Ola".
        guard !names.contains(word.text) || word.written.hasSuffix("ą") || word.written.hasSuffix("ę") else {
            return false
        }
        // A thing is sent to somebody in the dative, which has none of these endings: "Tomka", "Olą", "Tomkiem".
        // Something is shared "z Tomkiem i Olą".
        if isSent, let last = word.written.last, (isShared ? "aę" : "aąęm").contains(last) { return false }
        return !word.text.hasSuffix("u") && !word.text.hasSuffix("o")
    }

    /// The word before it in the same clause, over "the" and "pan", and its place.
    private func lead(of index: Int) -> (text: String, place: Int?) {
        var index = index
        while index > 0, !words[index].startsClause {
            index -= 1
            // "Że" is not "ze": it begins another clause.
            if words[index].written == "że" { break }
            if !Self.articles.contains(words[index].text) { return (words[index].text, index) }
        }
        return ("", nil)
    }

    /// "Podzielę się raportem z Olą", "z Olą nie podzielę się…", "share the report with Ola": whom the verb of the same
    /// statement reaches, not "byłam z Olą i podzielę się…" or "share the report and I met with Ola".
    private static func sharedWords(of words: [Word]) -> Set<Int> {
        var result: Set<Int> = []
        var start = 0
        var hasVerb = false
        for index in words.indices {
            hasVerb = hasVerb || isSharing(words, index)
            let next = index + 1
            guard
                next == words.count
                    || (words[next].startsClause || isConjunction(words, index)) && !isListed(words[next])
            else { continue }
            if hasVerb { result.formUnion(start..<next) }
            (start, hasVerb) = (next, false)
        }
        return result
    }

    /// After a comma or "and": one more name, "z Tomkiem, Olą i z Basią".
    private static func isListed(_ word: Word) -> Bool {
        company.contains(word.text) || word.isCapitalised && word.text != "i"
    }

    /// A verb whose "with" or "z" names whom it reaches. What was done before is no promise: "podzieliłam się",
    /// "shared", "got in touch", and neither is "the follow-up".
    private static func isSharing(_ words: [Word], _ index: Int) -> Bool {
        let word = words[index].text
        return switch word {
        case "follow": index == 0 || !articles.contains(words[index - 1].text)
        case "touch": index > 1 && words[index - 2].text != "got"
        default: share.contains(word) || word.hasPrefix("podziel") && !word.hasPrefix("podzielil")
        }
    }

    /// What stands here begins another statement: "i", "więc", "because". "I tak" only says "anyway", and a capital "I"
    /// after other words is the English one.
    private static func isConjunction(_ words: [Word], _ index: Int) -> Bool {
        if words[index].isCapitalised { return false }
        if words[index].text == "i", index + 1 < words.count, words[index + 1].text == "tak" { return false }
        return words[index].written == "że" || conjunctions.contains(words[index].text)
    }

    /// The word at `place` belongs to the one before it: "rozmawiałam | z", "talking | to", "thanks | to". An event can
    /// be the talk itself, and then the verb is promised or denied: "I won't talk | to".
    private func isTalk(before place: Int) -> Bool {
        guard place > 0, !words[place].startsClause else { return false }
        let word = words[place - 1].text
        if isEvent, Self.talkToCome.contains(word) {
            var before = place - 1
            while before > 0, place - before < 4, !words[before].startsClause, !Self.isConjunction(words, before - 1) {
                before -= 1
                if Self.promised.contains(words[before].text) { return false }
            }
        }
        return switch words[place].text {
        case "z", "ze": word == "rozmowie" || word.hasPrefix("rozmawia")
        // "The talk with Ola" can be the event itself.
        case "with": word != "talk" && Self.talk.contains(word)
        case "to": Self.talk.contains(word)
        default: false
        }
    }

    private static let articles: Set<String> = [
        "the", "a", "an", "our", "my", "mr", "mrs", "ms", "dr", "pan", "pana", "panu", "panem", "pani", "pania",
    ]
    private static let polishLeads: Set<String> = ["do", "dla", "z", "ze"]
    /// Before a name these make it something else than whom it is for: "od Oli", "u Oli".
    private static let otherRoles: Set<String> = ["od", "o", "u", "przez", "po", "przed", "bez", "wedlug", "dzieki"]
    private static let company: Set<String> = ["z", "ze", "with"]
    private static let talk: Set<String> = [
        "talk", "talked", "talking", "speak", "speaking", "spoke", "spoken", "say", "said", "thanks",
    ]
    /// Between two names of one list, and before the first one.
    private static let betweenNames = polishLeads.union(articles).union([
        "i", "oraz", "ani", "and", "or", "to", "for", "with",
    ])
    /// Before a name that alone corrects whom the words before it are for.
    private static let corrections: Set<String> = ["ale", "tylko", "but", "only"]
    private static let conjunctions: Set<String> = ["i", "wiec", "bo", "dlatego", "and", "so", "because", "that"]
    private static let share: Set<String> = [
        "share", "sharing", "following", "dziele", "dzielic", "kontaktowac", "skontaktowac", "skontaktuje",
    ]
    /// The forms of talking that can be what is promised, unlike "talked" and "rozmawiałam".
    private static let talkToCome: Set<String> = ["talk", "talking", "speak", "speaking", "rozmawiac"]
    private static let pronouns: Set<String> = [
        "jej", "niej", "nia", "jemu", "niemu", "niego", "mu", "nim", "im", "nich", "nimi", "her", "him", "them",
        "ona", "oni", "ktora", "ktory", "ktorej", "ktorego", "ktoremu", "ktorym", "ktorzy", "ktorych", "ktorymi",
        "she", "he", "they", "who", "whom",
    ]
    /// In English these are other words.
    private static let polishPronouns: Set<String> = ["on", "one"]
    private static let promised: Set<String> = ["nie", "bede", "t", "not", "ll", "will"]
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
