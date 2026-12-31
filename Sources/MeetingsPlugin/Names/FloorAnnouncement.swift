import Foundation

/// Whether the words around a name give that person the floor ("Pan radny Kowalski, bardzo proszę.", "Jeszcze pani
/// radna Nowak.", "Głos zabierze pan Lis.", "Mrs Baker, please go ahead."). The notes model often calls such a line a
/// vocative, and a title with a name even an introduction; `NameEvidenceGuard` reads it as an announcement whatever
/// the model said, because an announcement alone names nobody (`SpeakerNameResolver`).
///
/// Besides fixed phrases it reads the shape of a call by name: only filler or courtesy before the name, at most an
/// appositive after it ("z klubu Razem", "from the east ward"), and a "proszę" or "please" there or in the sentence
/// beside it. A request ("proszę to wysłać") and somebody asking for the floor ("proszę o głos w sprawie dróg") give
/// nobody the floor.
///
/// Pure. The words are those of `NotesText.tokens`: lowercase, without diacritics. A shape that is not read here
/// stays what the model called it.
enum FloorAnnouncement {
    /// `sentence` is one sentence of the transcript, `name` the places of the name's words in it, `capitalised`
    /// which words the transcript writes with a capital, `isQuestion` whether the sentence ends with "?",
    /// `previous` and `next` the sentences beside it (a line may be cut in two).
    static func holds(
        sentence: [String], capitalised: [Bool], name: Range<Int>, isQuestion: Bool, previous: [String],
        next: [String]
    ) -> Bool {
        var end = name.upperBound
        // A surname the proposal left out belongs to the name.
        while end < sentence.count, end - name.upperBound < 2, capitalised[end], !isNoSurname(sentence[end]) {
            end += 1
        }
        // So do the given names between a title and the name ("pan radny Jan Kowalski"); without a title before
        // them the words are not names ("Dziękuję, …", "Teraz …").
        var start = name.lowerBound
        var given = start
        while given > 0, start - given < 2, capitalised[given - 1], !honorifics.contains(sentence[given - 1]) {
            given -= 1
        }
        if given > 0, honorifics.contains(sentence[given - 1]) { start = given }
        var titled = false
        while start > 0, honorifics.contains(sentence[start - 1]) {
            titled = true
            start -= 1
        }
        let before = Array(sentence[0..<start])
        let after = Array(sentence[end...])

        // "Tu Ewa", "Nazywam się Kowalski": the speaker names themselves.
        if introductions.contains(where: { before.suffix($0.count).elementsEqual($0) }) { return false }

        if closings.contains(after) || openings.contains(where: { after.starts(with: $0) }) { return true }
        if leads.contains(where: { before.suffix($0.count).elementsEqual($0) }) { return true }
        if givesTheVoice(before) { return true }

        // Everything below is a call by name.
        guard before.allSatisfy({ fillers.contains($0) || courtesy.contains($0) }) else { return false }
        // "Proszę, Marek." and "Please, Anna." only when nothing follows: "Proszę, Marku, zrób to" is a request.
        // With a title it is the floor whatever follows ("Proszę, pan Kowalski, ma pan trzy minuty"), unless it asks.
        if before.contains(where: cores.contains), after.isEmpty || (titled && !isQuestion) { return true }

        let appositive = after.first.map(appositiveOpeners.contains) == true
        let reach = appositive ? min(after.count, longestAppositive + 1) : min(after.count, 1)
        guard
            let polite = (0..<reach).first(where: {
                after[$0...].prefix(while: courtesy.contains).contains(where: cores.contains)
            })
        else {
            guard !isQuestion, after.isEmpty || (appositive && after.count <= longestAppositive) else { return false }
            // A title and a name as a sentence of their own ("Pan radny Kowalski."), or the line cut in two.
            return (titled && after.isEmpty) || isCourtesyAlone(next) || givesTheVoice(previous)
        }
        let run = after[polite...].prefix(while: courtesy.contains)
        let rest = Array(after[run.endIndex...])
        // "Bardzo proszę o głos." may be the chair; with words after it, it is somebody asking for the floor.
        if rest.isEmpty || rest == ["o", "glos"] || run.contains("ahead")
            || floorObjects.contains(where: { rest.starts(with: $0) })
        {
            return true
        }
        // Further words of the chair after a title or a whole name, not a request to the person named.
        guard titled || end - name.lowerBound >= 2, !isQuestion else { return false }
        guard run.contains("prosze") else { return englishContinuations.contains(rest[0]) }
        return rest[0] != "o" && !rest.prefix(3).contains(where: isRequestedDoing)
    }

    /// "Głos zabierze", "udzielam głosu", "proszę o zabranie głosu" as the words that end `words`.
    private static func givesTheVoice(_ words: [String]) -> Bool {
        let phrase = words.reversed().prefix {
            voice.contains($0) || floorVerbs.contains($0) || courtesy.contains($0) || $0 == "o"
        }
        return phrase.contains(where: voice.contains) && phrase.contains(where: floorVerbs.contains)
    }

    /// A sentence that is nothing but "proszę", "bardzo proszę", "please go ahead", perhaps with what the next
    /// speaker's thanks add to it.
    private static func isCourtesyAlone(_ words: [String]) -> Bool {
        let run = words.prefix(while: courtesy.contains)
        guard run.contains(where: cores.contains) else { return false }
        let rest = Array(words[run.endIndex...])
        return rest.first.map(thanks.contains) ?? true || floorObjects.contains(where: { rest.starts(with: $0) })
    }

    /// A word after the name that no surname is, even with a capital at the start of a cut line.
    private static func isNoSurname(_ word: String) -> Bool {
        courtesy.contains(word) || appositiveOpeners.contains(word)
    }

    /// A Polish infinitive that is not a way of taking the floor: "proszę sprawdzić" asks for work.
    private static func isRequestedDoing(_ word: String) -> Bool {
        word.count >= 3 && word.hasSuffix("c") && !floorInfinitives.contains(word)
    }

    static let honorifics: Set<String> = [
        "pan", "pani", "pana", "panu", "panie", "pania", "radny", "radna", "radnego", "radnej", "radnemu", "posel",
        "posla", "poslanka", "poslanki", "marszalek", "marszalka", "minister", "ministra", "senator", "senatora",
        "doktor", "profesor", "prezes", "prezesa", "dyrektor", "dyrektora", "wojt", "burmistrz", "starosta", "soltys",
        "przewodniczacy", "przewodniczaca", "sekretarz", "skarbnik", "naczelnik", "kierownik", "mister", "mrs", "mr",
        "ms", "miss", "doctor", "dr", "professor", "prof", "chair", "chairman", "chairwoman", "councillor",
        "councilor", "president", "director", "sir", "madam",
    ]

    private static let introductions: [[String]] = [
        ["nazywam", "sie"], ["mam", "na", "imie"], ["jestem"], ["tu"], ["i", "m"], ["i", "am"], ["my", "name", "is"],
        ["this", "is"],
    ]

    /// What gives the floor when it is all that follows the name.
    private static let closings: Set<[String]> = [
        ["prosze"], ["prosze", "bardzo"], ["please"], ["prosze", "o", "glos"],
    ]

    /// What gives the floor when it follows the name, whatever comes after.
    private static let openings: [[String]] = [
        ["prosze", "bardzo", "ma"], ["prosze", "ma"], ["prosze", "o", "zabranie", "glosu"], ["prosze", "dziekuje"],
        ["ma", "glos"], ["ma", "pan", "glos"], ["ma", "pani", "glos"], ["ma", "teraz", "glos"],
        ["zabierze", "glos"], ["zabiera", "glos"], ["teraz", "ty"], ["twoja", "kolej"], ["go", "ahead"],
        ["over", "to", "you"], ["you", "have", "the", "floor"], ["the", "floor", "is", "yours"],
        ["take", "it", "away"],
        ["you", "re", "up"], ["you", "are", "up"], ["you", "re", "next"], ["your", "turn"],
    ]

    /// What gives the floor when it stands right before the name (and its title).
    private static let leads: [[String]] = [
        ["glos", "ma"], ["glos", "zabiera"], ["oddaje", "glos"], ["oddaje", "glosu"], ["udzielam", "glosu"],
        ["zapraszam"], ["zapraszamy"], ["poprosze"], ["poprosimy"], ["prosimy"], ["teraz"], ["nastepny"], ["nastepna"],
        ["nastepnie"], ["kolejny"], ["kolejna"], ["the", "floor", "goes", "to"], ["i", "give", "the", "floor", "to"],
        ["please", "welcome"], ["over", "to"], ["over", "to", "you"], ["let", "s", "hear", "from"], ["go", "ahead"],
        ["next", "up"], ["next", "is"], ["your", "turn"], ["you", "re", "up"], ["teraz", "ty"],
    ]

    /// The words for the floor and the verbs that give it, in either order, with courtesy between them.
    private static let voice: Set<String> = ["glos", "glosu"]
    private static let floorVerbs: Set<String> = [
        "ma", "zabierze", "zabiera", "otrzymuje", "otrzyma", "oddaje", "oddajemy", "oddam", "udzielam", "udzielamy",
        "udziele", "przekazuje", "przekazujemy", "zabranie",
    ]

    private static let courtesy: Set<String> = [
        "prosze", "poprosze", "prosimy", "bardzo", "uprzejmie", "serdecznie", "teraz", "please", "kindly", "go",
        "ahead", "now",
    ]

    /// The words of a courtesy that make it one.
    private static let cores: Set<String> = ["prosze", "poprosze", "please", "ahead"]

    /// What may stand before a call by name. Thanks are not here: "Dziękuję, panie Kowalski" closes a turn.
    private static let fillers: Set<String> = [
        "tak", "jeszcze", "teraz", "dobrze", "dobra", "to", "a", "i", "no", "wiec", "okej", "ok", "w", "takim", "razie",
        "nastepny", "nastepna", "nastepnie", "kolejny", "kolejna", "and", "now", "next", "okay", "right", "so", "then",
        "yes", "well",
    ]

    /// What an appositive after the name starts with, and how many words it may have.
    private static let appositiveOpeners: Set<String> = honorifics.union([
        "z", "ze", "od", "klub", "klubu", "from", "of", "for",
    ])
    private static let longestAppositive = 6

    /// What after "proszę" or "please" still gives the floor.
    private static let floorObjects: [[String]] = [["o", "zabranie", "glosu"], ["zabrac", "glos"]]
    private static let floorInfinitives: Set<String> = [
        "zabrac", "podejsc", "zaczynac", "rozpoczac", "kontynuowac",
    ]
    private static let englishContinuations: Set<String> = [
        "and", "but", "briefly", "you", "we", "your", "the",
    ]
    private static let thanks: Set<String> = ["dziekuje", "dziekujemy", "thank", "thanks"]
}
