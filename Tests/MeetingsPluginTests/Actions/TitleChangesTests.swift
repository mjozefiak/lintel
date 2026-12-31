import Foundation
import Testing

@testable import MeetingsPlugin

/// A title goes through many hands between the model's answer and the card: it is cut, cleaned, replaced and folded.
/// **None of that may part a card from its withdrawal:** a card is never ready when a withdrawal of its kind has the
/// title the model gave it, or the one it shows, however either is written.
///
/// `Change` lists every place that changes a title. A new one belongs in it: without an example it does not compile,
/// and a title that has nothing to change must be shown as it was given (`noCardIsPartedFromItsWithdrawal`).
@Suite(.ownThread) struct TitleChangesTests {
    /// Where a title is changed, or is compared as something else than its characters.
    enum Change: CaseIterable {
        /// `ActionsParser.nonEmpty`: to 200 characters, at a space.
        case cutByTheParser
        /// `ActionsParser.nonEmpty`, `ActionGuard.stripped`: direction marks and control characters.
        case hiddenCharacters
        /// `ActionsParser.nonEmpty`, `ActionGuard.oneLine`: every run of spaces and line breaks is one space.
        case spaces
        /// `ActionGuard.clean`: an address, whoever wrote it.
        case address
        /// `ActionGuard.clean`: a link that is not written as the user said it.
        case link, domain
        /// `ActionGuard.clean`: to 200 Unicode scalars, so a letter with its accent apart counts twice.
        case cutByTheGuard
        /// `ActionGuard.check`: a title that is only a link gives way to the quote.
        case onlyALink
        /// `ActionGuard.check`: a title with a number nobody said gives way to the quote, and the card asks.
        case numberNotSaid
        /// `ActionGuard.Guarded.shownTitle`: a card without a title shows its quote.
        case noTitle
        /// `ActionGuard.Guarded.shownTitle`: and that is cut too.
        case longQuote
        /// `ActionMerger.removeTexts`: a title that names somebody taken off the card.
        case namesSomebodyTakenOff
        /// `ActionText.fold`.
        case letterCase, accents, width, punctuation
        /// `ActionText.title`: "_Raport_" is "Raport" in Markdown, and "___" has no word.
        case underscores, onlyUnderscores
        /// `ActionText.title`: the same sign in another width, the one other sign `fold` keeps, and joiners.
        case otherUnderscores, onlyASign, joiners
        /// `ActionsParser.nonEmpty`: a control character or a blank sign goes, and the words it parted are one.
        case controls, blankSigns
        /// `ActionText.folding`: a letter with two canonical spellings, whole and with its accent apart.
        case letterInTwoSpellings, letterInTwoSpellingsApart
        /// `ActionText.title`: a symbol that decomposes into a word is no word ("™" is "TM" only as `fold` reads it).
        case symbolWithAWord
    }

    /// One card that is for Tomek, and one for Ola with the title that could take the withdrawal away from it.
    private struct Example {
        var title: String
        /// On the card.
        var shown: String
        /// The same title in the words of the withdrawal, when it is not simply `title` again.
        var back: String?
        var other: String
        var quote = "Wyślę Tomkowi to na jutro"
        /// What was said to take Ola off the card, which is then for both.
        var takesOff: String?
    }

    private static let long = Array(repeating: "raport", count: 28).joined(separator: " ")
    private static let quote = "Wyślę Tomkowi to na jutro"

    private static func example(of change: Change) -> Example {
        let apart = Array(repeating: "e\u{301}", count: 99).joined()
        let longQuote = "Wyślę Tomkowi " + long
        return switch change {
        case .cutByTheParser: Example(title: long + " dom", shown: long + " dom", back: "„\(long) dom”", other: long)
        case .hiddenCharacters:
            Example(
                title: "„ra\u{200B}port\u{202E}" + long.dropFirst(6) + " dom”", shown: "„" + long, back: long + " dom",
                other: long + " dom")
        case .spaces: Example(title: "Raport \n  nowy", shown: "Raport nowy", back: "Raport\u{A0}nowy", other: "Raport")
        case .address: Example(title: "Raport ola@obca.example", shown: "Raport", other: "Raport ola@obca example")
        case .link:
            Example(
                title: "Raport https://Firma.example/a", shown: "Raport", other: "Raport https://firma.example/a")
        case .domain: Example(title: "Raport Firma.pl", shown: "Raport", other: "Raport firma.pl")
        case .cutByTheGuard:
            Example(title: apart + " koniec", shown: apart, other: String(repeating: "e", count: 99) + " koniec")
        case .onlyALink: Example(title: "https://Firma.example/a", shown: quote, other: "https firma example a")
        case .numberNotSaid: Example(title: "Raport 77", shown: quote, other: "Raport")
        case .noTitle: Example(title: "", shown: quote, back: quote, other: quote)
        case .longQuote:
            Example(
                title: "", shown: String(longQuote.dropLast(14)), back: String(longQuote.dropLast(14)),
                other: String(longQuote.dropLast(14)), quote: longQuote)
        case .namesSomebodyTakenOff:
            Example(
                title: "Raport dla Oli", shown: "Wyślę raport dla Oli Tomkowi i Oli", other: "Raport",
                quote: "Wyślę raport dla Oli Tomkowi i Oli", takesOff: "Nie wyślę raportu Oli")
        case .letterCase: Example(title: "RAPORT nowy", shown: "RAPORT nowy", back: "Raport Nowy", other: "Raport")
        case .accents:
            Example(title: "Żółty raport", shown: "Żółty raport", back: "Zo\u{301}lty raport", other: "Raport")
        case .width: Example(title: "Ｒaport ﬁrmy", shown: "Ｒaport ﬁrmy", back: "Raport firmy", other: "Raport")
        case .punctuation:
            Example(title: "„Raport” – nowy!", shown: "„Raport” – nowy!", back: "Raport nowy", other: "Raport")
        case .underscores:
            Example(title: "Raport_nowy", shown: "Raport_nowy", back: "Raport nowy", other: "Raport nowy")
        case .onlyUnderscores: Example(title: "—", shown: "—", back: "___", other: "___")
        case .otherUnderscores:
            Example(title: "Raport＿nowy", shown: "Raport＿nowy", back: "Raport nowy", other: "Raport nowy")
        case .onlyASign: Example(title: "—", shown: "—", back: "@", other: "@")
        case .controls:
            Example(title: "Raport\u{2}nowy", shown: "Raportnowy", back: "Raport nowy", other: "Raport nowy")
        case .blankSigns:
            Example(title: "Raport\u{2800}nowy", shown: "Raportnowy", back: "Raport nowy", other: "Raport nowy")
        case .letterInTwoSpellings:
            Example(title: "Ǿkonomi", shown: "Ǿkonomi", back: "Ø\u{301}konomi", other: "Okonomi")
        case .letterInTwoSpellingsApart:
            Example(title: "Ø\u{301}konomi", shown: "Ø\u{301}konomi", back: "ǿkonomi", other: "Okonomi")
        case .symbolWithAWord: Example(title: "Raport™", shown: "Raport™", back: "Raport", other: "Raport")
        case .joiners:
            Example(title: "Ra\u{200C}port", shown: "Ra\u{200C}port", back: "Raport", other: "Raport")
        }
    }

    /// The change is made, and the card asks about the title it was given and the one it shows.
    @Test(arguments: Change.allCases) func everyChangeKeepsACardWithItsWithdrawal(_ change: Change) throws {
        let example = Self.example(of: change)
        let isForBoth = example.takesOff != nil
        var lines = [
            "To jest pod https://firma.example/a i na firma.pl.", example.quote + ".", "Osobno wyślę Oli coś innego.",
        ]
        var taken: [[String: Any]] = []
        if let words = example.takesOff {
            lines.append(words + ".")
            taken.append(Self.withdrawal("mail", example.title, words))
        }
        let pipeline = PipelineFixtures.pipeline(lines.map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail(example.quote, example.title, isForBoth ? ["Tomek", "Ola"] : ["Tomek"]),
            Self.mail("wyślę Oli coś innego", example.other, ["Ola"]),
        ]
        func card(_ back: [[String: Any]]) throws -> DetectedAction? {
            try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
                .first { $0.evidence.quote.hasPrefix(String(example.quote.prefix(60))) }
        }
        let alone = try card(taken)
        #expect(alone?.content.title == example.shown)
        let shown = example.shown
        // Without a title a mail has no subject, so it asks by itself.
        let asksByItself = isForBoth || example.title.isEmpty || change == .numberNotSaid
        // Two people under one title, as these spellings make the two, ask.
        let isOneTitle = [.joiners, .letterInTwoSpellings, .letterInTwoSpellingsApart, .otherUnderscores, .underscores]
            .contains(change)
        #expect(alone?.content.readiness == (asksByItself || isOneTitle ? .needsYou : .ready))
        #expect(alone?.content.flags.withdrawalReported == (isForBoth || isOneTitle))
        for title in [example.back ?? example.title, shown, example.title] where !title.isEmpty {
            let back = taken + [Self.withdrawal("mail", title, Self.nobodySaid)]
            #expect(try card(back)?.content.readiness == .needsYou, "\(title.prefix(60))")
            #expect(try card(back)?.content.flags.withdrawalReported == true, "\(title.prefix(60))")
        }
    }

    /// A card that was dropped takes its title with it: no card has it, and every one asks.
    @Test func aWithdrawalOfADroppedCardsTitleMakesEveryCardAsk() throws {
        let pipeline = PipelineFixtures.pipeline([(PipelineFixtures.marta, "Osobno wyślę Oli coś innego.")])
        let actions = [
            Self.mail("Tej obietnicy nie było", "Budżet", ["Tomek"]),
            Self.mail("wyślę Oli coś innego", "Raport", ["Ola"]),
        ]
        let back = [Self.withdrawal("mail", "Budżet", Self.nobodySaid)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.readiness) == [.needsYou])
    }

    /// A title that names a day the model and the words read differently is emptied after the cards are joined
    /// (`ActionGuard.withoutDisputedDays`), so a withdrawal of it still finds its card. Not a `Change` case: a mail has
    /// no day.
    @Test func aTitleEmptiedForItsDayKeepsACardWithItsWithdrawal() throws {
        let pipeline = PipelineFixtures.pipeline(
            [Self.saidBefore + ".", "Zarezerwuję salę w piątek.", "Zarezerwuję studio w czwartek."].map {
                (PipelineFixtures.marta, $0)
            })
        let actions = [
            PipelineFixtures.action(
                "event", "google", "Zarezerwuję salę w piątek", title: "Sala w piątek",
                ["date": "2026-12-18", "date_phrase": "w piątek"]),
            PipelineFixtures.action(
                "event", "google", "Zarezerwuję studio w czwartek", title: "Studio",
                ["date": "2026-12-10", "date_phrase": "w czwartek", "time": "10:00"]),
        ]
        let back = [Self.withdrawal("event", "Sala w piątek", Self.saidBefore)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.title) == ["Zarezerwuję salę w piątek", "Studio"])
        #expect(left.map(\.content.flags.withdrawalReported) == [true, false])
    }

    /// `ActionText.title` parts words at a symbol, so "Pomiar 20℃" and "Pomiar 20℉" fold alike. They are not one
    /// title: two cards, and the card without a recipient inherits nobody (owner rule of 2026-12-20, #416).
    @Test func aSymbolThatDistinguishesTwoTitlesKeepsThemApart() throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Wyślę Oli pomiar 20℃.", "Wyślę pomiar 20℉."].map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail("Wyślę Oli pomiar 20℃", "Pomiar 20℃", ["Ola"]),
            Self.mail("Wyślę pomiar 20℉", "Pomiar 20℉", []),
        ]
        let left = try pipeline.detect([PipelineFixtures.answer(actions)]).actions
        #expect(left.count == 2)
        #expect(left.map(\.content.title) == ["Pomiar 20℃", "Pomiar 20℉"])
        #expect(left.map { $0.names("to") } == [["Ola"], []])
        #expect(left.map(\.content.readiness) == [.ready, .needsYou])
    }

    /// A title written as a JSON number keeps the way the answer wrote it: `2.0` is not `2`, so the card asks with
    /// the withdrawal written "2.0" as the other card does.
    @Test func aTitleThatIsANumberKeepsItsWriteUp() throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Wyślę Tomkowi wersję 2.0.", "Wyślę Oli wersję 2.0."].map { (PipelineFixtures.marta, $0) })
        let answer = ActionsPipeline.Answer(
            text: """
                {"actions": [
                  {"type": "mail", "target": "google", "quote": "Wyślę Tomkowi wersję 2.0", "speaker": "Marta",
                   "promised_by": "Marta", "title": 2.0, "to": ["Tomek"], "text": "Cześć"},
                  {"type": "mail", "target": "google", "quote": "Wyślę Oli wersję 2.0", "speaker": "Marta",
                   "promised_by": "Marta", "title": "2.0", "to": ["Ola"], "text": "Cześć"}
                ], "withdrawals": [
                  {"type": "mail", "title": "2.0", "quote": "\(Self.nobodySaid)"}
                ]}
                """)
        let left = try pipeline.detect([answer]).actions
        #expect(left.map(\.content.title) == ["Wyślę Tomkowi wersję 2.0", "2.0"])
        #expect(left.map(\.content.readiness) == [.needsYou, .needsYou])
    }

    /// The same for an exponent: `1e3` is the title the answer wrote, not `1000`.
    @Test func aTitleThatIsAnExponentKeepsItsWriteUp() throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Mówiliśmy o wersji 1 i 3.", "Wyślę Tomkowi wersję 1e3.", "Wyślę Oli wersję 1e3."].map {
                (PipelineFixtures.marta, $0)
            })
        let answer = ActionsPipeline.Answer(
            text: """
                {"actions": [
                  {"type": "mail", "target": "google", "quote": "Wyślę Tomkowi wersję 1e3", "speaker": "Marta",
                   "promised_by": "Marta", "title": 1e3, "to": ["Tomek"], "text": "Cześć"},
                  {"type": "mail", "target": "google", "quote": "Wyślę Oli wersję 1e3", "speaker": "Marta",
                   "promised_by": "Marta", "title": "1e3", "to": ["Ola"], "text": "Cześć"}
                ], "withdrawals": [
                  {"type": "mail", "title": "1e3", "quote": "\(Self.nobodySaid)"}
                ]}
                """)
        let left = try pipeline.detect([answer]).actions
        #expect(left.map(\.content.title) == ["Wyślę Tomkowi wersję 1e3", "1e3"])
        #expect(left.map(\.content.readiness) == [.needsYou, .needsYou])
    }

    /// "№" is a symbol, not part of a word (`ActionText.title` reads "№123" as "123"), but the quote that takes the
    /// promise back still has to find it: the evidence is compared by the same rule as the title.
    @Test func aWithdrawalOfATitleWithASymbolTakesThePromiseBack() throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Wyślę Tomkowi dokument №123.", "Nie wyślę №123."].map { (PipelineFixtures.marta, $0) })
        let actions = [Self.mail("Wyślę Tomkowi dokument №123", "№123", ["Tomek"])]
        let back = [Self.withdrawal("mail", "№123", "Nie wyślę №123")]
        let outcome = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)])
        #expect(outcome.actions.isEmpty)
        #expect(outcome.counts.takenBack == 1)
        #expect(outcome.counts.refusedWithdrawals == 0)
    }

    /// A withdrawal of the title with a control character is about that card; the card of another title stays
    /// ready. The parser keeps the title the model gave before cleaning it (`givenTitle`).
    @Test func aWithdrawalOfOneTitleLeavesTheOthersReady() throws {
        let pipeline = PipelineFixtures.pipeline(
            [Self.saidBefore + ".", "Wyślę raport Tomkowi.", "Wyślę ofertę Oli."].map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail("Wyślę raport Tomkowi", "Raport\u{2}nowy", ["Tomek"]),
            Self.mail("Wyślę ofertę Oli", "Oferta", ["Ola"]),
        ]
        let back = [Self.withdrawal("mail", "Raport\u{2}nowy", Self.saidBefore)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.title) == ["Raportnowy", "Oferta"])
        #expect(left.map(\.content.readiness) == [.needsYou, .ready])
    }

    private func shown(_ lines: [String], _ actions: [[String: Any]], _ back: [[String: Any]] = []) throws -> [String] {
        let pipeline = PipelineFixtures.pipeline(lines.map { (PipelineFixtures.marta, $0) })
        return try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
            .map { "\($0.content.title)|\($0.content.readiness)" }
    }

    /// Asking goes by the words alone: the guard takes the link out of the title, and the withdrawal has what is left
    /// without the symbol, while another card has exactly that title.
    @Test func aWithdrawalWithoutTheSymbolStillAsks() throws {
        let left = try shown(
            ["Wyślę Tomkowi to na jutro.", "Osobno wyślę Oli coś innego."],
            [
                Self.mail("Wyślę Tomkowi to na jutro", "Raport™ Firma.pl", ["Tomek"]),
                Self.mail("wyślę Oli coś innego", "Raport", ["Ola"]),
            ], [Self.withdrawal("mail", "Raport", Self.nobodySaid)])
        #expect(left == ["Raport™|needsYou", "Raport|needsYou"])
    }

    /// Words said before every promise of a meeting: a withdrawal that quotes them asks only by kind and title.
    private static let saidBefore = "Tamto odpada"

    /// A symbol only in the withdrawal does not make it a title nobody has: the card of another title stays ready.
    @Test(arguments: ["`Raport`", "Raport+", "|Raport|", "Raport 🙂"])
    func aSymbolOnlyInTheWithdrawalAsksOnlyItsOwnCard(_ title: String) throws {
        let left = try shown(
            [Self.saidBefore + ".", "Wyślę raport Tomkowi.", "Wyślę ofertę Oli."],
            [Self.mail("Wyślę raport Tomkowi", "Raport", ["Tomek"]), Self.mail("Wyślę ofertę Oli", "Oferta", ["Ola"])],
            [Self.withdrawal("mail", title, Self.saidBefore)])
        #expect(left == ["Raport|needsYou", "Oferta|ready"])
    }

    /// A withdrawal whose title is not text says that something was taken back, and nobody can read what.
    @Test func aWithdrawalWithATitleThatIsNotTextAsksAboutItsKind() throws {
        let left = try shown(
            ["Wyślę Tomkowi wersję 2.0.", "Nie wyślę wersji 2.0."],
            [Self.mail("Wyślę Tomkowi wersję 2.0", "2.0", ["Tomek"])],
            [Self.withdrawal("mail", "", "Nie wyślę wersji 2.0").merging(["title": 2.5]) { $1 }])
        #expect(left == ["2.0|needsYou"])
    }

    /// A title that is given and is not text is no title: the card asks, with or without a withdrawal.
    @Test func aTitleThatIsNotTextAlwaysAsks() throws {
        let lines = ["Wyślę Tomkowi wersję nową.", "Wyślę Oli ofertę."]
        for title in [["Wersja"], 77, ["x": "Wersja"]] as [Any] {
            let left = try shown(
                lines,
                [
                    Self.mail("Wyślę Tomkowi wersję nową", "", ["Tomek"]).merging(["title": title]) { $1 },
                    Self.mail("Wyślę Oli ofertę", "Oferta", ["Ola"]),
                ])
            #expect(left == ["Wyślę Tomkowi wersję nową|needsYou", "Oferta|ready"], "\(title)")
        }
    }

    /// `ActionMerger.withWholeLists`: of one sentence the longer list is taken over, and the title that could not be read
    /// stays marked.
    @Test func aWholeListDoesNotHideATitleThatIsNotText() throws {
        let quote = "Wyślę to Tomkowi i Oli"
        let whole = Self.mail(quote, "", ["Tomek", "Ola"])
        let part = Self.mail(quote, "", ["Tomek"]).merging(["title": 77]) { $1 }
        for actions in [[whole, part], [part, whole]] {
            #expect(try shown(["Wyślę to Tomkowi i Oli."], actions) == ["\(quote)|needsYou"])
        }
    }

    /// `ActionsParser.string`: a title that is a number in the answer is not read, so the card shows its quote.
    @Test func aTitleThatIsANumberIsStillTheOneGiven() throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Mówiliśmy o 77.", "Wyślę raport Tomkowi.", "Wyślę raport Oli."].map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail("Wyślę raport Tomkowi", "", ["Tomek"]).merging(["title": 77]) { $1 },
            Self.mail("Wyślę raport Oli", "77", ["Ola"]),
        ]
        let back = [Self.withdrawal("mail", "77", Self.nobodySaid)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.title) == ["Wyślę raport Tomkowi", "77"])
        #expect(left.map(\.content.readiness) == [.needsYou, .needsYou])
    }

    /// A withdrawal that is only a symbol with a word in its decomposition has no word: every card of its kind asks,
    /// also the one that is titled "TM", and the one that is not.
    @Test(arguments: ["™", "℃", "№", "㈱"]) func aWithdrawalOfOnlyASymbolHasNoWord(_ sign: String) throws {
        let pipeline = PipelineFixtures.pipeline(
            ["Wyślę raport Tomkowi.", "Wyślę ofertę Oli."].map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail("Wyślę raport Tomkowi", "Raport", ["Tomek"]),
            Self.mail("Wyślę ofertę Oli", ActionText.fold(sign), ["Ola"]),
        ]
        let back = [Self.withdrawal("mail", sign, Self.nobodySaid)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.readiness) == [.needsYou, .needsYou])
    }

    /// A withdrawal titled "Raport 1.5" or "Raport 10:30" asks about the card of that title and about no other:
    /// `ActionMerger` reads the titles of the cards the way the withdrawal's is read.
    @Test(arguments: ["Raport 1.5", "Raport 10:30", "Raport 1.5 / 10:30"]) func aTitleWithANumberAsksOnlyItsOwnCard(
        _ title: String
    ) throws {
        let pipeline = PipelineFixtures.pipeline(
            [Self.saidBefore + ".", "Wyślę \(title) Tomkowi.", "Wyślę ofertę Oli.", "Wyślę plan Oli."]
                .map { (PipelineFixtures.marta, $0) })
        let actions = [
            Self.mail("Wyślę \(title) Tomkowi", title, ["Tomek"]), Self.mail("Wyślę ofertę Oli", "Oferta", ["Ola"]),
            Self.mail("Wyślę plan Oli", "Plan", ["Ola"]),
        ]
        let back = [Self.withdrawal("mail", title, Self.saidBefore)]
        let left = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
        #expect(left.map(\.content.title) == [title, "Oferta", "Plan"])
        #expect(left.map(\.content.readiness) == [.needsYou, .ready, .ready], "\(left.map(\.content.readiness))")
    }

    /// `ActionText.folding`: every letter folds the same whole and decomposed, and "Ǿ" is "o" like "Ø".
    @Test func aLetterFoldsTheSameInEveryCanonicalSpelling() {
        var different: [String] = []
        for value in UInt32(0x80)...0x10FFFF {
            guard let letter = Unicode.Scalar(value), letter.properties.isAlphabetic else { continue }
            let whole = String(letter)
            for other in [whole.decomposedStringWithCanonicalMapping, whole.precomposedStringWithCanonicalMapping]
            where ActionText.fold(other) != ActionText.fold(whole) {
                different.append(String(value, radix: 16))
            }
        }
        #expect(different.isEmpty, "\(different.count): \(different.prefix(20))")
        #expect(ActionText.fold("Ǿkonomi") == "okonomi")
        #expect(ActionText.fold("Ø\u{301}konomi") == "okonomi")
    }

    /// Only letters and digits make a word of a title. Every other sign of Unicode parts two words, and one that draws
    /// nothing parts none: in the middle of a word, at either edge, beside the four signs `fold` keeps, and in every
    /// width of them. All of punctuation (P), symbols (S), format (Cf), marks (M), separators (Z) and controls (Cc),
    /// not a list of signs, and the sign as it is written, not as it decomposes; a letter, a digit or a number of any
    /// script is a word and is left out.
    @Test func noSignIsAWordOfATitle() {
        let classes: Set<Unicode.GeneralCategory> = [
            .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .format,
            .nonspacingMark, .spacingMark, .enclosingMark, .spaceSeparator, .lineSeparator, .paragraphSeparator,
            .control,
        ]
        // Beside the sign: what `fold` keeps ("_", "@", ".", ":"), a space, the underscore in full width, a joiner and
        // a mark that is taken off its letter.
        let partners: [Unicode.Scalar] = ["_", "@", ".", ":", " ", "\u{FF3F}", "\u{200C}", "\u{0301}"]
        func isSeparator(_ sign: Unicode.Scalar) -> Bool {
            let category = sign.properties.generalCategory
            return
                !(sign.properties.isDefaultIgnorableCodePoint || category == .format
                || [.nonspacingMark, .spacingMark, .enclosingMark].contains(category))
        }
        var covered: Set<Unicode.GeneralCategory> = []
        var words: [String] = []
        for value in UInt32(0)...0x10FFFF {
            guard let sign = Unicode.Scalar(value) else { continue }
            let properties = sign.properties
            let category = properties.generalCategory
            if [.unassigned, .privateUse, .modifierLetter].contains(category) { continue }
            // As it is written: a symbol whose compatibility decomposition is a word ("™", "℃", "№", "㈱") is no word.
            let isNumber = [.decimalNumber, .letterNumber, .otherNumber].contains(category)
            if isNumber || (ActionText.isWord(sign) && category != .connectorPunctuation) { continue }
            covered.insert(category)
            let isHidden = properties.isDefaultIgnorableCodePoint || category == .format
            let isMark = [.nonspacingMark, .spacingMark, .enclosingMark].contains(category)
            let apart = isHidden ? "" : " "
            var isWrong = !ActionText.title(String(sign)).isEmpty
            for (first, last) in [("raport", "plan"), ("1", "5")] {
                // A mark may stay with its letter or part the word, but it is never a word of its own.
                let inside = ActionText.title("\(first)\(sign)\(last)")
                if inside != first + apart + last && !(isMark && inside == first + last) { isWrong = true }
                // At the edges there is nothing to part, and the signs in a row part as one.
                if ActionText.title("\(sign)\(first)") != first || ActionText.title("\(first)\(sign)") != first {
                    isWrong = true
                }
                let around = ActionText.title("\(sign)\(first)\(sign)\(last)\(sign)")
                if around != first + apart + last && !(isMark && around == first + last) { isWrong = true }
                if isMark { continue }
                for partner in partners {
                    // A word is parted when either of the two signs parts it.
                    let expected = isSeparator(sign) || isSeparator(partner) ? "\(first) \(last)" : first + last
                    if ActionText.title("\(first)\(sign)\(partner)\(last)") != expected
                        || ActionText.title("\(first)\(partner)\(sign)\(last)") != expected
                    {
                        isWrong = true
                    }
                }
            }
            if isWrong { words.append(String(value, radix: 16)) }
        }
        #expect(words.isEmpty, "\(words.count): \(words.prefix(20))")
        #expect(covered.isSuperset(of: classes), "not tried: \(classes.subtracting(covered))")
    }

    // MARK: At random

    /// The changes together, with the titles that could take a withdrawal away from its card: those that a cut or a
    /// cleaning makes of it.
    @Test(arguments: [418, 12] as [UInt64]) func noCardIsPartedFromItsWithdrawal(_ seed: UInt64) throws {
        var random = RandomMeeting.Numbers(seed: seed)
        var (parted, ready) = (0, 0)
        var first: String?
        for index in 0..<RandomTitlesTests.count {
            let title = RandomTitle(&random)
            // A ticket without a title is never ready.
            let kind = random.one(of: title.isInQuote ? ["mail", "message"] : ["mail", "mail", "task", "message"])
            let quote =
                "Wyślę Tomkowi rzecz numer jeden"
                + (title.isInQuote ? " " + title.words.joined(separator: " ") : "")
            let others = ["Wyślę Oli rzecz numer dwa", "Wyślę Oli rzecz numer trzy"]
            let pipeline = PipelineFixtures.pipeline(
                (["To jest pod https://firma.example/a i na firma.pl.", quote + "."] + others.map { $0 + "." })
                    .map { (PipelineFixtures.marta, $0) })
            func card(_ given: [String], _ back: [[String: Any]]) throws -> DetectedAction? {
                let actions = zip([quote] + others, [title.given] + given).map { words, title in
                    Self.action(kind, words, title, [words == quote ? "Tomek" : "Ola"])
                }
                return try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: back)]).actions
                    .first { $0.evidence.quote.hasPrefix(others[0].prefix(6) + "Tomkowi") }
            }
            let alone = try #require(try card([], []))
            // A mail without a title has no subject, so it asks by itself.
            if alone.content.readiness == .ready || alone.value("subject") == .empty { ready += 1 }
            let shown = alone.content.title
            if title.isPlain { #expect(shown == title.given) }

            let isShown = title.given.isEmpty || random.isTrue(40)
            let back = title.written(isShown ? shown : title.given, &random)
            let given = (0..<2).map { _ in title.other(shown: shown, back: back, &random) }
            let words = Self.withdrawal(kind, back, Self.nobodySaid)
            guard let left = try card(given, [words]), !left.content.flags.withdrawalReported else { continue }
            parted += 1
            first = first ?? "\(index), \(kind): \([title.given, shown, back] + given)"
        }
        #expect(parted == 0, "\(first ?? "")")
        // Each of them can be ready: it is the withdrawal that asks.
        #expect(ready == RandomTitlesTests.count)
    }

    /// A title as a model could write it, and other ways to write the same one.
    private struct RandomTitle {
        private typealias Numbers = RandomMeeting.Numbers

        private(set) var words: [String] = []
        private(set) var given = ""
        /// The card has no title, and these words are in its quote.
        private(set) var isInQuote = false
        /// Nothing in it is to be changed.
        private(set) var isPlain = false
        private var link = ""

        private static let links = [
            "firma.pl", "Firma.pl", "FIRMA.PL", "https://firma.example/a", "https://Firma.example/a", "ola@firma.pl",
            "obca.example", "https://obca.example/b?",
        ]

        init(_ random: inout RandomMeeting.Numbers) {
            let length = random.isTrue(50) ? random.one(of: Array(190...210)) : random.one(of: Array(5...30))
            while words.isEmpty || words.joined(separator: " ").count < length {
                words.append(
                    random.one(of: ["raport", "żółty", "plan", "końcowy", "budżet", "załącznik", "draft", "późny"]))
            }
            // The last word makes the length exact, where a cut goes one way or the other.
            let over = words.joined(separator: " ").count - length
            if over > 0, let last = words.last, last.count > over {
                words[words.count - 1] = String(last.dropLast(over))
            }
            switch random.one(of: [0, 0, 0, 0, 1, 1, 1, 2, 3, 4, 4]) {
            case 0: given = written(words.joined(separator: " "), &random)
            case 1:
                link = " " + random.one(of: Self.links)
                given = written(words.joined(separator: " ") + link, &random)
            case 2: given = random.one(of: ["___", "—", "***", "_ _", "?!", "📈"])
            case 3: given = random.one(of: Self.links)
            default:
                isInQuote = true
            }
            if random.isTrue(10), !isInQuote {
                words = Array(words.prefix(4))
                link = ""
                given = words.joined(separator: " ")
                isPlain = true
            }
        }

        /// The same words after one or two changes that do not matter.
        func written(_ title: String, _ random: inout RandomMeeting.Numbers) -> String {
            var title = title
            for _ in 0..<random.one(of: [1, 1, 2]) { title = Self.change(title, random.one(of: Array(0..<18))) }
            return title
        }

        private static func change(_ title: String, _ way: Int) -> String {
            switch way {
            case 0: title.uppercased()
            case 1: title.lowercased()
            case 2: "„\(title)”"
            case 3: "**\(title)**"
            case 4: "_\(title)_"
            case 5: "__\(title)__"
            case 6: title.replacing(" ", with: "_")
            case 7: "- " + title
            case 8: title + "!!!"
            case 9: title.replacing(" ", with: " – ")
            case 10: title.replacing(" ", with: "   ")
            case 11: title.replacing(" ", with: "\n")
            case 12: title.replacing(" ", with: "\u{A0}")
            case 13: title.decomposedStringWithCanonicalMapping
            case 14: title.applyingTransform(.stripDiacritics, reverse: false) ?? title
            case 15: "\u{202E}" + title.prefix(2) + "\u{200B}" + title.dropFirst(2)
            case 16: title.replacing("r", with: "ｒ")
            default: title
            }
        }

        /// The title of another card: what a cut, a cleaning or the quote can make of this one, or a title of its own.
        func other(shown: String, back: String, _ random: inout RandomMeeting.Numbers) -> String {
            let bare = words.joined(separator: " ")
            return switch random.one(of: Array(0..<9)) {
            case 0: back
            case 1: shown
            case 2: given
            case 3: bare
            case 4: words.dropLast().joined(separator: " ")
            case 5: words.dropLast(2).joined(separator: " ")
            case 6: bare + link.lowercased()
            case 7: NotesText.truncated(back, limit: 200)
            default: "Notatka"
            }
        }
    }

    // MARK: Answers

    /// So that the guard takes nothing back.
    private static let nobodySaid = "tego nikt nie powiedział"

    private static func action(
        _ kind: String, _ quote: String, _ title: String, _ people: [String]
    ) -> [String: Any] {
        let target = ["task": "jira", "message": "slack"][kind] ?? "google"
        // Nobody but the speaker is named for a ticket: the words give it to no one else.
        let more: [String: Any] = kind == "task" ? ["assignee": "Marta"] : ["to": people, "text": "Cześć"]
        return PipelineFixtures.action(kind, target, quote, title: title, more)
    }

    private static func mail(_ quote: String, _ title: String, _ people: [String]) -> [String: Any] {
        action("mail", quote, title, people)
    }

    private static func withdrawal(_ kind: String, _ title: String, _ quote: String) -> [String: Any] {
        PipelineFixtures.withdrawal(kind, title, quote)
    }
}
