import LintelKit

/// A man's and a woman's first name that differ by the ending ("Simon" and "Simone", "Daniel" and "Daniela"), and
/// whether a word of a quote certainly means the other one of the two as whom a mail goes to or an event invites
/// (LIN-124). Only a listed pair, only a form the other name alone has, and only where it stands as that addressee:
/// any doubt keeps the person on the card. Pure.
enum ActionSiblingNames {
    /// `words[index]` is the other name of `name`'s pair, said as whom it is for. `words`: its sentence; `name`: the
    /// folded first name of the person on the card.
    static func isOtherAddressee(
        _ index: Int, in words: [ActionNames.Word], beside name: String, kind: ActionKind, isEnglish: Bool
    ) -> Bool {
        guard words[index].isCapitalised, let form = form(of: words[index], beside: name, isEnglish: isEnglish) else {
            return false
        }
        let clause = clause(of: index, in: words)
        // "Wyślę ci ofertę dla Simona", "Porozmawiam z Paulem i wyślę ci wycenę": said to the one it goes to, in
        // whichever clause.
        if words.contains(where: { (isEnglish ? englishListener : listener).contains($0.text) }) {
            return false
        }
        let lead = lead(of: index, in: words)
        let before = lead.map { words[$0].text }
        if isEnglish {
            // "Simon's notes" are notes.
            if index + 1 < words.count, words[index + 1].text == "s", !words[index + 1].startsClause { return false }
            guard let lead, let before else { return false }
            if before == "to" { return !(lead > 0 && talk.contains(words[lead - 1].text)) }
            if before == "with" {
                return kind == .event || clause.contains { sharing.contains(words[$0].text) }
            }
            return englishLeads.contains(before)
        }
        if let before, otherRoles.contains(before) { return false }
        // "Dam znać Simonowi i wyślę ofertę": the offer is not said to be Simon's.
        guard clause.contains(where: { isSendVerb(words[$0].text) }) else { return false }
        if let lead, before == "z" || before == "ze" {
            // "Po rozmowie z Simonem", "rozmawiałam z Simonem": what was done before.
            if words[..<lead].suffix(2).contains(where: { $0.text == "po" || isPast($0.text) }) { return false }
            // "Wyślę ofertę razem z Simonem": company, unless the verb reaches them.
            return kind == .event || clause.contains { isReaching(words[$0].text) }
        }
        switch form {
        case .clear: return true
        // "Wyślę jutro Simona prezentację": only "do", "dla" or an invitation makes it whom it is for.
        case .genitive:
            return before.map { ["do", "dla"].contains($0) || $0.hasPrefix("zapros") || $0.hasPrefix("zaprasz") }
                ?? false
        // "Wyślę raport Danieli" may be the report of Daniela. At the start of the clause "Adrianie" may call
        // Adrian, also with no comma written.
        case .dative, .calling:
            guard let before else { return form == .dative }
            return addresseeLeads.contains(before) || isSendVerb(before)
        }
    }

    // MARK: Whom the words of a mention name

    /// A name as it is compared between mentions, and what the words say of its first name.
    struct Read: Equatable, Sendable {
        var name: [String]
        /// The nominatives the words allow, for a first name on no listed pair; empty where nothing is said of it.
        var forms: Set<String> = []

        /// The writer made the name out of the word said, rather than copying it.
        var isDerived = false
        /// The writer copied a word that may call somebody ("Maćku", "Kubo").
        var isCalled = false
        /// Every time the words say the surname beside the first name, it stands in a case ("Karola Nowaka").
        var isSurnameInCase = false

        /// The word that called them is a form of the other's first name, and nothing else is said of either.
        func calls(_ other: Read) -> Bool {
            guard isCalled, let first = other.name.first, forms.contains(first) else { return false }
            return name.dropFirst().isEmpty || other.name.dropFirst().isEmpty
                || name.dropFirst() == other.name.dropFirst()
        }

        func isAnother(than other: Read) -> Bool {
            if ActionNames.areOfAPair(name, other.name) { return true }
            if ActionSiblingNames.areFinalAApart(self, other) { return true }
            guard !forms.isEmpty, !other.forms.isEmpty else { return false }
            let isRuledOut =
                isDerived && name.first.map { !other.forms.contains($0) } == true
                || other.isDerived && other.name.first.map { !forms.contains($0) } == true
            guard forms.isDisjoint(with: other.forms) || name.first != other.name.first && isRuledOut else {
                return false
            }
            return forms.contains { one in
                other.forms.contains {
                    ActionSiblingNames.isOneFamily(one, $0) || ActionSiblingNames.isShortFor(one, $0)
                }
            }
        }
    }

    /// `name` (folded words) as it is compared between mentions, by the words of the quote and never by the writer's
    /// spelling, so two alike names are two people and the cases of one name are one. A first name of a listed pair is
    /// put as the words have it: "do Daniela" is Daniel, "Danieli" is Daniela; a word that reads either way means the
    /// one of the two who is in the meeting, and with neither or both it is "?daniel". Of any other first name, the
    /// words say which nominatives it may be (`forms(of:in:)`), and a doubt stays with both.
    /// `words`: the sentence; `quoted`: the quote's place in it; `meeting`: the folded names of its people.
    static func compared(
        _ name: [String], words: [ActionNames.Word], quoted: Range<Int>, meeting: [[String]], isEnglish: Bool
    ) -> Read {
        let isEnglish = isInEnglish(words, meeting: isEnglish)
        for (place, part) in name.enumerated() {
            // The writer may give a case of a "-sław" ("Radosławy"), which is of the pair all the same.
            let named = bases(part).filter { $0.hasSuffix("slaw") || $0.hasSuffix("slawa") }
            let candidates = (pairs + pairs(of: part) + named.flatMap(pairs(of:))).filter { pair in
                [pair.man, pair.woman].contains { $0 == part || ActionText.isForm(part, of: $0) }
            }
            var found: (pair: (man: String, woman: String), isWoman: Set<Bool>)?
            /// Every word of the quote that says something reads two ways.
            var isDoubtful = false
            var isSaid = false
            var isCall = false
            for pair in candidates {
                let reads = whomFor(quoted, in: words)
                    .map { sexes(of: $0, in: words, pair: pair, isEnglish: isEnglish) }
                    .filter { !$0.isEmpty }
                let isSpelled = part == pair.man || part == pair.woman
                if !reads.isEmpty {
                    // A word that is certain says it over one that is not.
                    let certain = reads.filter { $0.count == 1 }
                    isDoubtful = certain.isEmpty
                    var said = (isDoubtful ? reads : certain).reduce(into: Set()) { $0.formUnion($1) }
                    // Another word of the same quote may be the one the writer spelled ("Janowi i Janie").
                    if isSpelled, !said.contains(part == pair.woman),
                        reads.contains(where: { $0.count > 1 && $0.contains(part == pair.woman) })
                    {
                        said = [false, true]
                    }
                    found = (pair, said)
                    isSaid = true
                    isCall = whomFor(quoted, in: words).contains { mayCall($0, in: words) }
                    break
                }
                if isSpelled, found == nil { found = (pair, [part == pair.woman]) }
            }
            guard let found else { continue }
            // No word is a form of the pair: another name may be what was said ("Daniel" for the writer's "Dan").
            if !isSaid {
                let other = unlisted(name, words: words, quoted: quoted, meeting: meeting, isEnglish: isEnglish)
                if other.name != name { return other }
            }
            var isWoman = found.isWoman
            let areBothHere = [found.pair.man, found.pair.woman].allSatisfy { first in
                meeting.contains { $0.contains(first) }
            }
            // The sentence names both, or calls one of two who are not both here: the writer's spelling says which.
            if isWoman.count > 1, !isDoubtful || isCall && !areBothHere,
                part == found.pair.man || part == found.pair.woman
            {
                isWoman = [part == found.pair.woman]
            }
            if isWoman.count > 1 {
                let here = [found.pair.man, found.pair.woman].map { first in meeting.contains { $0.contains(first) } }
                // A doubtful word is the one who is here, unless the writer spelled the other.
                let isAgainstWriter = isDoubtful && part == (here[1] ? found.pair.man : found.pair.woman)
                if here[0] != here[1], !isAgainstWriter { isWoman = [here[1]] }
            }
            var name = name
            if isWoman.count > 1 {
                name[place] = "?" + found.pair.man
                return Read(name: name, forms: [found.pair.man, found.pair.woman])
            }
            name[place] = isWoman.contains(true) ? found.pair.woman : found.pair.man
            return Read(name: name)
        }
        return unlisted(name, words: words, quoted: quoted, meeting: meeting, isEnglish: isEnglish)
    }

    /// The first name of `name`, on no listed pair, as the words of the quote allow it. An adjectival surname has its
    /// own rule (`ActionText.isForm`).
    private static func unlisted(
        _ name: [String], words: [ActionNames.Word], quoted: Range<Int>, meeting: [[String]], isEnglish: Bool
    ) -> Read {
        // By the ending and the length of a surname: "Jacka" is a first name.
        guard let part = name.first,
            part.count < 7 || !["ski", "ska", "cki", "cka", "dzki", "dzka"].contains(where: part.hasSuffix)
        else {
            return Read(name: name)
        }
        // "Kate Smith" and "Katie Smith" are one: the surname points to them.
        if isEnglish, name.count > 1 { return Read(name: name) }
        let heard = whomFor(quoted, in: words).filter { isCase($0, of: part, in: words, isEnglish: isEnglish) }
        // Names do not change in English: the word is the name. In Polish a word that may be the spelled name says it
        // more narrowly than one that may not.
        let read = heard.map { isEnglish ? [words[$0].text] : forms(of: $0, in: words, meeting: meeting) }
        let spelled = read.filter { $0.contains(part) }.min { $0.count < $1.count }
        var allowed = spelled ?? read.reduce(into: Set<String>()) { $0.formUnion($1) }
        if allowed.isEmpty { allowed = isEnglish ? [part] : bases(part) }
        // The name shown and compared: the writer's where the words may mean it.
        let common = allowed.intersection(isEnglish ? [part] : bases(part))
        var name = name
        let spoken = heard.map { words[$0].text }
        if !common.contains(part),
            let other = nominative(common.isEmpty ? allowed : common, said: spoken, written: part)
        {
            name[0] = other
        }
        let isDerived = !spoken.isEmpty && name.first.map(spoken.contains) == false
        let isCalled =
            !isEnglish && !isDerived && ["u", "o", "ie", "rze", "le", "ce", "dze"].contains(where: name[0].hasSuffix)
            && heard.contains {
                words[$0].text == name[0] && (words[$0].startsClause || $0 == 0 || mayCall($0, in: words))
            }
        let surnames = heard.compactMap { index -> String? in
            let next = index + 1
            guard name.count > 1, next < words.count, !bases(words[next].text).isDisjoint(with: bases(name[1])) else {
                return nil
            }
            return words[next].text
        }
        let isSurnameInCase = !surnames.isEmpty && surnames.allSatisfy { $0 != name[1] }
        return Read(
            name: name, forms: allowed, isDerived: isDerived, isCalled: isCalled, isSurnameInCase: isSurnameInCase)
    }

    /// Whom the quoted words say something about that the writer named nobody for: a word of the family of one of
    /// `firsts` that certainly is none of them. "Dla Simony" beside the writer's "Simon" alone.
    static func unwritten(
        _ names: [[String]], words: [ActionNames.Word], quoted: Range<Int>, meeting: [[String]], isEnglish: Bool
    ) -> [Read] {
        let isEnglish = isInEnglish(words, meeting: isEnglish)
        var result: [Read] = []
        for index in whomFor(quoted, in: words) where words[index].isCapitalised {
            var other: Read?
            var isAllowed = false
            for full in names {
                guard let first = full.first else { continue }
                let listed = (pairs + pairs(of: first)).filter { $0.man == first || $0.woman == first }
                for pair in listed {
                    let read = sexes(of: index, in: words, pair: pair, isEnglish: isEnglish)
                    if read.isEmpty { continue }
                    if read.contains(first == pair.woman) {
                        isAllowed = true
                    } else if read.count == 1 {
                        let name = read.contains(true) ? pair.woman : pair.man
                        other = Read(name: [name], forms: [name])
                    }
                }
                let isOfAPair = listed.contains {
                    !sexes(of: index, in: words, pair: $0, isEnglish: isEnglish).isEmpty
                }
                guard !isOfAPair, isCase(index, of: first, in: words, isEnglish: isEnglish) else { continue }
                let allowed = isEnglish ? [words[index].text] : forms(of: index, in: words, meeting: meeting)
                // A writer may copy a case from the words ("Pawła"), unless somebody here is called just so.
                let isCopied =
                    quoted.clamped(to: words.indices).contains { words[$0].text == first }
                    && !meeting.contains { $0.first == first }
                if allowed.contains(first) || !isEnglish && isCopied && !allowed.isDisjoint(with: bases(first)) {
                    isAllowed = true
                } else if let name = nominative(
                    allowed, said: quoted.clamped(to: words.indices).map { words[$0].text }, written: first),
                    // Beside the same surname the writer's case is the name the words have.
                    !isCaseWritten(first, of: name) || !isBeforeSurname(index, of: full, in: words)
                {
                    other = Read(name: [name], forms: allowed)
                }
            }
            if !isAllowed, let other, !result.contains(other) { result.append(other) }
        }
        return result
    }

    /// The stem of "Tomek", "Paweł", "Aleksander" or "Kacper" that lost its "e": "tomk", "pawl", "aleksandr".
    private static func hasLostE(_ stem: String) -> Bool {
        guard stem.count > 2, let last = stem.last else { return false }
        let before = stem.dropLast().suffix(1)
        if "kl".contains(last) { return !"aeiouy".contains(before) && before != String(last) }
        return last == "r" && (before == "d" || before == "p" || stem.hasSuffix("str"))
    }

    /// What such a stem may have been with its vowel back: "tomek", and where the consonant before "k" was written
    /// soft also "maciek" for "mack" ("Maćka"). Empty for another stem.
    private static func restored(_ stem: String) -> [String] {
        guard hasLostE(stem), let last = stem.last else { return [] }
        let start = String(stem.dropLast())
        let isSoft = last == "k" && ["s", "c", "n", "z"].contains(start.suffix(1))
        return (isSoft ? ["e", "ie"] : ["e"]).map { start + $0 + String(last) }
    }

    /// `ActionNames.areSame`, also where a name has the vowel back that its cases drop: `ActionNames` knows "Maćka"
    /// and "Kacprowi" from "macek" and "kacpr", not from "maciek" and "kacper".
    static func areOneName(_ first: [String], _ second: [String], apart lists: [[Set<String>]]) -> Bool {
        if ActionNames.areSame(first, second, apart: lists) { return true }
        func dropped(_ name: [String]) -> [String] {
            guard let part = name.first else { return name }
            var result = name
            if ["siek", "ciek", "niek", "ziek"].contains(where: part.hasSuffix) {
                result[0] = part.dropLast(3) + "ek"
            } else if ["per", "ster"].contains(where: part.hasSuffix) {
                result[0] = String(part.dropLast(2)) + "r"
            }
            return result
        }
        // A short first name may end like a surname: "Jacka" and her "Jacki" are one.
        func isShortLikeASurname(_ name: [String]) -> Bool {
            name.count == 1 && name[0].count < 7 && ["cka", "cki", "ska", "ski"].contains(where: name[0].hasSuffix)
        }
        let changed = (dropped(first), dropped(second))
        let isOne =
            isMisspelled(first, second)
            || isShortLikeASurname(first) && isShortLikeASurname(second) && first[0].dropLast() == second[0].dropLast()
            || changed != (first, second) && ActionNames.areSame(changed.0, changed.1)
        // Last, as it looks through every list: two entries of one list are two people.
        if !isOne { return false }
        let (one, other) = (Set(first), Set(second))
        return !lists.contains { $0.contains(one) && $0.contains(other) }
    }

    /// Beside one surname, first names a final "-a" apart ("Karol" and "Karola", "Mirek" and "Mirka") may be two
    /// people. Not where the longer one stands with its surname in the same case, which is the other's case ("Karola
    /// Nowaka"): written so, or said so every time.
    static func areFinalAApart(_ one: Read, _ other: Read) -> Bool {
        let (short, long) =
            (one.name.first?.count ?? 0) < (other.name.first?.count ?? 0) ? (one, other) : (other, one)
        guard let first = short.name.first, let longer = long.name.first, longer.hasSuffix("a"),
            short.name.count > 1, long.name.count == short.name.count
        else { return false }
        let stem = String(longer.dropLast())
        guard stem == first || restored(stem).contains(first) else { return false }
        let (surname, longerSurname) = (short.name[1], long.name[1])
        if surname == longerSurname { return !long.isSurnameInCase }
        // The shorter one's surname copied in a case, the longer one's plain.
        return bases(surname).contains(longerSurname)
    }

    /// The same surname, and a first name that lost a letter which is hardly heard.
    static func isMisspelled(_ first: [String], _ second: [String]) -> Bool {
        guard first.count > 1, first.dropFirst() == second.dropFirst() else { return false }
        return isMisspelled(first[0], second[0])
    }

    /// `written` is `name` in a case no other name has ("Marcinem", "Marcinowi"): "Marcina", "Karola" or "Mirka"
    /// may be a woman's own.
    private static func isCaseWritten(_ written: String, of name: String) -> Bool {
        ["em", "owi", "ego", "emu"].contains(where: written.hasSuffix) && bases(written).contains(name)
    }

    /// A doubled letter, the "z" of "sz", "rz", "cz", "dz" or the "h" of "ch", "th", "sh": "Krzystof", "Joana". Any
    /// other letter makes another name ("Marin" is not "Marcin").
    private static func isMisspelled(_ one: String, _ other: String) -> Bool {
        let (short, long) = one.count < other.count ? (one, other) : (other, one)
        guard long.count == short.count + 1, short.count > 3, pairs(of: short).isEmpty, pairs(of: long).isEmpty
        else { return false }
        let letters = Array(long)
        return letters.indices.dropFirst().contains { index in
            let (before, letter) = (letters[index - 1], letters[index])
            let isHardlyHeard =
                letter == before || letter == "z" && "srcd".contains(before) || letter == "h" && "cts".contains(before)
            return isHardlyHeard && String(letters[..<index] + letters[(index + 1)...]) == short
        }
    }

    /// The surname of `name` follows the word, in any case.
    private static func isBeforeSurname(_ index: Int, of name: [String], in words: [ActionNames.Word]) -> Bool {
        let next = index + 1
        guard name.count > 1, next < words.count else { return false }
        return !bases(words[next].text).isDisjoint(with: bases(name[1]))
    }

    /// A call by a form of a name's own, not another person: "Maćku" of Maciek, "Kubo" of Kuba.
    static func isCall(_ call: [String], of name: [String]) -> Bool {
        guard call.count == 1, let word = call.first, let first = name.first, word != first else { return false }
        guard word.hasSuffix("u") || word.hasSuffix("o") && word.count > 3 else { return false }
        return !pairs.contains { [$0.man, $0.woman].contains(first) && [$0.man, $0.woman].contains(word) }
            && bases(word).contains(first)
    }

    /// The word of the quote that stands for a name nobody can be shown by ("Radkowi" for "Radosław"), as it was
    /// said; `nil` where no word of the quote is like it, or the one like it is of another of `others`.
    static func saidWord(
        for first: String, besides others: [String], words: [ActionNames.Word], quoted: Range<Int>
    ) -> String? {
        let found = whomFor(quoted, in: words).first { index in
            let word = words[index].text
            return words[index].isCapitalised && (word.prefix(3) == first.prefix(3) || isOneFamily(word, first))
                && !others.contains { isOneFamily(word, $0) }
        }
        return found.map { words[$0].written.capitalized }
    }

    /// The one of the folded `names` to call somebody by: no stem without its "e"; of those the one that differs from
    /// `written` by an "-a" alone, no "-i", "-y" or "-e" of a case beside an "-a", else one that was said as it is,
    /// else the shortest.
    private static func nominative(_ names: Set<String>, said: [String], written: String) -> String? {
        let stem = written.hasSuffix("a") ? String(written.dropLast()) : written
        let hasNominative = names.contains { $0.hasSuffix("a") }
        func rank(_ name: String) -> (Int, Int, Int, Int, Int, String) {
            (
                hasLostE(name) ? 1 : 0, name == stem || name == stem + "a" ? 0 : 1,
                hasNominative && ["i", "y", "e"].contains(where: name.hasSuffix) ? 1 : 0, said.contains(name) ? 0 : 1,
                name.count, name
            )
        }
        return names.min { rank($0) < rank($1) }
    }

    /// One of two folded names begins the other: "Dan" and "Daniel".
    static func isShortFor(_ one: String, _ other: String) -> Bool {
        min(one.count, other.count) >= 3 && (one.hasPrefix(other) || other.hasPrefix(one))
    }

    /// The word at `index` is the name `first` or a case of it, or in English a longer or shorter form of it
    /// ("Katie" beside "Kate") where a name stands.
    private static func isCase(
        _ index: Int, of first: String, in words: [ActionNames.Word], isEnglish: Bool
    ) -> Bool {
        let word = words[index].text
        guard words[index].isCapitalised else { return false }
        if word == first { return true }
        // "Jun in June": a day or a month is nobody's other name.
        if isEnglish,
            ActionDateResolver.isDay(word) || ActionDateResolver.belongsToDate(word)
                || ActionDateResolver.isMonthName(word)
        {
            return false
        }
        if isOneFamily(word, first) { return true }
        guard isEnglish, isShortFor(word, first) else { return false }
        if index > 0, nameLeads.contains(words[index - 1].text) { return true }
        return words[index].startsClause && index + 1 < words.count && nameFollowers.contains(words[index + 1].text)
    }

    /// The word at `index` may be the first name `first`, by the word alone.
    static func mayBe(
        _ first: String, at index: Int, in words: [ActionNames.Word], isEnglish: Bool
    ) -> Bool {
        guard words[index].isCapitalised else { return false }
        let listed = (pairs + pairs(of: first)).filter { $0.man == first || $0.woman == first }
        guard listed.isEmpty else {
            return listed.contains {
                sexes(of: index, in: words, pair: $0, isEnglish: isEnglish).contains(first == $0.woman)
            }
        }
        if isEnglish { return words[index].text == first }
        return isOneFamily(words[index].text, first) && forms(of: index, in: words).contains(first)
    }

    /// The places of the quote whose words may say whom it is for: not after "od", which says whom it comes from.
    private static func whomFor(_ quoted: Range<Int>, in words: [ActionNames.Word]) -> [Int] {
        quoted.clamped(to: words.indices).filter { index in
            index == 0 || words[index].startsClause || !sourceLeads.contains(words[index - 1].text)
        }
    }

    /// The words are English: the sentence says it, and the meeting only where the sentence does not.
    static func isInEnglish(_ words: [ActionNames.Word], meeting: Bool) -> Bool {
        let isPolish = words.contains { word in
            polishWords.contains(word.text)
                || !word.isCapitalised && word.written.contains { "ąćęłńóśźż".contains($0) }
        }
        if isPolish { return false }
        return ActionNames(words: words, isEnglish: meeting).isEnglish
    }

    /// The places of a sentence that takes something back which say what stays: "…, tylko Oli tak", "…, but Kate
    /// still gets it". Nothing of a sentence that denies nothing.
    static func affirmed(_ words: [ActionNames.Word]) -> Set<Int> {
        var clauses: [[Int]] = []
        for index in words.indices {
            if index == 0 || words[index].startsClause || contrasts.contains(words[index].text) {
                clauses.append([])
            }
            clauses[clauses.count - 1].append(index)
        }
        func isDenied(_ clause: [Int]) -> Bool { clause.contains { denials.contains(words[$0].text) } }
        guard clauses.contains(where: isDenied) else { return [] }
        let kept = clauses.filter { clause in
            !isDenied(clause)
                && clause.contains { contrasts.contains(words[$0].text) || affirmations.contains(words[$0].text) }
        }
        return Set(kept.joined())
    }

    /// Two folded words that may be cases, or the man's and the woman's form, of names that differ only by an "-a".
    static func isOneFamily(_ one: String, _ other: String) -> Bool {
        func family(_ word: String) -> Set<String> {
            let stems = Set(bases(word).map { $0.hasSuffix("a") ? String($0.dropLast()) : $0 })
            return stems.union(stems.flatMap(restored))
        }
        return !family(one).isDisjoint(with: family(other))
    }

    /// The nominatives the folded `word` may be a case of, itself included: "marcinowi" may be Marcin, "marcina" Marcin
    /// or Marcina. No dictionary, so also names nobody has: two words of one name always share one.
    static func bases(_ word: String) -> Set<String> {
        var result: Set<String> = [word]
        // After "k" and "g" the "i" of "Olkiem" belongs to the ending: no stem ends in "-ki" ("Olki" is hers).
        let isVelar = word.hasSuffix("kiem") || word.hasSuffix("giem")
        for (ending, replacements) in caseEndings
        where word.hasSuffix(ending) && word.count >= ending.count + (ending == "lu" ? 1 : 2)
            && !(isVelar && ending == "em")
        {
            for replacement in replacements { result.insert(word.dropLast(ending.count) + replacement) }
        }
        // "Kubusia" is Kubuś's: the "i" that wrote the consonant soft goes. After another consonant it is an ending
        // of its own ("Janki", "Karoli"), and no name stands behind it.
        for base in result where base.hasSuffix("i") && base.count > 3 {
            if ["s", "c", "n", "z"].contains(base.dropLast().suffix(1)) { result.insert(String(base.dropLast())) }
        }
        // "Tomka" is Tomek's, "Pawła" Paweł's.
        result.formUnion(result.flatMap(restored))
        return result
    }

    /// `bases`, narrowed by what the word at `index` cannot be: "Marciną" is Marcina, "do Marcina" is not, and
    /// neither is "Marcina przygotuje slajdy". A word that reads two ways keeps both.
    /// `meeting`: its people, where a call or a man's surname widens the reading; `nil` where neither does.
    private static func forms(of index: Int, in words: [ActionNames.Word], meeting: [[String]]? = nil) -> Set<String> {
        let word = words[index]
        if word.written.hasSuffix("ą") || word.written.hasSuffix("ę") { return [word.text.dropLast() + "a"] }
        var found = bases(word.text)
        // The sign says which vowel came back: "Maćka" is Maciek's, "Jacka" Jacek's.
        let isSoft = word.written.contains { "ćśńźĆŚŃŹ".contains($0) }
        found = found.filter { form in
            guard form != word.text, form.hasSuffix("k") else { return true }
            let soft = ["siek", "ciek", "niek", "ziek"].contains(where: form.hasSuffix)
            let hard = ["sek", "cek", "nek", "zek"].contains(where: form.hasSuffix)
            return isSoft ? !hard : !soft
        }
        // "Wyślę Marcinie" is to Marcina: a man so called is set off by a comma, or stands after "o" and its like. So
        // too "Aleksandrze", "Michale", "Jance" and "Oldze".
        if ["ie", "rze", "le", "ce", "dze"].contains(where: word.text.hasSuffix), isNamedToBeGiven(index, in: words) {
            // A call without a comma ("Jasne Marcinie") or before a man's surname ("Marcinie Nowakowi") may be him,
            // unless both who could be are here.
            if let meeting, mayCall(index, in: words) || isBeforeMansSurname(index, in: words) {
                let here = Set(meeting.compactMap(\.first))
                if !found.contains(where: { here.contains($0) && here.contains($0 + "a") }) { return found }
            }
            // Where the ending changed the consonant, the name has the one before the change: "Olce" is Olka's.
            let changed = [("dzie", "da"), ("cie", "ta"), ("rze", "ra"), ("dze", "ga"), ("ce", "ka"), ("le", "la")]
            if let (ending, back) = changed.first(where: { word.text.hasSuffix($0.0) }) {
                return [word.text, word.text.dropLast(ending.count) + back]
            }
            return found.filter { $0 == word.text || $0.hasSuffix("a") }
        }
        guard word.text.hasSuffix("a") else { return found }
        if isAfterGenitiveLead(index, in: words) {
            found.remove(word.text)
            return found
        }
        return isSubject(index, in: words) ? [word.text] : found
    }

    /// A dative of the woman that also calls the man, or speaks of him.
    private static func isToHer(_ index: Int, in words: [ActionNames.Word]) -> Set<Bool> {
        if isBeforeMansSurname(index, in: words) { return [false] }
        return isNamedToBeGiven(index, in: words) && !mayCall(index, in: words) ? [true] : [false, true]
    }

    /// The word may call somebody though no comma sets it off: somebody is spoken to before it, or the clause only
    /// greets, thanks or agrees so far.
    private static func mayCall(_ index: Int, in words: [ActionNames.Word]) -> Bool {
        var first = index
        while first > 0, !words[first].startsClause { first -= 1 }
        let before = words[first..<index].map(\.text)
        if before.contains(where: listener.contains) { return true }
        return before.contains(where: openers.contains) && !before.contains(where: isGivingVerb)
    }

    /// A surname in a form only a man's has: "Nowakowi", "Kowalskiemu".
    private static func isBeforeMansSurname(_ index: Int, in words: [ActionNames.Word]) -> Bool {
        let next = index + 1
        guard next < words.count, words[next].isCapitalised, !words[next].startsClause else { return false }
        return ["owi", "emu"].contains(where: words[next].text.hasSuffix)
    }

    /// "Wyślę", "zlecę", "umówimy": a verb that may give something to whom is named after it.
    private static func isGivingVerb(_ word: String) -> Bool {
        (isSendVerb(word) || givingStems.contains { word.hasPrefix($0) }) && !word.hasSuffix("nie")
            && !word.hasSuffix("nia")
    }

    /// Inside its clause and not after "o" or its like: no calling and no speaking about.
    private static func isNamedToBeGiven(_ index: Int, in words: [ActionNames.Word]) -> Bool {
        index > 0 && !words[index].startsClause && !locativeLeads.contains(words[index - 1].text)
    }

    /// After a preposition that takes the genitive or the accusative. Not "z" or another that takes the form on "-ą",
    /// whose sign is often left out: "z Daniela".
    private static func isAfterGenitiveLead(_ index: Int, in words: [ActionNames.Word]) -> Bool {
        index > 0 && !words[index].startsClause && genitiveLeads.contains(words[index - 1].text)
    }

    /// The word at `index` certainly does something: it opens its clause, a verb whose object is a thing follows it,
    /// and no other name stands in the clause. The place alone does not say it: "Daniela zaproszę".
    private static func isSubject(_ index: Int, in words: [ActionNames.Word]) -> Bool {
        var first = index
        while first > 0, !words[first].startsClause, particles.contains(words[first - 1].text) { first -= 1 }
        guard first == 0 || words[first].startsClause else { return false }
        var verb = index + 1
        while verb < words.count, !words[verb].startsClause, adverbs.contains(words[verb].text) { verb += 1 }
        guard verb < words.count, !words[verb].startsClause, thingVerbs.contains(words[verb].text) else { return false }
        var end = verb + 1
        while end < words.count, !words[end].startsClause { end += 1 }
        return !words[(verb + 1)..<end].contains(where: \.isCapitalised)
    }

    /// Whether `words[index]` is the man (`false`) or the woman of the pair, both for a form of either, none for
    /// another word.
    private static func sexes(
        of index: Int, in words: [ActionNames.Word], pair: (man: String, woman: String), isEnglish: Bool
    ) -> Set<Bool> {
        let (word, man, woman) = (words[index], pair.man, pair.woman)
        let heard = word.text
        if isEnglish { return heard == man ? [false] : heard == woman ? [true] : [] }
        let stem = man == "aleksander" ? "aleksandr" : man
        let hisForms = ["owi", "em", "iem", "u"].map { stem + $0 }
        if heard == man || hisForms.contains(heard) || ["antoniemu", "antonim", "antoniego"].contains(heard) {
            return [false]
        }
        if heard == woman {
            // "Daniela" is hers in the nominative and his in the genitive and the accusative; "Danielą" is hers.
            guard woman == stem + "a", !word.written.hasSuffix("ą") else { return [true] }
            if isAfterGenitiveLead(index, in: words) { return [false] }
            return isSubject(index, in: words) ? [true] : [false, true]
        }
        // Not with the "-ą": "Danielą" is no man's case, also beside a woman spelled otherwise ("Danielle").
        if heard == stem + "a" { return word.written.hasSuffix("ą") ? [] : [false] }
        guard woman.hasSuffix("a") else { return [] }
        let hers = String(woman.dropLast())
        let soft = ["k", "g", "l", "j", "i"].contains { hers.hasSuffix($0) }
        if heard == hers + (soft ? "i" : "y") || heard == hers + "o"
            || heard == hers + "e" && word.written.hasSuffix("ę")
            || hers.hasSuffix("k") && heard == hers.dropLast() + "ce"
        {
            return [true]
        }
        if heard == hers + "e", !pairs.contains(where: { $0.woman == heard }) { return [false, true] }
        // "Aleksandrze", "Robercie": to her, or how he is called or spoken about.
        let softened = [("r", "rze"), ("t", "cie"), ("d", "dzie"), ("g", "dze")]
        if softened.contains(where: { hers.hasSuffix($0.0) && heard == hers.dropLast() + $0.1 }) {
            return isToHer(index, in: words)
        }
        // "Radosławie" inside its clause is to her: nobody calls a man there.
        if hers.hasSuffix("w"), heard == hers + "ie" { return isToHer(index, in: words) }
        // "Janie": to Jana, or how Jan is called.
        guard hers.hasSuffix("n") || hers.hasSuffix("m"), heard == hers + "ie" else { return [] }
        return index > 0 && addresseeLeads.contains(words[index - 1].text) ? [true] : [false, true]
    }

    // MARK: The other name

    private enum Form {
        /// The ending alone says that it is whom something is for, or whom somebody meets: "Simonowi", "Danielę".
        case clear
        /// A dative that reads like the genitive: "Danieli", and "Simone", which has one form for everything.
        case dative
        /// A man's genitive and accusative: "Simona".
        case genitive
        /// A dative that is also how the man is called: "Adrianie".
        case calling
    }

    /// The woman's name of a listed pair, which the man's name in another case may look like.
    static func isWomanOfAPair(_ word: String) -> Bool { pairs.contains { $0.woman == word } }

    private static let pairs: [(man: String, woman: String)] = [
        ("adrian", "adriana"), ("alan", "alana"), ("aleksander", "aleksandra"), ("alexander", "alexandra"),
        ("antoni", "antonia"), ("bogdan", "bogdana"), ("bogumil", "bogumila"), ("christian", "christiana"),
        ("damian", "damiana"), ("dan", "dana"), ("daniel", "daniela"), ("daniel", "danielle"), ("dominik", "dominika"),
        ("emil", "emilia"), ("eric", "erica"), ("erik", "erika"), ("eryk", "eryka"), ("gabriel", "gabriela"),
        ("gabriel", "gabrielle"), ("henryk", "henryka"), ("ivan", "ivana"), ("jan", "jana"), ("joel", "joelle"),
        ("jozef", "jozefa"), ("julian", "julia"), ("kamil", "kamila"), ("leon", "leona"), ("ludwik", "ludwika"),
        ("marcel", "marcela"), ("marian", "maria"), ("martin", "martina"), ("michael", "michaela"),
        ("michel", "michelle"), ("noel", "noelle"), ("paul", "paula"), ("robert", "roberta"), ("roman", "romana"),
        ("simon", "simona"), ("simon", "simone"), ("stefan", "stefania"), ("victor", "victoria"),
        ("wiktor", "wiktoria"),
    ]

    /// `heard` is the woman of the pair whose man is `name`: "Daniela" for "daniel".
    static func isWoman(_ heard: String, of name: String) -> Bool {
        pairs(of: name).contains { $0.man == name && $0.woman == heard }
    }

    /// The listed pairs of `name`, and every "-sław" with its "-sława".
    private static func pairs(of name: String) -> [(man: String, woman: String)] {
        var result = pairs.filter { $0.man == name || $0.woman == name }
        if name.hasSuffix("slaw") { result.append((name, name + "a")) }
        if name.hasSuffix("slawa") { result.append((String(name.dropLast()), name)) }
        return result
    }

    private static func form(of word: ActionNames.Word, beside name: String, isEnglish: Bool) -> Form? {
        for pair in pairs(of: name) {
            let found =
                name == pair.woman
                ? formOfMan(word.text, pair.man, beside: name, isEnglish: isEnglish)
                : formOfWoman(word, pair.woman, isEnglish: isEnglish)
            if let found { return found }
        }
        return nil
    }

    /// A Polish man's name as it is ("Simon", "Paul") says who does something, not whom it is for.
    private static func formOfMan(_ heard: String, _ man: String, beside woman: String, isEnglish: Bool) -> Form? {
        if isEnglish { return heard == man ? .clear : nil }
        if man == "antoni" {
            return ["antoniemu", "antonim"].contains(heard) ? .clear : heard == "antoniego" ? .genitive : nil
        }
        let stem = man == "aleksander" ? "aleksandr" : man
        if heard == stem + "owi" || heard == stem + (stem.hasSuffix("k") || stem.hasSuffix("g") ? "iem" : "em") {
            return .clear
        }
        // "Simona" beside Simone; beside Simona it is their own name.
        return heard == stem + "a" && heard != woman ? .genitive : nil
    }

    private static func formOfWoman(_ word: ActionNames.Word, _ woman: String, isEnglish: Bool) -> Form? {
        let heard = word.text
        // "Simone", "Danielle": one form for everything.
        if isEnglish { return heard == woman ? .clear : nil }
        if woman.hasSuffix("e") { return heard == woman ? .dative : nil }
        let stem = String(woman.dropLast())
        // Folded, "Danielą" and "Danielę" read like a man's "Daniela" and like "Daniele".
        if heard == woman, word.written.hasSuffix("ą") { return .clear }
        if heard == stem + "e", word.written.hasSuffix("ę") { return .clear }
        if stem.hasSuffix("k"), heard == stem.dropLast() + "ce" { return .clear }
        let soft = ["k", "g", "l", "j", "i"].contains { stem.hasSuffix($0) }
        if heard == stem + (soft ? "i" : "y") { return .dative }
        return (stem.hasSuffix("n") || stem.hasSuffix("m")) && heard == stem + "ie" ? .calling : nil
    }

    // MARK: Where it stands

    /// The words around `index` that no comma, "że" or conjunction parts from it. Names of one list are not parted,
    /// nor is one more thing that is sent ("ofertę i cennik Simonowi").
    private static func clause(of index: Int, in words: [ActionNames.Word]) -> Range<Int> {
        func parts(before index: Int) -> Bool {
            let word = words[index]
            let isAfterName = index > 1 && words[index - 1].isCapitalised
            if word.startsClause { return !(isAfterName && word.isCapitalised) }
            if word.written == "że" || word.text.hasPrefix("ktor") || ["who", "which"].contains(word.text) {
                return true
            }
            guard conjunctions.contains(word.text), !word.isCapitalised else { return false }
            guard listWords.contains(word.text), index + 1 < words.count else { return true }
            let next = words[index + 1]
            return !(isAfterName && next.isCapitalised || things.contains(next.text))
        }
        var low = index
        while low > 0, !parts(before: low) { low -= 1 }
        var high = index + 1
        while high < words.count, !parts(before: high) { high += 1 }
        return low..<high
    }

    /// The word before it in its clause, over "pan" and "the" and over the names before it in one list.
    private static func lead(of index: Int, in words: [ActionNames.Word]) -> Int? {
        var index = index
        while index > 0 {
            let before = words[index - 1]
            if index > 2, listWords.contains(before.text), words[index - 2].isCapitalised {
                index -= 2
            } else if words[index].startsClause {
                guard index > 1, before.isCapitalised, words[index].isCapitalised else { return nil }
                index -= 1
            } else if titles.contains(before.text) {
                index -= 1
            } else {
                return index - 1
            }
        }
        return nil
    }

    private static func isSendVerb(_ word: String) -> Bool {
        !contracts.contains(word) && sendStems.contains { word.hasPrefix($0) }
    }

    /// A verb, not the meeting itself ("spotkanie z Simonem przełożone").
    private static func isReaching(_ word: String) -> Bool {
        !contracts.contains(word) && !word.hasPrefix("spotkani") && reachingStems.contains { word.hasPrefix($0) }
    }

    /// "Rozmawiałam", "spotkałem". Folded, so told by the ending alone.
    private static func isPast(_ word: String) -> Bool {
        ["lam", "lem", "lismy", "lysmy"].contains { word.hasSuffix($0) }
    }

    /// Beginnings of the verbs, and of a meeting's nouns, whose person is whom it is for.
    private static let sendStems = [
        "wysl", "wysyl", "przesl", "przesyl", "podesl", "podesyl", "podsyl", "dosl", "dosyl", "odesl", "odsyl",
        "odpisz", "napisz", "zapros", "zaprasz", "umow", "umaw", "spotk", "spotyk", "skontakt", "kontaktow",
        "podziel", "przekaz", "pokaz", "zdzwon", "zadzwon", "porozmawia", "pogada", "ustaw", "zorganizu", "zaplanu",
        "zarezerwu", "mail", "call",
    ]
    private static let reachingStems = [
        "skontakt", "kontaktow", "podziel", "spotk", "spotyk", "umow", "umaw", "porozmawia", "pogada", "zdzwon",
    ]
    /// A contract, not "umówię".
    private static let contracts: Set<String> = ["umowa", "umowe", "umowy", "umowo"]
    private static let listener: Set<String> = [
        "ci", "cie", "ciebie", "tobie", "toba", "wam", "was", "wami", "nam", "nas",
    ]
    private static let englishListener: Set<String> = ["you", "us"]
    private static let otherRoles: Set<String> = ["od", "o", "u", "przez", "po", "przed", "bez", "wedlug", "dzieki"]
    /// Before a form that could also own something, what makes it whom it is for.
    private static let addresseeLeads: Set<String> = [
        "do", "dla", "z", "ze", "jutro", "dzis", "dzisiaj", "jeszcze", "rano", "tez", "takze", "rowniez", "potem",
        "pozniej", "teraz", "go", "je", "ja", "im", "to",
    ]
    private static let englishLeads: Set<String> = [
        "send", "sending", "email", "emailing", "invite", "inviting", "message", "write", "give", "giving", "cc",
    ]
    private static let caseEndings: [(String, [String])] = [
        ("owi", [""]), ("em", [""]), ("iem", [""]), ("im", ["i"]), ("ym", ["y"]), ("ego", ["", "y"]),
        ("emu", ["", "y"]), ("a", [""]), ("y", ["a"]), ("i", ["a", "ia"]), ("u", [""]), ("iu", ["ia"]),
        ("lu", ["la"]), ("e", ["", "a"]), ("ie", ["", "a"]), ("o", ["a"]), ("ce", ["ka"]), ("dze", ["ga"]),
        ("cie", ["ta", "t"]), ("dzie", ["da", "d"]), ("rze", ["ra", "r"]), ("le", ["la", "l"]),
    ]
    /// Verbs of a task, beside those that send (`sendStems`).
    private static let taskStems = [
        "przygot", "zrob", "dam", "mam", "oddam", "popros", "spytam", "zapytam", "dopiln", "sprawdz", "ustal", "zajm",
        "wezm", "bed", "odbier", "wezw",
    ]
    private static let genitiveLeads: Set<String> = [
        "do", "dla", "od", "u", "o", "na", "po", "bez", "obok", "kolo", "wedlug",
    ]
    private static let sourceLeads: Set<String> = ["od", "from", "about", "zamiast"]
    private static let nameLeads: Set<String> = [
        "to", "with", "for", "and", "invite", "ask", "tell", "email", "cc", "include", "meet", "send",
    ]
    private static let nameFollowers: Set<String> = ["will", "ll", "gets", "and"]
    private static let polishWords: Set<String> = ["nie", "dla", "sie", "jest", "oraz"]
    private static let contrasts: Set<String> = ["ale", "lecz", "tylko", "natomiast", "but", "only"]
    private static let affirmations: Set<String> = ["tak", "yes", "still", "instead", "gets"]
    /// "t" is what is left of "won't" and "don't".
    private static let denials: Set<String> = ["nie", "not", "no", "never", "ani", "t"]
    private static let locativeLeads: Set<String> = ["o", "po", "na", "w", "we", "przy"]
    /// With what somebody is greeted, thanked or agreed with, before they are called.
    private static let openers: Set<String> = [
        "jasne", "dzieki", "dziekuje", "czesc", "hej", "siema", "dobra", "dobrze", "ok", "okej", "tak", "no", "brawo",
        "super", "swietnie", "sluchaj", "posluchaj", "halo", "sorry", "pewnie", "racja", "witaj", "zgoda",
    ]
    /// Verbs that give, beside those that send (`sendStems`).
    private static let givingStems = [
        "zlec", "powierz", "oddam", "dam", "daj", "popros", "pokaz", "przygot", "zrob", "dostarcz", "przypisz",
        "zapewni", "obiec",
    ]
    private static let adverbs: Set<String> = ["to", "tez", "jeszcze", "jutro", "dzis", "potem", "sama", "sam"]
    /// Third person of verbs whose object is a thing, so a name before one does it.
    private static let thingVerbs: Set<String> = [
        "przygotuje", "zrobi", "napisze", "sprawdzi", "ustali", "dopilnuje", "wysle", "przesle", "ogarnie", "zajmie",
        "zadzwoni", "odpisze", "zbierze", "spisze",
    ]
    private static let particles: Set<String> = [
        "a", "i", "ale", "jednak", "to", "no", "nie", "tak", "wiec", "osobno",
    ]
    private static let talk: Set<String> = [
        "talk", "talked", "talking", "speak", "speaking", "spoke", "spoken", "say", "said", "thanks",
    ]
    private static let sharing: Set<String> = ["share", "sharing", "follow", "following", "touch"]
    private static let titles: Set<String> = ["pan", "pana", "panu", "panem", "pani", "pania", "the"]
    private static let listWords: Set<String> = ["i", "oraz", "and"]
    private static let conjunctions: Set<String> = [
        "i", "oraz", "a", "ale", "bo", "wiec", "lub", "albo", "and", "but", "so", "because", "then",
    ]
    /// What else is sent with the first thing.
    private static let things: Set<String> = [
        "oferte", "cennik", "fakture", "umowe", "raport", "notatki", "prezentacje", "plik", "pliki", "link",
        "dokument", "dokumenty", "harmonogram", "wycene", "kosztorys", "zaproszenie", "podsumowanie", "zalacznik",
        "zalaczniki", "plan", "analize",
    ]
}
