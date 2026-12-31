import Foundation

/// Whether the words around a name say that the speaker is that person ("Nazywam się Kowalski", "Cześć, tu Ewa",
/// "Kowalski z tej strony", "I'm Anna", "Tom speaking"). Only then does an introduction name a voice without
/// asking (`SpeakerNameResolver`); any other line the model calls an introduction is only a question, so a chair's
/// words the floor rules do not read ("Ewa, zaczynaj") name nobody.
///
/// The words must stand right at the name, with nothing but a title or a given name between, and no punctuation.
/// The words a person says only of themselves ("jestem", "my name is") may open a clause; those that also speak
/// of somebody else ("tu", "mówi", "this is", "here") must open the sentence, after a greeting at most; "tu",
/// "mówi", "this is" and "it's" ask after "a", "i", "no", "and" or "so".
///
/// What may follow the name depends on those words. After words said only of themselves the sentence may go on to
/// anything (`saysOfThemselves`). After words that also speak of somebody else it may hold almost nothing more
/// (`mayBeTheSpeaker`).
///
/// Pure. The words are those of `NotesText.tokens`: lowercase, without diacritics. Whatever is not read here is
/// asked about.
enum SelfIntroduction {
    /// One sentence of the transcript.
    struct Sentence {
        var words: [String]
        /// Which words the transcript writes with a capital.
        var capitalised: [Bool]
        /// Which words punctuation parts from the word before.
        var parted: [Bool]
        /// Which words an apostrophe makes somebody's: "Leo's", "James'".
        var owning: [Bool]
        var isQuestion: Bool
        /// The sentence before asks who it is ("who", "kto").
        var followsWhoQuestion: Bool
        /// The words of the sentence before and of the next one, each when the same voice says it.
        var previous: [String]
        var next: [String]
        /// Which words of `next` the transcript writes with a capital.
        var nextCapitalised: [Bool]
    }

    /// `name` is the places of the name's words in the sentence, the first one in the nominative.
    static func holds(_ sentence: Sentence, name: Range<Int>) -> Bool {
        // "I'm frank with you": a name is written with a capital.
        guard sentence.capitalised[name.lowerBound] else { return false }
        // "Let's rehearse the call. I'm Tom." and "I'm Team Anna."
        guard !isStaged(sentence.previous), !isStaged(sentence.words) else { return false }
        if name.lowerBound > 0, teams.contains(sentence.words[name.lowerBound - 1]) { return false }
        var end = name.upperBound
        // A surname the proposal left out belongs to the name.
        while end < sentence.words.count, end - name.upperBound < 2, sentence.capitalised[end], !sentence.parted[end],
            !notSurnames.contains(sentence.words[end])
        {
            end += 1
        }
        guard !isSomebodysThing(sentence, after: end), !namesSomebodyNext(sentence) else { return false }
        // Back from the name over given names, then over titles, looking for the words before each.
        var start = name.lowerBound
        var givenNames = 0
        var isTitled = false
        while true {
            if isLedUp(sentence, to: start, end: end, isTitled: isTitled) { return true }
            if isFollowedUp(sentence, from: start, end: end) { return true }
            guard start > 0, !sentence.parted[start] else { return false }
            if FloorAnnouncement.honorifics.contains(sentence.words[start - 1]) {
                isTitled = true
            } else if !isTitled, givenNames < 2, sentence.capitalised[start - 1] {
                givenNames += 1
            } else {
                return false
            }
            start -= 1
        }
    }

    /// "Tu Ewa", "Nazywam się Ewa": the words stand right before `start`.
    private static func isLedUp(_ sentence: Sentence, to start: Int, end: Int, isTitled: Bool) -> Bool {
        // No punctuation between the words and the name: "Jestem, Kasiu" calls somebody.
        guard start > 0, !sentence.parted[start] else { return false }
        func ends(_ phrase: [String]) -> Int? {
            let first = start - phrase.count
            guard first >= 0, Array(sentence.words[first..<start]) == phrase,
                !sentence.parted[(first + 1)..<start].contains(true)
            else { return nil }
            return first
        }
        if ownWords.compactMap(ends).contains(where: { opensClause(sentence, at: $0) }) {
            return saysOfThemselves(sentence, after: end)
        }
        // "Tu pan radny Kowalski." may be the chair pointing at somebody: a title asks.
        guard !isTitled else { return false }
        return sharedWords.contains { phrase in
            guard let first = ends(phrase), opensSentence(sentence, at: first) else { return false }
            // "And this is Tom." goes on presenting people.
            if phrase != ["z", "tej", "strony"], sentence.words[..<first].contains(where: goingOn.contains) {
                return false
            }
            // "Who broke it? It's Tom." answers about somebody else.
            if phrase != ["tu"], sentence.followsWhoQuestion { return false }
            return mayBeTheSpeaker(sentence, after: end)
        }
    }

    /// "Ewa z tej strony", "Tom speaking": the words stand right after the name.
    private static func isFollowedUp(_ sentence: Sentence, from start: Int, end: Int) -> Bool {
        guard opensSentence(sentence, at: start) else { return false }
        return suffixes.contains { phrase in
            let after = end + phrase.count
            guard after <= sentence.words.count, Array(sentence.words[end..<after]) == phrase,
                !sentence.parted[end..<after].contains(true)
            else { return false }
            return mayBeTheSpeaker(sentence, after: after)
        }
    }

    /// Whether only a greeting stands between the last punctuation and `index`, and nobody is being quoted or only
    /// supposed.
    private static func opensClause(_ sentence: Sentence, at index: Int) -> Bool {
        let clause = (0...index).last { sentence.parted[$0] } ?? 0
        return isGreeting(Array(sentence.words[clause..<index]))
            && !sentence.words[..<index].contains(where: sayings.contains)
    }

    /// Whether only a greeting stands before `index` in the sentence.
    private static func opensSentence(_ sentence: Sentence, at index: Int) -> Bool {
        isGreeting(Array(sentence.words[..<index]))
    }

    private static func isGreeting(_ words: [String]) -> Bool {
        words.indices.allSatisfy {
            greetings.contains(words[$0])
                // "Proszę państwa, tu Ewa." A bare "proszę" is the chair.
                || (words[$0] == "prosze" && words.indices.contains($0 + 1) && words[$0 + 1] == "panstwa")
        }
    }

    private static func isStaged(_ words: [String]) -> Bool {
        words.indices.contains { place in staged.contains { words[place...].starts(with: $0) } }
    }

    /// "I'm James' manager", "I'm Kate and Leo's mum": the name before `index`, or the one said with it, owns what
    /// follows.
    private static func isSomebodysThing(_ sentence: Sentence, after index: Int) -> Bool {
        if sentence.owning[index - 1] { return true }
        guard index < sentence.words.count, ["and", "i"].contains(sentence.words[index]) else { return false }
        return zip(sentence.capitalised, sentence.owning).dropFirst(index + 1).prefix { $0.0 }.contains { $0.1 }
    }

    /// "This is Tom. I'm Kate.": the voice's next sentence says who it is. The same name there is one said again,
    /// which asks as well (`NameEvidenceGuard`).
    private static func namesSomebodyNext(_ sentence: Sentence) -> Bool {
        sentence.next.indices.contains { start in
            ownWords.contains { phrase in
                guard sentence.next[start...].starts(with: phrase) else { return false }
                var place = start + phrase.count
                while place < sentence.next.count, FloorAnnouncement.honorifics.contains(sentence.next[place]) {
                    place += 1
                }
                return place < sentence.next.count && sentence.nextCapitalised[place]
            }
        }
    }

    /// Whether a sentence that says "I am" with the name before `index` still says it, whatever it goes on to: not in
    /// somebody's words ("Jestem Kasia, powiedziała"), and asking nothing but whether it is heard.
    private static func saysOfThemselves(_ sentence: Sentence, after index: Int) -> Bool {
        statementEnd(sentence, after: index) != nil
            && !sentence.words[index...].contains(where: reported.contains)
    }

    /// Whether words that also speak of somebody else may still be the speaker's own: after the name only "here",
    /// "speaking" or "z tej strony" and a department or a company, in a voice that does not go on about somebody else
    /// ("This is Tom. He joins us.").
    private static func mayBeTheSpeaker(_ sentence: Sentence, after index: Int) -> Bool {
        let next = sentence.next.drop(while: goingOn.contains)
        guard !(next.first.map(otherSubjects.contains) ?? false), let stop = statementEnd(sentence, after: index)
        else { return false }
        var place = index
        if let suffix = suffixes.first(where: { sentence.words[place..<stop].starts(with: $0) }) {
            place += suffix.count
        }
        return place == stop || namesAffiliation(sentence, place..<stop)
    }

    /// Where what the sentence states ends: at its end, or where a closing check of the sound starts. Nil when it
    /// asks anything else ("It's Tom, right?").
    private static func statementEnd(_ sentence: Sentence, after index: Int) -> Int? {
        guard sentence.isQuestion else { return sentence.words.count }
        return soundChecks.lazy.map { (start: sentence.words.count - $0.count, words: $0) }.first {
            $0.start >= index && sentence.parted[$0.start] && sentence.words[$0.start...].elementsEqual($0.words)
        }?.start
    }

    /// "z działu prawnego", "from the sales team", "z firmy Orbis": "z" or "from", then only words of departments and
    /// companies, and after the word for a company its name, with no punctuation between them.
    private static func namesAffiliation(_ sentence: Sentence, _ range: Range<Int>) -> Bool {
        let words = sentence.words
        guard affiliationLeads.contains(words[range.lowerBound]),
            !range.dropFirst().contains(where: { sentence.parted[$0] })
        else { return false }
        var first = range.lowerBound + 1
        if first < range.upperBound, words[first] == "the" { first += 1 }
        guard first < range.upperBound else { return false }
        let company = (first..<range.upperBound).first { companies.contains(words[$0]) } ?? range.upperBound
        return (first..<range.upperBound).allSatisfy {
            affiliations.contains(words[$0]) || ($0 > company && sentence.capitalised[$0])
        }
    }

    /// Words a speaker says only of themselves.
    private static let ownWords: [[String]] = [
        ["nazywam", "sie"], ["sie", "nazywam"], ["mam", "na", "imie"], ["moje", "nazwisko"],
        ["moje", "nazwisko", "to"], ["moje", "imie"], ["moje", "imie", "to"], ["my", "name", "is"],
        ["my", "name", "s"], ["jestem"], ["i", "m"], ["i", "am"],
    ]

    /// Words that introduce the speaker and also speak of somebody else.
    private static let sharedWords: [[String]] = [
        ["tu"], ["mowi"], ["z", "tej", "strony"], ["this", "is"], ["it", "s"],
    ]

    private static let suffixes: [[String]] = [["z", "tej", "strony"], ["here"], ["speaking"]]

    private static let greetings: Set<String> = [
        "dzien", "dobry", "wieczor", "czesc", "hej", "siema", "witam", "witajcie", "halo", "serdecznie", "wszystkim",
        "wszystkich", "panstwa", "panstwu", "milo", "mi", "tak", "a", "i", "no", "ja", "wiec", "dobrze", "dobra",
        "okej", "ok", "hi", "hello", "hey", "good", "morning", "afternoon", "evening", "everyone", "everybody", "all",
        "folks", "there", "so", "and", "yes", "yeah", "well", "okay", "right", "sorry", "um", "uh",
    ]

    /// Greetings that carry on from what was said before.
    private static let goingOn: Set<String> = ["a", "i", "no", "and", "so"]

    /// Words that make the sentence somebody's words: "He said, I'm Tom", "Jestem Kasia, powiedziała".
    private static let reported: Set<String> = [
        "said", "says", "told", "asked", "mowi", "mowil", "mowila", "powiedzial", "powiedziala", "pisze", "napisal",
        "napisala", "cytuje",
    ]

    /// Earlier words after which the sentence quotes or only supposes: "If I'm Tom", "Załóżmy: jestem Adam".
    private static let sayings = reported.union([
        "say", "powiedz", "powiedzcie", "if", "suppose", "imagine", "gdyby", "gdybym", "jesli", "jezeli", "jakby",
        "zalozmy", "powiedzmy",
    ])

    /// Words that are never the surname after a name, whatever their capital ("I'm Tom I'll…").
    private static let notSurnames: Set<String> = [
        "z", "ze", "od", "i", "tutaj", "jeszcze", "ponownie", "from", "with", "and", "here", "speaking", "again", "by",
    ]

    /// The words of a question about a person.
    static let who: Set<String> = [
        "who", "whose", "whom", "kto", "kogo", "komu", "kim", "czyj", "czyja", "czyje", "czyim",
    ]

    /// The words of a supposed case or a rehearsed scene, in the sentence of the name or the one before.
    private static let staged: [[String]] = [
        ["pretend"], ["imagine"], ["let", "s", "rehearse"], ["role", "play"], ["in", "this", "example"],
        ["for", "the", "example"], ["wyobraz"], ["wyobrazcie"], ["przyjmijmy"], ["zalozmy"], ["scenka"], ["scenke"],
        ["na", "przyklad", "jestem"],
    ]

    private static let teams: Set<String> = ["team", "zespol"]

    /// How a next sentence about somebody else starts.
    private static let otherSubjects: Set<String> = ["he", "she", "on", "ona"]

    /// The questions that only ask whether the speaker is heard, as a whole.
    private static let soundChecks: [[String]] = [
        ["slychac", "mnie"], ["czy", "mnie", "slychac"], ["slyszycie", "mnie"], ["czy", "mnie", "slyszycie"],
        ["slyszysz", "mnie"], ["can", "you", "hear", "me"], ["can", "everyone", "hear", "me"],
    ]

    private static let affiliationLeads: Set<String> = ["z", "ze", "from"]

    /// The words for a company, which its own name may follow.
    private static let companies: Set<String> = ["firmy", "spolki", "agencji"]

    /// The words of a department or a company.
    private static let affiliations: Set<String> = [
        "dzialu", "wydzialu", "departamentu", "zespolu", "pionu", "oddzialu", "biura", "firmy", "spolki", "agencji",
        "finansow", "ksiegowosci", "marketingu", "sprzedazy", "zakupow", "logistyki", "produkcji", "produktu",
        "projektu", "rozwoju", "kadr", "obslugi", "wsparcia", "klienta", "prawnego", "hr", "it",
        "team", "department", "office", "finance", "accounting", "marketing", "sales", "design", "engineering",
        "product", "support", "legal", "operations", "purchasing", "logistics", "customer", "success", "security",
        "research", "data",
    ]
}
