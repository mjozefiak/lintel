/// "Założę ticket dla Marka", "I'll file a ticket for Leo": whom a ticket is for, where the speaker says they will file
/// it. By an assumption of 2026-12-23 (spec, "Detection guard", rule 4; the owner has not confirmed it) that person does
/// the ticket. This reads words only: who a name is, `ActionGuard` decides, and a person it cannot tell leaves the card
/// asking. It never guesses one.
///
/// The words count when one clause holds the promise to file ("założę", "I'll file"), the ticket ("ticket", "zadanie",
/// "bug") and "dla" or "for". Doing a task or writing into one ("zrobię", "dopiszę", "I'll start") files nothing. The
/// ticket has to be what is filed: with other words between the verb and the ticket ("dodam opis do ticketa"), a ticket
/// that is a part of another thing ("the bug fix") or an "i" or "and" before "dla" ("otworzę ticket i sprawdzę logi
/// dla Marka"), the name may belong to something else. "Ticket, żeby przygotować raport dla Marka" is not for Marek.
enum ActionTicketFor {
    struct Word: Equatable, Sendable {
        var folded: String
        /// As it stands in the transcript: "założę" (I) and "założy" (he or she) fold alike, and a name has a capital.
        var written: String
        /// Punctuation, or the start of the line, stands before it.
        var startsClause: Bool
    }

    /// What stands behind one "dla" or "for".
    enum Target: Equatable, Sendable {
        /// The words of a name, by their places.
        case name(Range<Int>)
        /// A name behind a "dla" that may belong to something else than the ticket.
        case doubtfulName(Range<Int>)
        /// Somebody the words do not name: "dla niego", "for them", "dla kogoś".
        case somebody
    }

    /// Every "for X" of a ticket promised in a clause the quote shares; empty when the words say nothing about it.
    static func targets(in words: [Word], overlapping quote: Range<Int>) -> [Target] {
        var result: [Target] = []
        for clause in clauses(of: words) {
            let verbs = clause.compactMap { promisedVerb(at: $0, in: words) }.filter(clause.contains)
            guard clause.overlaps(quote), !verbs.isEmpty else { continue }
            let tickets = clause.filter { isTicket(words[$0].folded) }
            guard !tickets.isEmpty else { continue }
            let prepositions = clause.filter { isPreposition(words[$0].folded) }
            let phrases = Set(
                prepositions.flatMap { Array($0..<phraseEnd(after: $0, in: words, limit: clause.upperBound)) })
            for preposition in prepositions {
                if let ticket = tickets.last(where: { $0 < preposition }),
                    words[(ticket + 1)..<preposition].contains(where: startsSomethingElse)
                {
                    continue
                }
                let found = targets(after: preposition, in: words, clauseEnd: clause.upperBound)
                let isForTheTicket = verbs.contains { verb in
                    tickets.contains { ticket in
                        isFiled(ticket, by: verb, for: preposition, in: words, clause: clause, phrases: phrases)
                    }
                }
                result +=
                    isForTheTicket
                    ? found
                    : found.map { target in
                        guard case .name(let range) = target else { return target }
                        return .doubtfulName(range)
                    }
            }
        }
        return result
    }

    /// Punctuation parts the clauses, except before a "dla X" that stands alone: "Założę ticket, dla Marka."
    private static func clauses(of words: [Word]) -> [Range<Int>] {
        var starts = words.indices.filter { $0 == 0 || words[$0].startsClause }
        let ends = starts.dropFirst() + [words.count]
        let tails = Set(zip(starts, ends).filter { $0 > 0 && isNameAlone($0..<$1, in: words) }.map(\.0))
        starts.removeAll(where: tails.contains)
        return zip(starts, starts.dropFirst() + [words.count]).map { $0..<$1 }
    }

    /// Nothing but "dla" and who: "dla pani Ani", "for Marek and Ania", "dla niego".
    private static func isNameAlone(_ words: Range<Int>, in all: [Word]) -> Bool {
        guard let first = words.first, isPreposition(all[first].folded) else { return false }
        return words.count > 1 && phraseEnd(after: first, in: all, limit: words.upperBound) == words.upperBound
    }

    private static func isPreposition(_ word: String) -> Bool { word == "dla" || word == "for" }

    /// Where the words of whom "dla" at `preposition` speaks of end.
    private static func phraseEnd(after preposition: Int, in words: [Word], limit: Int) -> Int {
        var index = preposition + 1
        while index < limit,
            titles.contains(words[index].folded) || unnamed.contains(words[index].folded) || isName(words[index])
                || listWords.contains(words[index].folded) && index + 1 < limit
        {
            index += 1
        }
        return index
    }

    /// The ticket is what this verb files: only words that go with it stand between them, it is no part of another
    /// thing, and no "i" or "and" leads from it to the preposition.
    private static func isFiled(
        _ ticket: Int, by verb: Int, for preposition: Int, in words: [Word], clause: Range<Int>, phrases: Set<Int>
    ) -> Bool {
        let language = polishVerbs.contains(words[verb].written.lowercased()) ? Language.polish : .english
        func next(_ index: Int) -> String { index + 1 < clause.upperBound ? words[index + 1].folded : "" }
        func goesWithTheObject(_ index: Int) -> Bool {
            let word = words[index].folded
            if phrases.contains(index) || isTicket(word) || language.modifiers.contains(word) || isTracker(word) {
                return true
            }
            // "Put in a ticket", "set up a task".
            if language == .english, index == verb + 1, word == "in" || word == "up" { return true }
            if language.pairs.contains(where: { $0 == (word, next(index)) }) { return true }
            if language.places.contains(word) {
                return isTracker(next(index)) || ActionDateResolver.isWeekday(next(index))
            }
            return ActionDateResolver.isWeekday(word)
        }
        /// "File the dark mode contrast ticket": after "a" or "the", English names the thing with the words before it.
        func isNamedByThem() -> Bool {
            var index = verb + 1
            if index < ticket, ["up", "in"].contains(words[index].folded) { index += 1 }
            // "Log that as a bug".
            if index < ticket, ["it", "that", "this"].contains(words[index].folded), next(index) == "as" { index += 2 }
            guard index < ticket, determiners.contains(words[index].folded) else { return false }
            return words[(index + 1)..<ticket].allSatisfy { word in
                !determiners.contains(word.folded) && !language.leads.contains(word.folded)
                    && !otherPrepositions.contains(word.folded) && !language.conjunctions.contains(word.folded)
            }
        }
        guard
            (min(verb, ticket) + 1..<max(verb, ticket)).allSatisfy(goesWithTheObject)
                || language == .english && verb < ticket && isNamedByThem()
        else { return false }
        if ticket < verb {
            // "Do ticketa dla Marka dodam opis": the ticket is where something goes.
            var before = ticket - 1
            while before >= clause.lowerBound, goesWithTheObject(before), !language.leads.contains(words[before].folded)
            {
                before -= 1
            }
            if before >= clause.lowerBound, language.leads.contains(words[before].folded) { return false }
        }
        // "The bug fix" files no bug.
        if language == .english, partOfSomething.contains(next(ticket)) { return false }
        return preposition < ticket
            || !words[(ticket + 1)..<preposition].contains { language.conjunctions.contains($0.folded) }
    }

    private static func targets(after preposition: Int, in words: [Word], clauseEnd: Int) -> [Target] {
        var index = preposition + 1
        guard index < clauseEnd else { return [] }
        if unnamed.contains(words[index].folded) {
            // "For you, Rob" names them after all.
            let next = index + 1
            if ["you", "ciebie", "cie"].contains(words[index].folded), next < words.count, words[next].startsClause,
                isName(words[next]), next + 1 == words.count || words[next + 1].startsClause
            {
                return [.name(next..<next + 1)]
            }
            return [.somebody]
        }
        var result: [Target] = []
        while true {
            while index < clauseEnd, titles.contains(words[index].folded) { index += 1 }
            guard index < clauseEnd, isName(words[index]) else { return result }
            var end = index + 1
            if end < clauseEnd, isName(words[end]) { end += 1 }
            // "For Leo's team" is for the team.
            if end < clauseEnd, words[end].folded == "s" { return result }
            result.append(.name(index..<end))
            guard end < clauseEnd, listWords.contains(words[end].folded) else { return result }
            index = end + 1
        }
    }

    /// A word written like a name: a capital letter, letters only, and not all capitals ("PDF", "QA").
    private static func isName(_ word: Word) -> Bool {
        word.folded.count > 1 && word.folded.allSatisfy(\.isLetter) && word.written.first?.isUppercase == true
            && word.written != word.written.uppercased()
    }

    /// The verb by which the speaker promises here, in the first person, to file something, and does not deny it.
    private static func promisedVerb(at index: Int, in words: [Word]) -> Int? {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index].folded : "" }
        if polishVerbs.contains(words[index].written.lowercased()) {
            let before = words[max(0, index - 2)..<index]
            return before.contains { $0.folded == "nie" } ? nil : index
        }
        var verb: Int
        if word(index) == "let", word(index + 1) == "me" {
            verb = index + 2
        } else if word(index) == "i", ["ll", "will", "shall", "can"].contains(word(index + 1)) {
            verb = index + 2
        } else if word(index) == "i", ["m", "am"].contains(word(index + 1)) {
            verb = word(index + 2) == "going" ? index + 4 : index + 2
        } else {
            return nil
        }
        while ["just", "probably", "actually", "then", "also", "definitely", "go", "ahead", "and"].contains(word(verb))
        {
            verb += 1
        }
        return englishVerbs.contains(word(verb)) ? verb : nil
    }

    private static func isTicket(_ word: String) -> Bool {
        ["ticket", "tiket", "zadani", "task", "zgloszeni", "issue", "bug", "blad"].contains { word.hasPrefix($0) }
    }

    /// Where tickets are filed: "w Jirze", "a Linear ticket".
    private static func isTracker(_ word: String) -> Bool {
        ["jira", "jirze", "jiry", "linear", "github", "gitlab", "asan", "trell", "backlog"]
            .contains { word.hasPrefix($0) }
    }

    /// Between the ticket and "dla" these start something the person may belong to instead: a purpose or a reason.
    private static func startsSomethingElse(_ word: Word) -> Bool {
        ["zeby", "zebym", "aby", "bo", "because", "so", "to", "that"].contains(word.folded)
            || word.written.lowercased().hasSuffix("ć")
    }

    private enum Language {
        case polish
        case english

        /// Words that stand between a verb and what it files.
        var modifiers: Set<String> {
            switch self {
            case .polish:
                [
                    "to", "ten", "te", "ta", "tego", "tej", "sprawie", "jako", "taki", "takie", "taka", "nowy", "nowe",
                    "nowa", "nowego", "osobny", "osobne", "osobna", "osobnego", "oddzielny", "oddzielne", "oddzielna",
                    "oddzielnego", "dodatkowy", "dodatkowe", "dodatkowa", "jeden", "jedno", "jedna", "jednego", "maly",
                    "male", "krotki", "krotkie", "pilny", "pilne", "pilnego", "zaraz", "jeszcze", "tez", "takze",
                    "od", "razu", "teraz", "dzis", "dzisiaj", "jutro", "pojutrze", "potem", "pozniej", "rano", "sobie",
                    "tam", "juz", "wtedy",
                ]
            case .english:
                [
                    "a", "an", "the", "new", "another", "separate", "one", "quick", "short", "small", "big", "high",
                    "low", "priority", "urgent", "follow", "up", "also", "just", "today", "tomorrow", "it", "that",
                    "this", "as",
                ]
            }
        }

        /// "W Jirze", "w piątek": a place or a day, when one follows.
        var places: Set<String> { self == .polish ? ["w", "we", "na"] : ["in", "on"] }

        /// "Na to", "do tego": "for it", two words that go with the object.
        var pairs: [(String, String)] {
            self == .polish ? [("na", "to"), ("do", "tego"), ("z", "tego"), ("pod", "to"), ("w", "tej")] : []
        }

        /// Before a ticket these make it the place of something else.
        var leads: Set<String> {
            self == .polish
                ? ["do", "w", "we", "na", "o", "pod", "z", "ze"] : ["to", "on", "in", "into", "of", "from"]
        }

        var conjunctions: Set<String> {
            self == .polish ? ["i", "oraz", "a", "potem", "nastepnie", "plus"] : ["and", "then", "plus"]
        }
    }

    private static let polishVerbs: Set<String> = [
        "założę", "zakładam", "utworzę", "tworzę", "stworzę", "dodam", "dodaję", "wrzucę", "wrzucam", "zgłoszę",
        "zgłaszam", "otworzę", "otwieram", "wystawię", "wystawiam", "rozpiszę", "wpiszę", "wpisuję",
    ]
    private static let englishVerbs: Set<String> = [
        "file", "open", "create", "log", "raise", "make", "add", "put", "write", "submit", "set", "filing", "opening",
        "creating", "logging", "raising", "making", "adding", "putting", "writing", "submitting", "setting",
    ]
    /// After a ticket word these make it a part of their name: "bug fix", "ticket description".
    private static let partOfSomething: Set<String> = [
        "fix", "fixes", "fixing", "description", "comment", "comments", "summary", "notes", "link", "details",
        "template", "list", "board", "triage", "review", "update", "status",
    ]
    private static let determiners: Set<String> = [
        "a", "an", "the", "another", "that", "this", "these", "those", "my", "your", "his", "her", "their", "our",
        "some",
    ]
    private static let otherPrepositions: Set<String> = [
        "for", "with", "about", "under", "against", "at", "onto", "behind", "before", "after", "as", "by",
    ]
    private static let listWords: Set<String> = ["i", "oraz", "albo", "lub", "and", "or"]
    /// Words for a person who is not the speaker and is not named ("dla mnie" and "for us" are left out).
    private static let unnamed: Set<String> = [
        "niego", "niej", "nich", "nia", "nim", "ciebie", "cie", "was", "kogos", "him", "her", "them", "you",
        "someone", "somebody",
    ]
    /// What may stand before the name: "dla pani Ani", "dla naszego Marka".
    private static let titles: Set<String> = [
        "pana", "pani", "panu", "pan", "kolegi", "kolezanki", "naszego", "naszej", "mojego", "mojej", "mr", "mrs",
        "ms", "dr", "our", "my",
    ]
}
