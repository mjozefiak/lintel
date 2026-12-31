import Foundation

/// Whether one sentence gives a task to somebody else than the one who says it (spec "Detection guard", rule 4):
/// "przypiszę to tobie", "it's yours", "zrobisz to?", "ktoś to założy", "zrobi to Ola". `ActionAssignment` says whom a
/// name in the words gets the task from; this adds what needs no name, and a few forms with the name behind the verb.
///
/// A closed list of Polish and English forms. What it reads as a hand-off never leaves the speaker on the card: the guard
/// puts the one person the words are sure of there, or asks. So a form that may or may not give the task away counts,
/// and "ci" of "wyślę ci" (whom a thing goes to) or the "you" of "how you file it" does not. Pure.
struct ActionHandOff: Sendable {
    struct Word: Sendable, Equatable {
        /// Folded, and the same word in lower case as it was said: "założę" (I) and "założy" (he or she) fold alike.
        var folded: String
        var written: String
        /// Punctuation, or the start of the sentence, stands before it.
        var startsClause: Bool
        var startsSentence: Bool
    }

    /// The words of the sentences the quote is in.
    let words: [Word]
    /// The quote among `words`.
    let quote: Range<Int>
    let isEnglish: Bool

    struct Found: Sendable, Equatable {
        /// The one who is spoken to.
        var isListener = false
        /// Where the words that speak to them stand, to hold a call by name against their sentence.
        var listenerAt: [Int] = []
        /// The listener is told or asked to do something, not given it: a question of this kind proves nothing.
        var isListenerTold = false
        /// Somebody the words do not tell: more than one listener, "ktoś", "him", "they".
        var isSomebody = false
    }

    // MARK: Without a name

    /// A verb of doing or asking is read in the quote only, for the sentence may hold another task. Giving the task away
    /// is read in the whole sentence, outside the quote only when it says "it": "…i przypiszę je tobie".
    var found: Found {
        var found = Found()
        for index in words.indices where !isSupposed(index) && !isDenied(index) {
            var isSpokenTo = false
            if isAssigning(index) || isGiving(index) {
                let clause = clause(around: index)
                guard quote.contains(index) || refersBack(in: clause), !isAboutNews(clause) else { continue }
                isSpokenTo = readReceiver(of: index, in: clause, into: &found)
            }
            if isOwnedByListener(index) { isSpokenTo = true }
            if quote.contains(index) {
                if isToldToSeveral(index) || isDoneBySomebody(index) { found.isSomebody = true }
                if isToldToListener(index) { (isSpokenTo, found.isListenerTold) = (true, true) }
            }
            if isSpokenTo {
                found.isListener = true
                found.listenerAt.append(index)
            }
        }
        return found
    }

    // MARK: With a name

    /// Forms `ActionAssignment` does not know that give the thing away whatever else is said: "Witkowi przypiszę",
    /// "it's Ola's", "I'd like Ola to file it", "po stronie Oli", "zostawiam to Oli". `isNominative`: the word is the
    /// name as it is in the label.
    func gives(to name: Range<Int>, isNominative: Bool) -> Bool {
        guard name.lowerBound >= 0, name.upperBound <= words.count, !isSupposed(name.lowerBound) else { return false }
        let before = word(name.lowerBound - 1)
        let after = word(name.upperBound)
        if !isNominative, !isEnglish, isGivenBeforeTheVerb(name) { return true }
        // "I'd like Ola to file it".
        if ["like", "want", "need"].contains(before), after == "to",
            ActionAssignment.isEnglishTaskVerb(word(name.upperBound + 1))
        {
            return true
        }
        // "It's Ola's", "that one is Ola's job".
        if after == "s", ["is", "s"].contains(before),
            endsClause(name.upperBound + 1) || Self.ownedThings.contains(word(name.upperBound + 1))
        {
            return true
        }
        // "Po stronie Oli", "należy do Oli", "to działka Oli".
        if ["stronie", "glowie", "dzialka", "broszka"].contains(before) { return true }
        if before == "do", word(name.lowerBound - 2) == "nalezy" { return true }
        return isLeft(to: name)
    }

    /// What somebody is said to do or to have: "Ola takes it", "Ola is on it", "that sits with Ola", "over to Ola",
    /// "Ola wzięła to". Beside the speaker's own promise this may be about another thing than the card.
    func isSaidToDo(_ name: Range<Int>, isNominative: Bool) -> Bool {
        guard name.lowerBound >= 0, name.upperBound <= words.count, !isSupposed(name.lowerBound) else { return false }
        let before = word(name.lowerBound - 1)
        let after = word(name.upperBound)
        let next = name.upperBound + 1
        // "Ola is on it", "Ola's got it", "Ola takes that one", "Ola is filing it".
        if ["is", "s"].contains(after), word(next) == "on", ["it", "this", "that"].contains(word(next + 1)) {
            return true
        }
        if ["s", "has"].contains(after), word(next) == "got", isTheThing(next + 1) { return true }
        if ["got", "gets", "took"].contains(after), isTheThing(next) { return true }
        if Self.doesIt.contains(after), ["it", "this", "that", "the"].contains(word(next)) { return true }
        if ["is", "s"].contains(after), Self.doing.contains(word(next)) { return true }
        // "That sits with Ola", "over to Ola", "that goes to Ola", "it's on Ola".
        if before == "with", ["is", "s", "sits", "stays", "rests"].contains(word(name.lowerBound - 2)),
            endsClause(name.upperBound)
        {
            return true
        }
        if before == "to", ["over", "goes", "go"].contains(word(name.lowerBound - 2)) { return true }
        if before == "on", ["is", "s"].contains(word(name.lowerBound - 2)), endsClause(name.upperBound) { return true }
        // "Spada na Olę", "to zadanie idzie do Oli".
        if before == "na", word(name.lowerBound - 2) == "spada" { return true }
        if before == "do", ["idzie", "trafia", "leci"].contains(word(name.lowerBound - 2)),
            clause(around: name.lowerBound).contains(where: { Self.isTaskNoun(words[$0].folded) })
        {
            return true
        }
        // "Ola wzięła to", "dostanie to Ola".
        return !isEnglish && isNominative && isTakenBy(name)
    }

    /// "It", "that one", "the ticket": the thing that was spoken of, and not "the email".
    private func isTheThing(_ index: Int) -> Bool {
        let current = word(index)
        if current == "it" { return true }
        guard ["this", "that", "the"].contains(current) else { return false }
        return word(index + 1) == "one" || Self.isTaskNoun(word(index + 1))
            || current != "the" && endsClause(index + 1)
    }

    /// "Zrobi to Ola", "zajmie się tym Tomek": the verb and nothing but small words before the name. Ask it only of a
    /// name as it is in the label, for in Polish another case is not who does it.
    func isDoneBeforeTheName(_ name: Range<Int>) -> Bool {
        guard !isEnglish, !isSupposed(name.lowerBound) else { return false }
        var index = name.lowerBound - 1
        while index >= 0, name.lowerBound - index <= 4, !words[index + 1].startsClause {
            let current = words[index].folded
            if ActionAssignment.isTaskVerb(current) {
                return ActionAssignment.isDoer(words[index].written) && !isDenied(index)
            }
            guard Self.beforeTheName.contains(current) else { return false }
            index -= 1
        }
        return false
    }

    /// "A Ola go zrobi", "Ola założy ticket", "Ola will handle it": somebody else does the very thing that was spoken
    /// of, also beside the speaker's own promise. Which of the two the card is about nobody can tell.
    func takesOver(_ name: Range<Int>) -> Bool {
        guard name.upperBound < words.count, !isSupposed(name.lowerBound) else { return false }
        var index = name.upperBound
        var hasObject = false
        var isModal = false
        while index < words.count, index - name.upperBound < 5, !words[index].startsClause {
            let current = words[index].folded
            // "Would file it" does nothing.
            if ["nie", "not", "would"].contains(current) { return false }
            if isEnglish {
                if Self.modals.contains(current) {
                    isModal = true
                } else if isModal, ActionAssignment.isEnglishTaskVerb(current) {
                    return ["it", "that", "this"].contains(word(index + 1))
                        || (index + 1..<index + 4).contains { Self.isTaskNoun(word($0)) }
                }
            } else if ["go", "to", "ja", "je"].contains(current) {
                hasObject = true
            } else if ActionAssignment.isTaskVerb(current), ActionAssignment.isDoer(words[index].written) {
                return hasObject || ["go", "to", "ja", "je"].contains(word(index + 1))
                    || (index + 1..<index + 3).contains { Self.isTaskNoun(word($0)) }
            }
            index += 1
        }
        return false
    }

    /// The name is called: at the start of its sentence before a comma, or behind a comma at its end.
    func isAddressed(_ name: Range<Int>) -> Bool {
        let start = words[...name.lowerBound].lastIndex(where: \.startsSentence) ?? 0
        let endsSentence = name.upperBound >= words.count || words[name.upperBound].startsSentence
        let isAfterFillers = words[start..<name.lowerBound].allSatisfy { Self.fillers.contains($0.folded) }
        if isAfterFillers, !endsSentence, words[name.upperBound].startsClause { return true }
        return endsSentence && name.lowerBound > start && words[name.lowerBound].startsClause
    }

    /// Both words stand in one sentence.
    func isInOneSentence(_ first: Int, _ second: Int) -> Bool {
        !words[(min(first, second) + 1)..<(max(first, second) + 1)].contains(where: \.startsSentence)
    }

    /// The clause of the word at `index` says "it" of what was spoken of: "daję go Oli".
    func refersBack(beside index: Int) -> Bool { refersBack(in: clause(around: index)) }

    /// What may stand between a verb and who does it: "bierze to na siebie Ola".
    private static let beforeTheName: Set<String> = [
        "to", "go", "je", "ja", "sie", "tym", "tez", "juz", "jutro", "dzis", "potem", "na", "siebie", "zadanie",
    ]

    /// "Oli to przypiszę", "Kubie dam to zadanie": whom it is given to stands before the verb.
    private func isGivenBeforeTheVerb(_ name: Range<Int>) -> Bool {
        guard !["od", "z", "ze", "u", "o", "dla", "po", "przy"].contains(word(name.lowerBound - 1)) else {
            return false
        }
        var index = name.upperBound
        while index < words.count, index - name.upperBound < 4, !words[index].startsClause {
            if isAssigning(index) || isGiving(index) {
                let clause = clause(around: index)
                return !isDenied(index) && !isAboutNews(clause)
                    && (isAssigning(index) || refersBack(in: clause)
                        || clause.contains { Self.isTaskNoun(words[$0].folded) })
            }
            index += 1
        }
        return false
    }

    private static let doesIt: Set<String> = [
        "takes", "files", "handles", "owns", "does", "writes", "sends", "fixes",
    ]
    private static let taken: Set<String> = [
        "wzial", "wziela", "przejal", "przejela", "dostal", "dostala", "dostanie", "dostaje",
    ]

    /// The verb of having got it stands beside the name, on either side, and what was got is the thing spoken of
    /// ("Ola dostała maila" is not).
    private func isTakenBy(_ name: Range<Int>) -> Bool {
        let clause = clause(around: name.lowerBound)
        guard
            clause.contains(where: {
                ["to", "go", "je"].contains(words[$0].folded) || Self.isTaskNoun(words[$0].folded)
            })
        else { return false }
        return clause.contains {
            Self.taken.contains(words[$0].folded) && !isDenied($0)
                && ($0 >= name.upperBound && $0 - name.upperBound < 3
                    || $0 < name.lowerBound && name.lowerBound - $0 < 4)
        }
    }

    // MARK: Giving

    private func isAssigning(_ index: Int) -> Bool { ActionAssignment.isAssignVerb(words[index].folded) }

    private func isGiving(_ index: Int) -> Bool {
        let current = words[index].folded
        return ActionAssignment.giveVerbs.contains(current) || Self.leaveVerbs.contains(current)
            || current == "put" && word(index + 1) == "you" && ["on", "down"].contains(word(index + 2))
    }

    /// "Dam ci znać", "give you a heads up": news or a thing to use, not a task.
    private func isAboutNews(_ clause: Range<Int>) -> Bool {
        clause.contains { ["znac", "dostep", "know", "access", "heads"].contains(words[$0].folded) }
    }

    private func refersBack(in clause: Range<Int>) -> Bool {
        let objects: Set<String> = isEnglish ? ["it", "that", "this", "them", "one"] : ["go", "ja", "je", "to", "ten"]
        return clause.contains { objects.contains(words[$0].folded) }
    }

    /// Who gets what the verb at `verb` gives: whether it is the listener. An assignment needs no word for the task;
    /// anything else does.
    private func readReceiver(of verb: Int, in clause: Range<Int>, into found: inout Found) -> Bool {
        let isAssigned = isAssigning(verb)
        guard isAssigned || refersBack(in: clause) || clause.contains(where: { Self.isTaskNoun(words[$0].folded) })
        else { return false }
        var isListener = false
        for index in clause {
            let current = words[index].folded
            // An English "you" before the verb is who gives, not who gets.
            if ["ci", "tobie", "ciebie"].contains(current) && !isEnglish || current == "you" && index > verb {
                if ["all", "both", "guys", "two"].contains(word(index + 1)) {
                    found.isSomebody = true
                } else {
                    isListener = true
                }
            }
            if ["wam", "komus"].contains(current) || !isEnglish && ["mu", "jej", "im"].contains(current)
                || ["someone", "somebody", "him"].contains(current)
                || ["her", "them"].contains(current) && word(index - 1) == "to"
            {
                found.isSomebody = true
            }
        }
        return isListener
    }

    /// "It's yours", "over to you", "to twoje", "po twojej stronie".
    private func isOwnedByListener(_ index: Int) -> Bool {
        let current = words[index].folded
        let before = word(index - 1)
        switch current {
        case "yours":
            return ["is", "s", "still", "all", "now", "be", "it", "one", "that", "then"].contains(before)
        case "your":
            return (["is", "s", "be"].contains(before) || words[index].startsClause)
                && word(index + 1) == "turn"
                || ["is", "s", "be"].contains(before) && Self.ownedThings.contains(word(index + 1))
                || before == "on" && ["plate", "list", "side"].contains(word(index + 1))
        case "you":
            return before == "to" && word(index - 2) == "over"
                || before == "on" && ["is", "s"].contains(word(index - 2))
        case "twoje", "twoj", "twoja":
            let next = word(index + 1)
            return ["dzialka", "broszka", "zadanie", "ticket", "robota", "temat"].contains(next)
                || ["to", "jest"].contains(before) && endsClause(index + 1)
        case "twojej":
            return ["po", "na"].contains(before) && ["stronie", "glowie"].contains(word(index + 1))
        case "ciebie", "tobie":
            return ["na", "do"].contains(before) && ["nalezy", "spada", "jest"].contains(word(index - 2))
        default:
            return false
        }
    }

    // MARK: Telling and asking

    /// "Zrobisz", "możesz to założyć", "załóż", "can you file it", "you take it", "please send it".
    private func isToldToListener(_ index: Int) -> Bool {
        let current = words[index].folded
        let written = words[index].written
        if !isEnglish, ActionAssignment.isImperative(current) || Self.moreImperatives.contains(current),
            !written.hasSuffix("ę")
        {
            return true
        }
        if !isEnglish, current.hasSuffix("sz"),
            ActionAssignment.isTaskVerb(current) || ["dopilnuj", "zadba"].contains(where: current.hasPrefix)
        {
            return true
        }
        if Self.polishModals.contains(current) {
            return (index + 1..<min(index + 5, words.count)).contains {
                let next = words[$0].folded
                return next == "rade" || ActionAssignment.isTaskVerb(next) && next.hasSuffix("c")
            }
        }
        if ["prosze", "poprosze"].contains(current), ["cie", "ciebie"].contains(word(index + 1)) { return true }
        if current == "you" { return isSubject(at: index) }
        if current == "please" { return ActionAssignment.isEnglishTaskVerb(word(index + 1)) }
        // "File it under billing." At the start of a sentence, or of the quote after "and".
        return (index == 0 || words[index].startsSentence) && ActionAssignment.isEnglishTaskVerb(current)
            && ["it", "that", "this", "the", "a", "an", "one", "them"].contains(word(index + 1))
    }

    /// "You'll file it", not "send you the file" and not "how you file it".
    private func isSubject(at index: Int) -> Bool {
        guard
            !["to", "for", "with", "from", "of", "send", "email", "show", "tell", "thank", "see", "give"]
                .contains(word(index - 1))
        else { return false }
        var next = index + 1
        while next < words.count, Self.modals.contains(words[next].folded) { next += 1 }
        return ActionAssignment.isEnglishTaskVerb(word(next)) || next > index + 1 && Self.doing.contains(word(next))
    }

    private func isToldToSeveral(_ index: Int) -> Bool {
        let current = words[index].folded
        if current == "you" {
            return ["all", "both", "guys", "two"].contains(word(index + 1)) && isSubject(at: index + 1)
                || word(index - 1) == "of" && ["one", "any", "some"].contains(word(index - 2))
        }
        // "Któreś z was".
        if !isEnglish, current == "was", word(index - 1) == "z" { return true }
        guard !isEnglish, current.hasSuffix("cie"), words[index].written.hasSuffix("cie") else { return false }
        return ActionAssignment.isTaskVerb(current) || ["mozecie", "musicie", "wezcie", "zrobcie"].contains(current)
    }

    // MARK: Somebody else

    /// "Ktoś to założy", "on to zrobi", "someone should file it", "they'll send it".
    private func isDoneBySomebody(_ index: Int) -> Bool {
        let current = words[index].folded
        if ["someone", "somebody"].contains(current) { return isDoneAfter(index) }
        if isEnglish { return ["he", "she", "they"].contains(current) && isDoneAfter(index) }
        guard ["ktos", "on", "ona", "oni"].contains(current) else { return false }
        return (max(0, index - 3)..<min(index + 4, words.count)).contains {
            ["musi", "powinien", "powinna", "moze"].contains(words[$0].folded)
                || ActionAssignment.isTaskVerb(words[$0].folded)
                    && ActionAssignment.isDoer(words[$0].written)
        }
    }

    private func isDoneAfter(_ index: Int) -> Bool {
        var next = index + 1
        while next < words.count, Self.modals.contains(words[next].folded) || words[next].folded == "else" {
            if words[next].folded == "would" { return false }
            next += 1
        }
        guard next > index + 1, ActionAssignment.isEnglishTaskVerb(word(next)) else { return false }
        return ["it", "that", "this", "them", "one", "the", "a"].contains(word(next + 1)) || endsClause(next + 1)
    }

    /// "Zostawiam to Oli", "I'll leave it with Ola".
    private func isLeft(to name: Range<Int>) -> Bool {
        var index = name.lowerBound - 1
        while index >= 0, name.lowerBound - index <= 4, !words[index + 1].startsClause {
            let current = words[index].folded
            if Self.leaveVerbs.contains(current), !isDenied(index) {
                return !isEnglish || ["to", "with"].contains(word(name.lowerBound - 1))
            }
            index -= 1
        }
        return false
    }

    // MARK: Words

    private func word(_ index: Int) -> String { words.indices.contains(index) ? words[index].folded : "" }

    private func endsClause(_ index: Int) -> Bool { index >= words.count || words[index].startsClause }

    private func clause(around index: Int) -> Range<Int> {
        var low = index
        while low > 0, !words[low].startsClause { low -= 1 }
        var high = index + 1
        while !endsClause(high) { high += 1 }
        return low..<high
    }

    /// "Nie przypiszę ci", "won't assign it", "you don't need to".
    private func isDenied(_ index: Int) -> Bool {
        (max(0, index - 2)..<index).contains {
            ["nie", "not", "never"].contains(words[$0].folded)
                || words[$0].folded == "t" && !words[$0].startsClause
        }
    }

    /// The words before it, in its clause, make it a case that is thought of or a way something is done.
    private func isSupposed(_ index: Int) -> Bool {
        var before = index
        while before > 0, before < words.count, !words[before].startsClause {
            before -= 1
            let current = words[before].folded
            if Self.subordinators.contains(current) { return true }
            // "So you can see" is a purpose; "So, you file it" begins with it.
            if current == "so", before > 0 { return true }
        }
        return false
    }

    static func isTaskNoun(_ word: String) -> Bool {
        ["ticket", "zadani", "task", "zgloszeni", "temat", "spraw", "blad", "issue", "bug", "job"].contains {
            word.hasPrefix($0)
        }
    }

    private static let leaveVerbs: Set<String> = [
        "zostawiam", "zostawie", "zostawiamy", "zostawimy", "zostaw", "leave", "leaving",
    ]
    private static let ownedThings: Set<String> = ["job", "one", "task", "ticket", "action", "call", "turn"]
    private static let modals: Set<String> = [
        "will", "ll", "can", "could", "should", "would", "must", "might", "may", "need", "needs", "have", "has", "to",
        "just", "please", "also", "then", "gonna", "going", "gotta", "are", "re", "is", "s", "want", "now",
        "definitely", "probably",
    ]
    /// Imperatives `ActionAssignment` does not list.
    private static let moreImperatives: Set<String> = ["przypisz", "przydziel", "dopilnuj", "zadbaj"]
    private static let doing: Set<String> = [
        "filing", "opening", "creating", "taking", "handling", "doing", "writing", "sending", "fixing", "owning",
        "preparing", "reviewing", "updating", "logging", "raising", "picking",
    ]
    private static let polishModals: Set<String> = [
        "mozesz", "moglbys", "moglabys", "musisz", "powinienes", "powinnas", "masz", "bedziesz", "dasz",
    ]
    private static let subordinators: Set<String> = [
        "jak", "jesli", "jezeli", "gdy", "gdyby", "kiedy", "zanim", "dopoki", "poki", "skoro", "gdzie", "ile", "co",
        "ktory", "ktora", "ktore", "if", "unless", "when", "whenever", "how", "what", "where", "which", "whether",
        "once", "until", "before", "after", "because", "while", "since", "as",
    ]
    /// What may stand before a name that is called.
    private static let fillers: Set<String> = [
        "dobra", "dobrze", "ok", "okej", "no", "to", "a", "i", "tak", "jasne", "super", "hej", "czesc", "sluchaj",
        "and", "so", "thanks", "sure", "hey", "yes", "yeah", "well", "right",
    ]
}
