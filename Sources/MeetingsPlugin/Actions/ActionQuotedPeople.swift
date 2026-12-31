import Foundation

/// Whom a card may be about: those its quotes can mean and those in its field. A card with more than one of them asks,
/// under the question whether it is two things, and names them all; nobody is chosen, taken off or written into a field.
struct ActionQuotedPeople: Sendable {
    /// One person, with every form of their name that the meeting or the writer has.
    private let people: [(name: String, forms: [[String]])]
    private let speakers: [String]
    /// Every name of the user.
    private let own: [[String]]
    private let isEnglish: Bool

    /// `speakers` without the user. `written`: everybody the writer named as a person. Of two names of one person the
    /// first is shown. `user`: every name of the user, who is never one of them.
    init(speakers: [String], guests: [String], written: [String], user: [String], isEnglish: Bool) {
        enum List { case speaker, guest, written }
        let names =
            speakers.map { ($0, List.speaker) } + guests.map { ($0, List.guest) } + written.map { ($0, List.written) }
        self.speakers = speakers
        own = (user + ["user", "the user", "uzytkownik"]).map(ActionText.fullName).filter { !$0.isEmpty }
        var people: [(name: String, forms: [[String]])] = []
        var voices = 0
        for (name, list) in names {
            let words = ActionText.fullName(name)
            // "#sales" is a channel and "Speaker 2" a label.
            guard !words.isEmpty, !name.contains("#"), !NotesGuard.isGenericLabel(name), !Self.isAny(of: own, words)
            else {
                continue
            }
            if people.contains(where: { $0.forms.contains(words) }) { continue }
            // Two voices and two guests are two people, but "Ola Nowak" of the invite is the voice labelled "Ola".
            // The writer may give a name in any form. A name two people answer to stands on its own.
            let same = people.indices.filter { index in
                people[index].forms.allSatisfy { form in
                    let (one, other) = (Set(words), Set(form))
                    return switch list {
                    case .speaker: false
                    case .guest: index < voices && (one.isSubset(of: other) || other.isSubset(of: one))
                    case .written: Self.areOne(words, form)
                    }
                }
            }
            if same.count == 1 {
                people[same[0]].forms.append(words)
            } else {
                people.append((ActionGuard.cleanName(name), [words]))
                if list == .speaker { voices = people.count }
            }
        }
        self.people = people
        self.isEnglish = isEnglish
    }

    /// Adds everybody the card may be about to the names it asks about, where that is more than one person, and on a
    /// card that asks anyway also the one person of its quotes who stands nowhere on it. Nothing else of the card
    /// changes, except that whom it asks about here is not said to be left out too.
    func ask(about quotes: [String], on content: inout NewActionContent) {
        var onCard = content.fields.flatMap { field -> [String] in
            guard case .people(let people) = field.value else { return [] }
            return people.map(\.name)
        }
        var (names, isSeveral) = read(quotes, field: onCard)
        if !isSeveral {
            guard Self.asks(content) else { return }
            // A task that asks who does it offers everybody who speaks in the meeting.
            if content.flags.ownerUnknown { onCard += speakers }
            names = names.filter { !Self.isNamed($0, among: onCard + (content.flags.leftOut ?? [])) }
        }
        guard !names.isEmpty else { return }
        // Those of `names` are each their own person, however alike they look ("Jacek", "Jacka").
        let asked = content.flags.mergedPeople ?? []
        let listed = asked + names.filter { !Self.isNamed($0, among: asked) }
        content.flags.mergedPeople = listed
        let left = content.flags.leftOut?.filter { !Self.isNamed($0, among: listed) }
        content.flags.leftOut = left?.isEmpty == false ? left : nil
    }

    /// Those the quotes can mean, in the order of their words, then the rest of the field, and whether that is more
    /// than one person: nobody can be meant by every name. So one word that two people answer to is one person, and so
    /// are a first name and a surname, while two in the field are always two.
    func read(_ quotes: [String], field: [String] = []) -> (names: [String], isSeveral: Bool) {
        var all = people.map(\.name)
        // Whoever is in the field is meant too; a name that is no one person's here is its own.
        let onField = field.compactMap { name -> Set<Int>? in
            let words = ActionText.fullName(name)
            guard !words.isEmpty, !name.contains("#"), !Self.isAny(of: own, words) else { return nil }
            var same = people.indices.filter { people[$0].forms.contains(words) }
            if same.isEmpty {
                same = people.indices.filter { people[$0].forms.allSatisfy { Self.areOne(words, $0) } }
            }
            if same.count == 1 { return [same[0]] }
            all.append(ActionGuard.cleanName(name))
            return [all.count - 1]
        }
        let meant = quotes.flatMap { meant(in: $0) } + onField
        guard let first = meant.first else { return ([], false) }
        let isSeveral = meant.reduce(first) { $0.intersection($1) }.isEmpty
        var found: [Int] = []
        for index in meant.flatMap({ $0.sorted() }) where !found.contains(index) { found.append(index) }
        return (found.map { all[$0] }, isSeveral)
    }

    /// Whether the quote says for certain a name of one of `listed` who is not among `onCard`. It changes nothing on
    /// a card: only a sentence about the quote hangs on it, so any doubt about a word is `false`.
    func namesSomebodyElse(_ quote: String, listed: [String], onCard: [String]) -> Bool {
        meant(in: quote, isStrict: true).contains { meant in
            guard meant.count == 1, let index = meant.first else { return false }
            let forms = people[index].forms
            return listed.contains { Self.isNamed($0, by: forms) } && !onCard.contains { Self.isNamed($0, by: forms) }
        }
    }

    /// Whether every word of the quote that is written as a name is certainly of one of `recipients`, of the user or
    /// of `speaker`. Only a sentence about the quote hangs on it, so any doubt is `false`: a name nobody here has, a
    /// company or a town, a word two people answer to.
    func namesNobodyElse(_ quote: String, recipients: [String], speaker: String?) -> Bool {
        let known = (recipients + [speaker].compactMap { $0 }).map(ActionText.fullName).filter { !$0.isEmpty }
        let allowed = Set(
            people.indices.filter { index in
                known.contains { words in people[index].forms.contains { Self.areOne(words, $0) } }
            })
        guard meant(in: quote).allSatisfy({ $0.isSubset(of: allowed) }) else { return false }
        let folded = ActionText.folded(quote)
        return zip(folded.tokens, folded.ranges).enumerated().allSatisfy { place, part in
            let (text, range) = part
            let written = String(quote.unicodeScalars[range])
            guard ActionNames.isCapitalised(written) else { return true }
            let isStart =
                place == 0 || folded.gap(before: place, in: quote).contains { ".!?…".unicodeScalars.contains($0) }
            // In Polish a weekday takes a capital only where it opens a sentence or is somebody's surname.
            if isEnglish, written == "I" || !isStart && ActionDateResolver.isWeekday(text) { return true }
            let meant = people.indices.filter { people[$0].forms.joined().contains { Self.isCase(text, of: $0) } }
            let isUser = own.joined().contains { Self.isCase(text, of: $0) }
            if !meant.isEmpty || isUser {
                // "Daniela" may be Daniel's case or a woman nobody here has.
                let mayBeAWoman =
                    ActionSiblingNames.isWomanOfAPair(text)
                    && !(people.map { Array($0.forms.joined()) } + own).joined().contains(text)
                return !mayBeAWoman && meant.allSatisfy(allowed.contains)
            }
            return isStart && Self.opensWithoutAName.contains(written.lowercased())
        }
    }

    /// The name as it is, or in one of its cases.
    private static func isCase(_ word: String, of name: String) -> Bool {
        word == name || ActionText.isForm(word, of: name) && !ActionText.isNeverForm(word, of: name)
    }

    /// The only words that pass for no name where they open a sentence with a capital: whole words with their signs,
    /// which are the speaker's own pronoun, a few promises in the first person and an agreement. None is a name or a
    /// surname. Any other word there may be somebody, so nothing is taken from the word lists of other rules.
    private static let opensWithoutAName: Set<String> = [
        "ja", "i", "we", "wyślę", "prześlę", "podeślę", "napiszę", "przygotuję", "dodam", "dopiszę", "sprawdzę",
        "umówię", "zadzwonię", "zaproszę", "dobrze", "jasne", "ok", "okej", "okay",
    ]

    /// Whom each name in the quote can mean, for the names that can mean anybody here. Words that stand side by side
    /// and can mean one person are one name ("Tomkowi Lisowi"). `isStrict`: only a word written as a name that is no
    /// word of its own, no day and nothing of the user's, and no loose match of letters; where a sentence begins,
    /// which writes every word with a capital, only the name as it is.
    private func meant(in quote: String, isStrict: Bool = false) -> [Set<Int>] {
        let folded = ActionText.folded(quote)
        var names: [Set<Int>] = []
        var end: String.Index?
        for (place, (text, range)) in zip(folded.tokens, folded.ranges).enumerated() {
            let written = String(quote.unicodeScalars[range])
            let word = ActionNames.Word(
                text: text, written: written.lowercased(), isCapitalised: ActionNames.isCapitalised(written),
                startsClause: false)
            let heard = ActionNames(words: [word], isEnglish: isEnglish).mentioned(
                among: people.map { Array($0.forms.joined()) })
            // "Friday" is no form of "Frida", while "June" is June's own name.
            let isDay = ActionDateResolver.isWeekday(text) || ActionDateResolver.isMonthName(text)
            let mayDecline = !isStrict && !isEnglish && !isDay && word.isCapitalised
            if isStrict {
                guard word.isCapitalised, !isDay, !ActionGuard.ordinaryNames.contains(text),
                    !own.joined().contains(where: { ActionText.isForm(text, of: $0) })
                else { continue }
            }
            let isStart =
                place == 0 || folded.gap(before: place, in: quote).contains { ".!?…".unicodeScalars.contains($0) }
            let meant = Set(
                people.indices.filter { index in
                    people[index].forms.joined().contains { name in
                        if isStrict && isStart && text != name { return false }
                        // "Wincentemu" is no form of "Wincenty" for whom a mail is to, and counts here.
                        let isForm =
                            heard.contains(index) && (text == name || !isDay && ActionText.isForm(text, of: name))
                            || mayDecline && NotesText.wordsMatch(name, text)
                        return isForm && !ActionText.isNeverForm(text, of: name)
                    }
                })
            guard !meant.isEmpty else { continue }
            let isBeside =
                end.map { quote.unicodeScalars[$0..<range.lowerBound].allSatisfy(\.properties.isWhitespace) } ?? false
            if isBeside, let last = names.last, !last.isDisjoint(with: meant) {
                names[names.count - 1] = last.intersection(meant)
            } else {
                names.append(meant)
            }
            end = range.upperBound
        }
        return names
    }

    /// Whether a name may be one of the forms of a person; an empty one may be anybody's.
    private static func isNamed(_ name: String, by forms: [[String]]) -> Bool {
        let words = ActionText.fullName(name)
        return words.isEmpty || forms.contains { areOne(words, $0) }
    }

    private static func isAny(of names: [[String]], _ words: [String]) -> Bool {
        names.contains { areOne($0, words) }
    }

    /// One name is the other in some case, or calls them ("Kubo" of Kuba).
    private static func areOne(_ one: [String], _ other: [String]) -> Bool {
        ActionNames.areSame(one, other, apart: []) || ActionSiblingNames.isCall(one, of: other)
            || ActionSiblingNames.isCall(other, of: one)
    }

    private static func isNamed(_ name: String, among names: [String]) -> Bool {
        let words = ActionText.fullName(name)
        return names.contains { areOne(ActionText.fullName($0), words) }
    }

    private static func asks(_ content: NewActionContent) -> Bool {
        content.flags.state(content.readiness.state) != .ready || content.flags.asksForFile
            || content.flags.asksAboutMergedPeople
            || MeetingActionMapping.asksGuests(flags: content.flags, fields: content.fields)
    }
}
