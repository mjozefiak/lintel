/// "Założę ticket dla Marka", "I'll file a ticket for Leo": whom a ticket is for, where the speaker says they will file
/// it. By an assumption of 2026-12-23 (spec, "Detection guard", rule 4; the owner has not confirmed it) that person does
/// the ticket. This reads words only: who a name is, `ActionGuard` decides, and a person it cannot tell leaves the card
/// asking. It never guesses one.
///
/// The words count when one clause holds the promise ("założę", "I'll file"), the ticket ("ticket", "zadanie", "bug")
/// and "dla" or "for". "Ticket, żeby przygotować raport dla Marka" is not for Marek.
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
        /// Somebody the words do not name: "dla niego", "for them", "dla kogoś".
        case somebody
    }

    /// Every "for X" of a ticket promised in a clause the quote shares; empty when the words say nothing about it.
    static func targets(in words: [Word], overlapping quote: Range<Int>) -> [Target] {
        var result: [Target] = []
        var start = 0
        for end in words.indices.map({ $0 + 1 }) where end == words.count || words[end].startsClause {
            let clause = start..<end
            start = end
            guard clause.overlaps(quote), clause.contains(where: { isPromise(at: $0, in: words) }) else { continue }
            let tickets = clause.filter { isTicket(words[$0].folded) }
            guard !tickets.isEmpty else { continue }
            for preposition in clause where ["dla", "for"].contains(words[preposition].folded) {
                if let ticket = tickets.last(where: { $0 < preposition }),
                    words[(ticket + 1)..<preposition].contains(where: startsSomethingElse)
                {
                    continue
                }
                result += targets(after: preposition, in: words, clauseEnd: end)
            }
        }
        return result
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
            guard end < clauseEnd, ["i", "oraz", "albo", "lub", "and", "or"].contains(words[end].folded) else {
                return result
            }
            index = end + 1
        }
    }

    /// A word written like a name: a capital letter, letters only, and not all capitals ("PDF", "QA").
    private static func isName(_ word: Word) -> Bool {
        word.folded.count > 1 && word.folded.allSatisfy(\.isLetter) && word.written.first?.isUppercase == true
            && word.written != word.written.uppercased()
    }

    /// The speaker promises in the first person to make something, and does not deny it.
    private static func isPromise(at index: Int, in words: [Word]) -> Bool {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index].folded : "" }
        if polishVerbs.contains(words[index].written.lowercased()) {
            let before = words[max(0, index - 2)..<index]
            return !before.contains { $0.folded == "nie" }
        }
        var verb: Int
        if word(index) == "let", word(index + 1) == "me" {
            verb = index + 2
        } else if word(index) == "i", ["ll", "will", "shall", "can"].contains(word(index + 1)) {
            verb = index + 2
        } else if word(index) == "i", ["m", "am"].contains(word(index + 1)) {
            verb = word(index + 2) == "going" ? index + 4 : index + 2
        } else {
            return false
        }
        while ["just", "probably", "actually", "then", "also", "definitely", "go", "ahead", "and"].contains(word(verb))
        {
            verb += 1
        }
        return englishVerbs.contains(word(verb))
    }

    private static func isTicket(_ word: String) -> Bool {
        ["ticket", "tiket", "zadani", "task", "zgloszeni", "issue", "bug", "blad"].contains { word.hasPrefix($0) }
    }

    /// Between the ticket and "dla" these start something the person may belong to instead: a purpose or a reason.
    private static func startsSomethingElse(_ word: Word) -> Bool {
        ["zeby", "zebym", "aby", "bo", "because", "so", "to", "that"].contains(word.folded)
            || word.written.lowercased().hasSuffix("ć")
    }

    private static let polishVerbs: Set<String> = [
        "założę", "zakładam", "utworzę", "tworzę", "stworzę", "dodam", "dodaję", "wrzucę", "wrzucam", "zgłoszę",
        "zgłaszam", "otworzę", "otwieram", "wystawię", "wystawiam", "rozpiszę", "wpiszę", "wpisuję", "dopiszę",
        "zrobię", "robię",
    ]
    private static let englishVerbs: Set<String> = [
        "file", "open", "create", "log", "raise", "make", "add", "put", "write", "start", "submit", "set",
        "filing", "opening", "creating", "logging", "raising", "making", "adding", "putting", "writing", "starting",
        "submitting", "setting",
    ]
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
