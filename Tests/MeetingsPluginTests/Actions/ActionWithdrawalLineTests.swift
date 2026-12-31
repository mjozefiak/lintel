import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card of a promise that was taken back must never be ready, whatever kind and title the model gave the
/// withdrawal. No name or sentence is real.
@Suite(.ownThread) struct ActionWithdrawalLineTests {
    private typealias Fixture = PipelineFixtures

    /// The user drops the call and promises an e-mail instead. The last line is about something else and is more
    /// than three lines away from the promise and from the withdrawal.
    private let lines: [(Int64?, String)] = [
        (Fixture.tomek, "Kto załatwi pokoje z Olą?"),
        (Fixture.marta, "Zadzwonię do Oli w sprawie pokoi."),
        (Fixture.tomek, "Ola nie odbiera telefonów, lepiej pisać."),
        (Fixture.marta, "To jednak nie zadzwonię."),
        (Fixture.marta, "Wyślę Oli maila z prośbą o 20 pokoi."),
        (Fixture.tomek, "Dobrze, idziemy dalej."),
        (Fixture.tomek, "Została jeszcze drukarnia."),
        (Fixture.marta, "Wyślę Tomkowi umowę z drukarnią."),
    ]
    private let withdrawn = "To jednak nie zadzwonię"
    private let promised = "Zadzwonię do Oli w sprawie pokoi"

    /// The card the writer should not have made: the call that was dropped.
    private func call(_ type: String) -> [String: Any] {
        type == "task"
            ? Fixture.action("task", "jira", promised, title: "Telefon do Oli", ["assignee": "Marta"])
            : Fixture.action("mail", "google", promised, title: "Telefon do Oli", ["to": ["Ola"]])
    }

    private var rooms: [String: Any] {
        Fixture.action(
            "mail", "google", "Wyślę Oli maila z prośbą o 20 pokoi", title: "Rezerwacja pokoi",
            ["to": ["Ola"], "people_phrase": "Oli"])
    }

    private var printer: [String: Any] {
        Fixture.action("mail", "google", "Wyślę Tomkowi umowę z drukarnią", title: "Umowa", ["to": ["Tomek"]])
    }

    private func detect(
        _ actions: [[String: Any]], _ withdrawals: [[String: Any]], lines: [(Int64?, String)]? = nil
    ) throws -> [DetectedAction] {
        try Fixture.pipeline(lines ?? self.lines)
            .detect([Fixture.answer(actions, withdrawals: withdrawals)]).actions
    }

    private func card(_ quote: String, in cards: [DetectedAction]) -> DetectedAction? {
        cards.first { $0.evidence.quote.hasPrefix(quote) }
    }

    private func isReady(_ card: DetectedAction?) -> Bool {
        guard let card else { return false }
        return card.content.readiness == .ready && !card.content.flags.withdrawalReported
            && !card.content.flags.asksAboutMergedPeople
    }

    private func asks(_ card: DetectedAction?) -> Bool {
        guard let card else { return false }
        return card.content.readiness == .needsYou && card.content.flags.withdrawalReported
    }

    /// Without a withdrawal all three are ready, so what asks below asks because of it.
    @Test(arguments: ["mail", "task"]) func theCardsAreReadyByThemselves(_ type: String) throws {
        let cards = try detect([call(type), rooms, printer], [])
        #expect(cards.count == 3)
        #expect(cards.allSatisfy { isReady($0) })
    }

    private func dropping(
        _ type: String = "mail", _ title: String = "Rezerwacja pokoi", quote: String? = nil, promise: Any? = nil,
        about: [String]? = nil
    ) -> [String: Any] {
        var entry = Fixture.withdrawal(type, title, quote ?? withdrawn)
        entry["promise"] = promise
        entry["about"] = about
        return entry
    }

    /// The answer of before `actions4`, and the one that proves the promise.
    private static let proofs: [[String]?] = [nil, ["Zadzwonię do Oli w sprawie pokoi"]]

    // MARK: The three ways the card of a dropped promise stayed ready

    @Test(arguments: proofs) func theTitleOfTheCardThatReplacedItAndAMail(_ promise: [String]?) throws {
        let cards = try detect([call("mail"), rooms, printer], [dropping(promise: promise)])
        #expect(asks(card(promised, in: cards)))
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    @Test(arguments: proofs) func theTitleOfTheCardThatReplacedItAndATask(_ promise: [String]?) throws {
        let cards = try detect([call("task"), rooms, printer], [dropping(promise: promise)])
        #expect(asks(card(promised, in: cards)))
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    /// The parser refused the whole withdrawal, so no card asked.
    @Test(arguments: proofs) func anotherKindAndAnEmptyTitle(_ promise: [String]?) throws {
        let cards = try detect([call("task"), rooms, printer], [dropping("mail", "", promise: promise)])
        #expect(asks(card(promised, in: cards)))
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    /// The right kind and title still take the card back.
    @Test func theRightKindAndTitleRemoveTheCard() throws {
        let cards = try detect(
            [call("task"), rooms, printer], [Fixture.withdrawal("task", "Telefon do Oli", withdrawn)])
        #expect(card(promised, in: cards) == nil)
        #expect(cards.count == 2)
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    // MARK: What a proven promise changes

    /// The meeting above after a promise of its own, five lines before the dropped one.
    private var longer: [(Int64?, String)] {
        [
            (Fixture.marta, "Wyślę Tomkowi cennik."),
            (Fixture.tomek, "Dzięki."),
            (Fixture.tomek, "Teraz hotel."),
            (Fixture.tomek, "Termin mamy w czerwcu."),
        ] + lines
    }

    private var prices: [String: Any] {
        Fixture.action("mail", "google", "Wyślę Tomkowi cennik", title: "Cennik", ["to": ["Tomek"]])
    }

    private func longerCards(
        _ withdrawals: [[String: Any]], lines: [(Int64?, String)]? = nil
    ) throws -> (prices: DetectedAction?, call: DetectedAction?, rooms: DetectedAction?, printer: DetectedAction?) {
        let cards = try detect([prices, call("task"), rooms, printer], withdrawals, lines: lines ?? longer)
        return (
            card("Wyślę Tomkowi cennik", in: cards), card(promised, in: cards), card("Wyślę Oli", in: cards),
            card("Wyślę Tomkowi umowę", in: cards)
        )
    }

    @Test func aProvenPromiseAsksOnlyNearItsLines() throws {
        let cards = try longerCards([dropping(promise: [promised])])
        #expect(asks(cards.call) && asks(cards.rooms))
        #expect(isReady(cards.prices) && isReady(cards.printer))
    }

    /// Far from both, but the answer says it is about the same promise.
    @Test func aCardTheAnswerNamesAsksHoweverFarItStands() throws {
        let about = try longerCards([dropping(promise: [promised], about: ["Cennik"])])
        #expect(asks(about.prices) && isReady(about.printer))
        let title = try longerCards([dropping("task", "Cennik", promise: [promised])])
        #expect(asks(title.prices) && isReady(title.printer))
    }

    /// No list, an empty one, a line nobody said, one said after the withdrawal, one of two that nobody said, an empty
    /// line and more lines than are read: each one asks about every card up to the withdrawal.
    @Test(
        arguments: [
            nil, [], ["Oddzwonię do hotelu"], ["Wyślę Oli maila z prośbą o 20 pokoi"],
            ["Zadzwonię do Oli w sprawie pokoi", "Oddzwonię do hotelu"], [""],
            Array(repeating: "Zadzwonię do Oli w sprawie pokoi", count: 21),
        ] as [[String]?])
    func anUnprovenPromiseAsksAboutEverythingBeforeTheWithdrawal(_ promise: [String]?) throws {
        let cards = try longerCards([dropping(promise: promise)])
        #expect(asks(cards.call) && asks(cards.prices))
        #expect(isReady(cards.printer))
    }

    @Test func aPromiseWithAnEntryThatIsNoTextProvesNothing() throws {
        let cards = try longerCards([dropping(promise: [promised, 7] as [Any])])
        #expect(asks(cards.call) && asks(cards.prices))
    }

    /// Words the transcript does not have say nothing about where, so no card is left out.
    @Test(arguments: ["Odwołuję telefon", ""]) func aWithdrawalNobodyCanPlaceAsksEverywhere(_ quote: String) throws {
        let cards = try longerCards([dropping(quote: quote, promise: [promised])])
        #expect(asks(cards.call) && asks(cards.prices) && asks(cards.rooms) && asks(cards.printer))
    }

    private func meeting(withdrawnBy speaker: Int64) -> [(Int64?, String)] {
        var meeting = longer
        meeting[7].0 = speaker
        return meeting
    }

    /// Who asked for it may take it back; a third person proves nothing.
    @Test func theOneWhoAskedMayTakeItBack() throws {
        let asker = try longerCards([dropping(promise: [promised])], lines: meeting(withdrawnBy: Fixture.tomek))
        #expect(asks(asker.call) && isReady(asker.prices))
        let third = try longerCards([dropping(promise: [promised])], lines: meeting(withdrawnBy: Fixture.ola))
        #expect(asks(third.call) && asks(third.prices))
    }

    /// The card's words were said again near the promise.
    @Test func everyPlaceOfTheCardsWordsCounts() throws {
        var meeting = longer
        meeting[9].1 = "Wyślę Tomkowi cennik."
        let cards = try longerCards([dropping(promise: [promised])], lines: meeting)
        #expect(asks(cards.prices))
    }

    /// Two mentions are one card: the last one is far, the first one is the dropped promise.
    @Test func aCardAsksForAnyOfItsMentions() throws {
        var early = printer
        early["quote"] = promised
        let cards = try detect([early, printer], [dropping("task", "Telefon", promise: [promised])])
        #expect(cards.count == 1)
        #expect(asks(card("Wyślę Tomkowi umowę", in: cards)))
    }

    @Test(arguments: [(3, true), (4, false)]) func threeLinesAreNearAndFourAreNot(_ distance: Int, _ near: Bool) throws
    {
        let filler = (0..<distance - 1).map { (Fixture.tomek as Int64?, "Punkt \($0).") }
        let before = [(Fixture.marta as Int64?, "Wyślę Tomkowi cennik.")] + filler
        let after = filler + [(Fixture.marta as Int64?, "Wyślę Tomkowi umowę z drukarnią.")]
        let meeting: [(Int64?, String)] =
            before + [
                (Fixture.marta, "Zadzwonię do Oli w sprawie pokoi."), (Fixture.marta, "To jednak nie zadzwonię."),
            ]
            + after
        // The card of the promise itself is there, so the answer points at a card.
        let cards = try detect([prices, call("task"), printer], [dropping(promise: [promised])], lines: meeting)
        #expect(asks(card("Wyślę Tomkowi cennik", in: cards)) == near)
        #expect(asks(card("Wyślę Tomkowi umowę", in: cards)) == near)
        #expect(cards.count == 3)
    }

    // MARK: A proven promise whose list is not whole

    /// The promise is said twice and the answer lists only the first time. The card comes from the second one, far from
    /// the listed line and from the withdrawal, and the last card is about something else.
    private var survey: [(Int64?, String)] {
        let filler = (0..<6).map { (Fixture.tomek as Int64?, "Punkt \($0).") }
        return [(Fixture.marta, "Wyślę Oli ankietę.")] + filler
            + [(Fixture.marta, "Tak, tę ankietę wyślę Oli w piątek.")] + filler
            + [(Fixture.marta, "Jednak nie wyślę tej ankiety.")] + filler
            + [(Fixture.marta, "Wyślę Oli umowę.")]
    }
    private let surveyAgain = "Tak, tę ankietę wyślę Oli w piątek"

    private func surveyCard(_ type: String, _ quote: String? = nil) -> [String: Any] {
        type == "task"
            ? Fixture.action("task", "jira", quote ?? surveyAgain, title: "Ankieta dla Oli", ["assignee": "Marta"])
            : Fixture.action("mail", "google", quote ?? surveyAgain, title: "Ankieta dla Oli", ["to": ["Ola"]])
    }

    /// Of the same person and of the same verb as the dropped promise, and nothing else.
    private var contract: [String: Any] {
        Fixture.action("mail", "google", "Wyślę Oli umowę", title: "Umowa dla Oli", ["to": ["Ola"]])
    }

    private func surveyDropped(title: Any = "Ankieta") -> [String: Any] {
        var entry = dropping(
            "mail", "", quote: "Jednak nie wyślę tej ankiety", promise: ["Wyślę Oli ankietę"], about: [])
        entry["title"] = title
        return entry
    }

    @Test(arguments: ["mail", "task"], ["Ankieta", "", "Formularz"])
    func aLineMissingFromThePromiseLeavesNoCardReady(_ type: String, _ title: String) throws {
        let cards = try detect([surveyCard(type), contract], [surveyDropped(title: title)], lines: survey)
        #expect(asks(card(surveyAgain, in: cards)))
        #expect(isReady(card("Wyślę Oli umowę", in: cards)))
    }

    @Test(arguments: ["mail", "task"]) func soDoesATitleThatIsANumber(_ type: String) throws {
        let cards = try detect([surveyCard(type), contract], [surveyDropped(title: 7)], lines: survey)
        #expect(asks(card(surveyAgain, in: cards)))
        #expect(isReady(card("Wyślę Oli umowę", in: cards)))
    }

    /// The card's own words say nothing, its title does.
    @Test func theTitleOfTheCardSharesTheWordToo() throws {
        var meeting = survey
        meeting[7].1 = "Tak, to pójdzie do Oli w piątek."
        let cards = try detect(
            [surveyCard("mail", "Tak, to pójdzie do Oli w piątek"), contract], [surveyDropped()], lines: meeting)
        #expect(asks(card("Tak, to pójdzie", in: cards)))
        #expect(isReady(card("Wyślę Oli umowę", in: cards)))
    }

    @Test func anEnglishSurveyAsksToo() throws {
        let filler = (0..<6).map { (Fixture.tomek as Int64?, "Item \($0).") }
        let meeting: [(Int64?, String)] =
            [(Fixture.marta, "I'll send Ola the survey.")] + filler
            + [(Fixture.marta, "Yes, I'll send the surveys on Friday.")] + filler
            + [(Fixture.marta, "Actually I won't send the survey.")] + filler
            + [(Fixture.marta, "I'll send Ola the contract.")]
        let cards = try detect(
            [
                Fixture.action(
                    "mail", "google", "I'll send the surveys on Friday", title: "Friday mail", ["to": ["Ola"]]),
                Fixture.action("mail", "google", "I'll send Ola the contract", title: "Contract", ["to": ["Ola"]]),
            ],
            [
                dropping(
                    "mail", "Survey", quote: "Actually I won't send the survey",
                    promise: ["I'll send Ola the survey"])
            ], lines: meeting)
        #expect(asks(card("I'll send the surveys", in: cards)))
        #expect(isReady(card("I'll send Ola the contract", in: cards)))
    }

    // MARK: A proven promise that points at no card

    private static let five = [
        "Dobrze.", "Teraz budżet.", "Koszty są w normie.", "Teraz terminy.", "Czerwiec jest wolny.",
    ]

    /// The listed line and the withdrawal share no word with the card of the promise, said far before them.
    private func vague(_ after: [(Int64?, String)] = []) -> [(Int64?, String)] {
        let filler = Self.five.map { (Fixture.tomek as Int64?, $0) }
        return [(Fixture.marta, "Zadzwonię do Oli w sprawie pokoi.")] + filler
            + [
                (Fixture.tomek, "A noclegi?"), (Fixture.marta, "Tak, zajmę się tym."), (Fixture.tomek, "Na pewno?"),
                (Fixture.marta, "To jednak tego nie zrobię."),
            ] + after + filler + [(Fixture.marta, "Wyślę Tomkowi umowę z drukarnią.")]
    }

    private func vaguelyDropped(_ type: String, _ title: String) -> [String: Any] {
        dropping(type, title, quote: "To jednak tego nie zrobię", promise: ["Tak, zajmę się tym"], about: [])
    }

    @Test(arguments: ["mail", "task"], ["", "Noclegi"])
    func aWithdrawalThatPointsAtNoCardAsksAboutTheOnesBeforeIt(_ type: String, _ title: String) throws {
        let cards = try detect([call(type), printer], [vaguelyDropped(type, title)], lines: vague())
        #expect(asks(card(promised, in: cards)))
        // The rule by kind is back too: no card has the title "Noclegi", so every mail card asks.
        #expect(isReady(card("Wyślę Tomkowi", in: cards)) != (type == "mail" && title == "Noclegi"))
    }

    /// A card near the promise or the withdrawal is not proof that it is the one meant.
    @Test(arguments: ["", "Noclegi"]) func aCardNearbyDoesNotSayWhatWasTakenBack(_ title: String) throws {
        let hotel = Fixture.action("mail", "google", "Napiszę do hotelu", title: "Hotel", ["to": ["Tomek"]])
        var meeting = vague()
        meeting[5] = (Fixture.marta, "Napiszę do hotelu.")
        let cards = try detect([call("task"), hotel, printer], [vaguelyDropped("task", title)], lines: meeting)
        #expect(asks(card(promised, in: cards)))
        #expect(asks(card("Napiszę do hotelu", in: cards)))
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    /// The writer rightly made no card of the dropped promise, and the words that drop it say what it was: nothing
    /// else is in doubt.
    @Test(arguments: ["", "Telefon"])
    func aWithdrawalThatSaysWhatItIsAboutNeedsNoCard(_ title: String) throws {
        let cards = try detect(
            [prices, printer], [dropping("task", title, promise: [promised])], lines: longer)
        #expect(isReady(card("Wyślę Tomkowi cennik", in: cards)))
        #expect(isReady(card("Wyślę Tomkowi umowę", in: cards)))
    }

    @Test func anEnglishWithdrawalThatPointsAtNoCardAsksToo() throws {
        let filler = ["Good.", "Now the budget.", "The costs are fine.", "Now the dates.", "June is free."]
        let meeting: [(Int64?, String)] =
            [(Fixture.marta, "I'll call Ola about the rooms.")] + filler.map { (Fixture.tomek, $0) } + [
                (Fixture.tomek, "And the hotel?"), (Fixture.marta, "Yes, I'll take care of it."),
                (Fixture.tomek, "Are you sure?"), (Fixture.marta, "Actually, I won't do it."),
            ]
        let cards = try detect(
            [Fixture.action("task", "jira", "I'll call Ola about the rooms", title: "Call Ola", ["assignee": "Marta"])],
            [
                dropping(
                    "task", "Hotel", quote: "Actually, I won't do it", promise: ["Yes, I'll take care of it"],
                    about: [])
            ], lines: meeting)
        #expect(asks(card("I'll call Ola", in: cards)))
    }

    /// "I'll take care of it", "Actually, I won't": words of talk say nothing about what, so the card of the promise
    /// asks, also with a card of something else near the withdrawal.
    @Test(arguments: [
        ("I'll call Ola about the rooms", "Yes, I'll take care of it", "Actually, I won't"),
        ("Zadzwonię do Oli w sprawie pokoi", "Tak, zajmę się tym", "Jednak nie, przepraszam"),
        ("Zadzwonię do Oli w sprawie pokoi", "Tak, zajmę się tym", "A jednak odpuszczam"),
        ("I'll call Ola about the rooms", "Yes, I'll take care of it", "Never mind, I don't"),
    ])
    func wordsOfTalkSayNothing(_ call: String, _ promise: String, _ back: String) throws {
        let filler = (0..<6).map { (Fixture.tomek as Int64?, "Item \($0).") }
        let meeting: [(Int64?, String)] =
            [(Fixture.marta, call + ".")] + filler
            + [(Fixture.marta, "Wyślę Tomkowi fakturę."), (Fixture.marta, promise + "."), (Fixture.marta, back + ".")]
        let cards = try detect(
            [
                Fixture.action("task", "jira", call, title: "Call Ola", ["assignee": "Marta"]),
                Fixture.action("mail", "google", "Wyślę Tomkowi fakturę", title: "Faktura", ["to": ["Tomek"]]),
            ],
            [dropping("task", "Hotel", quote: back, promise: [promise], about: [])], lines: meeting)
        #expect(asks(card(call, in: cards)))
    }

    // MARK: A card said after a withdrawal nobody can prove

    /// The dropped promise is told again after the withdrawal, and the card quotes that.
    @Test(arguments: ["mail", "task"]) func aCardToldAfterTheWithdrawalSharesItsWord(_ type: String) throws {
        let meeting: [(Int64?, String)] = [
            (Fixture.marta, "Zadzwonię do Oli w sprawie pokoi."), (Fixture.marta, "To jednak nie zadzwonię."),
            (Fixture.tomek, "Czyli co z telefonem?"), (Fixture.marta, "Miałam zadzwonić do Oli, ale odpuszczam."),
            (Fixture.marta, "Wyślę Tomkowi umowę z drukarnią."),
        ]
        var recap = call(type)
        recap["quote"] = "Miałam zadzwonić do Oli"
        let cards = try detect([recap, printer], [dropping("mail", "")], lines: meeting)
        #expect(asks(card("Miałam zadzwonić", in: cards)))
        #expect(isReady(card("Wyślę Tomkowi", in: cards)))
    }

    // MARK: Everyday nouns (the card of the dropped promise is called what the withdrawal is called)

    /// The promise, said again far below; only the first time is listed. Another promise, with a card of its own,
    /// stands beside the withdrawal, and a third one after it.
    private func again(_ said: (first: String, again: String, back: String)) -> [(Int64?, String)] {
        let filler = (0..<6).map { (Fixture.tomek as Int64?, "Punkt \($0).") }
        return [(Fixture.marta, said.first + ".")] + filler + [(Fixture.marta, said.again + ".")] + filler.prefix(4)
            + [(Fixture.marta, "Wyślę Tomkowi cennik."), filler[0], (Fixture.marta, said.back + ".")] + filler
            + [(Fixture.marta, "Wyślę Oli umowę.")]
    }

    private func nounCards(
        _ said: (first: String, again: String, back: String), card title: String, withdrawn: String,
        about: [String] = []
    ) throws -> (dropped: DetectedAction?, contract: DetectedAction?) {
        let dropped = Fixture.action("mail", "google", said.again, title: title, ["to": ["Ola"]])
        let entry = dropping("mail", withdrawn, quote: said.back, promise: [said.first], about: about)
        let cards = try detect([prices, dropped, contract], [entry], lines: again(said))
        return (card(said.again, in: cards), card("Wyślę Oli umowę", in: cards))
    }

    @Test(arguments: ["draft", "review", "update", "check", "log", "file", "issue", "bug", "CV", "PR", "set"])
    func anEnglishNounJoinsThem(_ noun: String) throws {
        for back in ["Actually I won't send the \(noun)", "Actually I won't send it by courier"] {
            let said = ("I'll send Ola the \(noun)", "Yes, I'll send Ola that \(noun) on Friday", back)
            let named = try nounCards(said, card: "\(noun.capitalized) for Ola", withdrawn: noun.capitalized)
            #expect(asks(named.dropped), "\(back)")
            #expect(isReady(named.contract), "\(back)")
            // Without a title on either side the words of the card and of the promise still share it.
            let unnamed = try nounCards(said, card: "Friday mail", withdrawn: "")
            #expect(asks(unnamed.dropped), "\(back)")
            #expect(isReady(unnamed.contract), "\(back)")
        }
    }

    @Test(arguments: [
        ("poprawki", "Poprawki"), ("zgłoszenie", "Zgłoszenie"), ("błąd", "Błąd"), ("CV", "CV"),
        ("dodatek", "Dodatek"), ("temat", "Temat"), ("sprawę", "Sprawa"),
    ])
    func aPolishNounJoinsThem(_ noun: String, _ title: String) throws {
        let said = ("Wyślę Oli \(noun)", "Tak, \(noun) wyślę Oli w piątek", "Jednak nie wyślę tego kurierem")
        let named = try nounCards(said, card: "\(title) dla Oli", withdrawn: title)
        #expect(asks(named.dropped))
        #expect(isReady(named.contract))
        let unnamed = try nounCards(said, card: "Mail w piątek", withdrawn: "")
        #expect(asks(unnamed.dropped))
        #expect(isReady(unnamed.contract))
    }

    /// A title names a thing, so a word of both titles counts although it is a verb elsewhere.
    @Test(arguments: ["Follow-up", "Write-up"]) func aWordOfBothTitlesJoinsThem(_ noun: String) throws {
        let said = (
            "I'll do the \(noun)", "Yes, I'll do that \(noun) on Friday", "Actually I won't do it by courier"
        )
        #expect(asks(try nounCards(said, card: "\(noun) for Ola", withdrawn: noun).dropped))
    }

    /// "Up" is a small word, so it joins no "Follow-up" with a "Write-up".
    @Test func aSmallWordOfBothTitlesJoinsNothing() throws {
        let said = ("I'll write to Ola", "Yes, I will write to Ola on Friday", "Actually I won't do it by courier")
        #expect(isReady(try nounCards(said, card: "Write-up for Ola", withdrawn: "Follow-up").dropped))
    }

    @Test(arguments: ["Mail", "Spotkanie", "Zadanie", "Wiadomość"])
    func aWordForTheKindOfActionJoinsNothing(_ kind: String) throws {
        let said = ("Wyślę to Oli", "Tak, wyślę to w piątek", "Jednak nie wyślę tego kurierem")
        #expect(isReady(try nounCards(said, card: "\(kind) dla Oli", withdrawn: kind).dropped))
    }

    /// "Call" and "invite" are verbs that say what is to be done, so they are shared words.
    @Test(arguments: ["call", "invite"]) func anEnglishVerbThatTellsTheThingJoinsThem(_ verb: String) throws {
        let said = (
            "I'll \(verb) Ola", "Yes, I will \(verb) Ola on Friday", "Actually I won't do it by courier"
        )
        #expect(asks(try nounCards(said, card: "Friday", withdrawn: "").dropped))
    }

    @Test func theTitleIsAlsoComparedWithAbout() throws {
        let said = ("Wyślę to Oli", "Tak, wyślę to w piątek", "Jednak nie wyślę tego kurierem")
        let cards = try nounCards(said, card: "PR dla Oli", withdrawn: "", about: ["PR"])
        #expect(asks(cards.dropped))
    }

    /// The same verb is not the same thing: "I'll review" and "please update" join nothing by themselves.
    @Test(arguments: [
        ("I'll review the budget for Ola", "I'll review the deck", "I won't review the deck"),
        ("We'll update the board for Ola", "We will update the roadmap", "We can't update the roadmap"),
    ])
    func theSameEnglishVerbJoinsNothing(_ other: String, _ first: String, _ back: String) throws {
        let filler = (0..<6).map { (Fixture.tomek as Int64?, "Item \($0).") }
        let meeting: [(Int64?, String)] =
            [(Fixture.marta, other + ".")] + filler + [(Fixture.marta, first + ".")] + filler
            + [(Fixture.marta, "Wyślę Tomkowi cennik."), (Fixture.marta, back + ".")]
        let cards = try detect(
            [Fixture.action("mail", "google", other, title: "Board", ["to": ["Ola"]]), prices],
            [dropping("mail", "Deck", quote: back, promise: [first], about: [])], lines: meeting)
        #expect(isReady(card(other, in: cards)))
    }

    // MARK: An answer the token limit cut

    private func cut(_ keeping: (String) -> String.Index?) throws -> [DetectedAction] {
        let whole = Fixture.answer(
            [surveyCard("mail"), contract], withdrawals: [surveyDropped(), surveyDropped(title: "Inne")]
        ).text
        let end = try #require(keeping(whole))
        var answer = ActionsPipeline.Answer(text: String(whole[..<end]))
        answer.stoppedByTokenLimit = true
        return try Fixture.pipeline(survey).detect([answer]).actions
    }

    /// Before the list, inside its first entry, inside its second one, and inside the actions, so that no list was
    /// written yet.
    @Test(arguments: ["\"withdrawals\"", "tej ankiety", "\"Inne\"", "\"Umowa dla Oli\""])
    func aListThatWasCutAsksAboutEveryCard(_ before: String) throws {
        let cards = try cut { $0.range(of: before)?.lowerBound }
        #expect(!cards.isEmpty)
        #expect(cards.allSatisfy { asks($0) })
    }

    /// Only the object's last brace is missing: nothing of the list was lost.
    @Test func aCutAfterTheWholeListLosesNothing() throws {
        let cards = try cut { $0.index(before: $0.endIndex) }
        #expect(asks(card(surveyAgain, in: cards)))
        #expect(isReady(card("Wyślę Oli umowę", in: cards)))
    }

    // MARK: Text instead of the list

    @Test func aTextInsteadOfTheListStillAsks() throws {
        let actions = try #require(
            Fixture.answer([surveyCard("mail"), contract]).text.components(separatedBy: "\"withdrawals\"").first)
        func cards(_ text: String) throws -> [DetectedAction] {
            try Fixture.pipeline(survey).detect([.init(text: actions + "\"withdrawals\": " + text + "}")]).actions
        }
        let said = try cards("\"Jednak nie wyślę tej ankiety\"")
        #expect(asks(card(surveyAgain, in: said)))
        #expect(isReady(card("Wyślę Oli umowę", in: said)))
        #expect(try cards("\"Odpuszczamy to\"").allSatisfy { asks($0) })
        for none in ["null", "\"\""] {
            #expect(try cards(none).allSatisfy { isReady($0) }, "\(none)")
        }
    }

    /// The card's words were said before and after a withdrawal nobody can prove.
    @Test func aCardSaidBeforeAndAfterAnUnprovenWithdrawalAsks() throws {
        let meeting: [(Int64?, String)] = [
            (Fixture.marta, "Wyślę Tomkowi cennik."), (Fixture.marta, "To jednak nie zadzwonię."),
            (Fixture.marta, "Wyślę Tomkowi cennik."),
        ]
        let cards = try detect([prices], [dropping("task", "Telefon")], lines: meeting)
        #expect(asks(card("Wyślę Tomkowi cennik", in: cards)))
    }

    // MARK: Entries the format refuses

    @Test func anEntryOfAnUnknownKindOrForTwoNamesStillAsks() throws {
        var twoNames = dropping()
        twoNames["to"] = ["Ola, Tomek"]
        for entry in [dropping("note"), twoNames, ["quote": withdrawn]] {
            let cards = try longerCards([entry])
            #expect(asks(cards.call), "\(entry)")
        }
    }

    @Test func aBareStringOrOneObjectInsteadOfTheListStillAsks() throws {
        for withdrawals in ["[\"\(withdrawn)\"]", "{\"quote\": \"\(withdrawn)\"}"] {
            let action = try #require(
                Fixture.answer([call("task")]).text.components(separatedBy: "\"withdrawals\"").first)
            let cards = try Fixture.pipeline(longer)
                .detect([.init(text: action + "\"withdrawals\": " + withdrawals + "}")]).actions
            #expect(asks(card(promised, in: cards)), "\(withdrawals)")
        }
    }

    /// Past the cap nothing is read, so no card may be left out.
    @Test func moreWithdrawalsThanAreReadAskEverywhere() throws {
        let other = dropping("mail", "Inne", quote: "Wyślę Tomkowi umowę z drukarnią", promise: [promised])
        let many = Array(repeating: dropping(promise: [promised]), count: 40)
        #expect(isReady(try longerCards(many).prices))
        #expect(asks(try longerCards(many + [other]).prices))
    }
}
