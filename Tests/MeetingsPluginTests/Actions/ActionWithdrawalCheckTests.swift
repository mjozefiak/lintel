import Testing

@testable import MeetingsPlugin

/// The judge of the second question about a taken back promise: it only ever takes that question off a card, and only
/// when every answer is certain and holds up (LIN-54). Invented meetings, shaped like the misses of the measurement.
struct ActionWithdrawalCheckTests {
    typealias Check = ActionWithdrawalCheck

    private static let anna = "anna"
    private static let marek = "marek"

    private static func line(_ speaker: String?, _ text: String) -> Check.Line {
        Check.Line(speaker: speaker, text: text)
    }

    private static let lines = [
        line(anna, "Wyślę panu Nowakowi ofertę na regały w piątek."),
        line(marek, "Zamówię farbę do magazynu w poniedziałek."),
        line(anna, "A ja przygotuję grafik dyżurów na maj."),
        line(marek, "Dobra."),
        line(anna, "Z ofertą na regały jednak daję spokój, nie wysyłam."),
        line(anna, "Napiszę za to notatkę o reklamacji."),
    ]

    private static func card(_ line: Int, _ person: String?, _ title: String) -> Check.Card {
        Check.Card(lines: [line], people: person.map { [$0] }, titles: [ActionText.title(title)])
    }

    private static let offer = card(1, anna, "Oferta na regały")
    private static let paint = card(2, marek, "Farba do magazynu")
    private static let rota = card(3, anna, "Grafik dyżurów")
    private static let note = card(6, anna, "Notatka o reklamacji")

    private static func withdrawal(
        _ line: Int, promise: String, on promised: Set<Int>, titles: Set<String> = [], quote: String? = nil
    ) -> Check.Withdrawal {
        Check.Withdrawal(
            lines: [line], quote: quote ?? lines[line - 1].text, promise: [promise], promised: promised, titles: titles)
    }

    /// "I will not send the offer": the words name it.
    private static let named = withdrawal(
        5, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1], titles: ["oferta na regaly"])

    private static func meeting(
        lines: [Check.Line] = lines, withdrawals: [Check.Withdrawal] = [named],
        cards: [Check.Card] = [offer, paint, rota], variant: Check.Variant? = nil
    ) -> Check.Meeting {
        var meeting = Check.Meeting(lines: lines, withdrawals: withdrawals, cards: cards)
        // Without one, the app's.
        if let variant { meeting.variant = variant }
        return meeting
    }

    private static func reply(
        promise: String = #"[{"line": 1, "words": "ofertę na regały"}]"#,
        cards: String = #"{"K1": "same", "K2": "other", "K3": "other"}"#
    ) -> Check.Answer {
        Check.Answer(text: #"{"promise": \#(promise), "cards": \#(cards)}"#)
    }

    private static func cleared(_ meeting: Check.Meeting, _ answers: Check.Answer...) -> Set<Int> {
        Check.cleared(meeting, answers: Dictionary(uniqueKeysWithValues: answers.enumerated().map { ($0, [$1]) }))
    }

    @Test func aCertainAnswerFreesTheOtherCards() {
        let meeting = Self.meeting()
        #expect(Check.questions(meeting) == [0])
        #expect(Self.cleared(meeting, Self.reply()) == [1, 2])
        #expect(Self.cleared(meeting, Check.Answer(text: "```json\n\(Self.reply().text)\n```")) == [1, 2])
    }

    /// Five promises and five withdrawals of them, and a card nobody took back.
    private static func taken(_ count: Int) -> Check.Meeting {
        let promises = [
            "Wyślę ofertę na regały.", "Zamówię drabinę do magazynu.", "Przygotuję grafik dyżurów na maj.",
            "Napiszę notatkę o reklamacji.", "Zadzwonię do firmy sprzątającej.",
        ]
        let back = [
            "Z ofertą na regały daję spokój.", "Drabiny jednak nie zamawiam.", "Grafiku dyżurów nie robię.",
            "Notatki o reklamacji nie piszę.", "Do firmy sprzątającej nie dzwonię.",
        ]
        let lines = (promises + ["Zamówię farbę w poniedziałek."] + back).enumerated().map {
            line($0.offset == 5 ? marek : anna, $0.element)
        }
        let withdrawals = (0..<count).map {
            Check.Withdrawal(lines: [7 + $0], quote: back[$0], promise: [promises[$0]], promised: [$0 + 1], titles: [])
        }
        return Check.Meeting(lines: lines, withdrawals: withdrawals, cards: [card(6, marek, "Farba")])
    }

    /// Four withdrawals are asked about, all of them; with five none, not the first four.
    @Test func pastFourWithdrawalsNothingIsAsked() {
        #expect(Check.maxAsked == 4)
        #expect(Check.questions(Self.taken(4)) == [0, 1, 2, 3])
        #expect(Check.questions(Self.taken(5)).isEmpty)
        #expect(Check.cleared(Self.taken(5), answers: [:]).isEmpty)
    }

    @Test(arguments: [
        "", "Both cards are other.", #"{"cards": {"K1": "same", "K2": "other", "K3": "other"}}"#,
        #"{"promise": [], "cards": {"K1": "same", "K2": "other", "K3": "other"}}"#,
        #"{"promise": [{"line": 1, "words": "ofertę na regały"}], "cards": []}"#,
    ])
    func anUnreadableOrEmptyAnswerFreesNothing(text: String) {
        #expect(Self.cleared(Self.meeting(), Check.Answer(text: text)).isEmpty)
    }

    @Test(arguments: [
        // A line that is not there, the withdrawal itself, a later one, and no whole number.
        #"[{"line": 0, "words": "ofertę na regały"}]"#, #"[{"line": 99, "words": "ofertę na regały"}]"#,
        #"[{"line": 1, "words": "ofertę na regały"}, {"line": 5, "words": "ofertą na regały"}]"#,
        #"[{"line": 1, "words": "ofertę na regały"}, {"line": 6, "words": "notatkę o reklamacji"}]"#,
        #"[{"line": 1.5, "words": "ofertę na regały"}]"#, #"[{"line": "1", "words": "ofertę na regały"}]"#,
        // Words the line does not have, a part of a word, none.
        #"[{"line": 1, "words": "ofertę na biurka"}]"#, #"[{"line": 1, "words": "ofert"}]"#,
        #"[{"line": 1, "words": " "}]"#, #"[{"line": 1}]"#,
        // One wrong entry spoils the list.
        #"[{"line": 1, "words": "ofertę na regały"}, {"line": 2, "words": "drabinę"}]"#,
        // A line of another promise than the first answer's.
        #"[{"line": 3, "words": "grafik dyżurów na maj"}]"#,
    ])
    func aPromiseThatDoesNotHoldUpFreesNothing(promise: String) {
        #expect(Self.cleared(Self.meeting(), Self.reply(promise: promise)).isEmpty)
    }

    @Test(arguments: [
        #"{"K1": "same", "K2": "other"}"#, #"{"K1": "same", "K2": "other", "K3": "other", "K4": "other"}"#,
        #"{"K1": "same", "K2": "other", "K3": "other", "K2": "same"}"#,
        #"{"K1": "same", "K2": "other", "K3": true}"#,
    ])
    func everyCardIsGivenExactlyOnce(cards: String) {
        #expect(Self.cleared(Self.meeting(), Self.reply(cards: cards)).isEmpty)
    }

    @Test(arguments: ["same", "unsure", "Other", "other?", ""])
    func onlyOtherFreesACard(verdict: String) {
        let answer = Self.reply(cards: #"{"K1": "other", "K2": "\#(verdict)", "K3": "other"}"#)
        // The first card stands on the promise: `other` does not free it either.
        #expect(Self.cleared(Self.meeting(), answer) == [2])
    }

    @Test func aMissingACutOrAnEndlessAnswerFreesNothing() {
        let meeting = Self.meeting()
        #expect(Check.cleared(meeting, answers: [:]).isEmpty)
        #expect(Check.cleared(meeting, answers: [0: []]).isEmpty)
        var cut = Self.reply()
        cut.stoppedByTokenLimit = true
        #expect(Self.cleared(meeting, cut).isEmpty)
        let long = Check.Answer(text: String(repeating: " ", count: Check.maxAnswerLength) + Self.reply().text)
        #expect(Self.cleared(meeting, long).isEmpty)
    }

    @Test func whatTheFirstAnswerSaysHoldsACardWhateverTheSecondSays() {
        var titled = Self.paint
        titled.titles = ["oferta na regaly"]
        var onPromise = Self.rota
        onPromise.lines = [1, 3]
        var reduced = Self.rota
        reduced.tookSomebodyOff = true
        var anywhere = Self.rota
        anywhere.lines = []
        var quiet = Self.rota
        quiet.asks = false
        for card in [titled, onPromise, reduced, anywhere, quiet] {
            let meeting = Self.meeting(cards: [Self.offer, Self.paint, card])
            #expect(Self.cleared(meeting, Self.reply()) == [1])
        }
        // With no card left to free nothing is asked.
        #expect(Check.questions(Self.meeting(cards: [Self.offer, titled])).isEmpty)
    }

    @Test func aCardOnALineTheSecondAnswerNamesKeepsAsking() {
        let answer = Self.reply(
            promise: #"[{"line": 1, "words": "ofertę na regały"}, {"line": 2, "words": "Zamówię farbę"}]"#)
        #expect(Self.cleared(Self.meeting(), answer) == [2])
    }

    @Test func aWithdrawalThatCannotBeFoundHoldsEveryCard() {
        var lost = Self.named
        lost.lines = []
        let meeting = Self.meeting(withdrawals: [Self.named, lost])
        #expect(Check.questions(meeting).isEmpty)
        #expect(Self.cleared(meeting, Self.reply(), Self.reply()).isEmpty)
        #expect(Check.questions(Self.meeting(withdrawals: [])).isEmpty)
        #expect(Self.cleared(Self.meeting(withdrawals: [])).isEmpty)
    }

    /// A cut first answer, or an entry nobody can read: a withdrawal may be missing.
    @Test func anIncompleteListOfWithdrawalsAsksNothing() {
        var meeting = Self.meeting()
        meeting.isListComplete = false
        #expect(Check.questions(meeting).isEmpty)
        #expect(Self.cleared(meeting, Self.reply()).isEmpty)
    }

    /// "Yes, I will take care of it" says nothing of what it is about, so no answer can rest on it.
    @Test func aPromiseThatSaysNothingFreesNothing() {
        var lines = Self.lines
        lines[0] = Self.line(Self.anna, "Tak, zajmę się tym.")
        let answer = Self.reply(promise: #"[{"line": 1, "words": "zajmę się tym"}]"#)
        #expect(Self.cleared(Self.meeting(lines: lines), answer).isEmpty)
    }

    /// The answer names a promise of somebody else than who takes it back.
    @Test func aPromiseOfSomebodyElseFreesNothing() {
        var lines = Self.lines
        lines[0] = Self.line(Self.marek, "Wyślę panu Nowakowi ofertę na regały w piątek.")
        #expect(Self.cleared(Self.meeting(lines: lines), Self.reply()).isEmpty)
        // Or nobody can say who takes it back.
        lines = Self.lines
        lines[4] = Self.line(nil, lines[4].text)
        #expect(Self.cleared(Self.meeting(lines: lines), Self.reply()).isEmpty)
    }

    /// Two withdrawals said to take back one promise: one answer is wrong. Every withdrawal needs its own answer.
    @Test func twoWithdrawalsNeedTwoAnswersThatDoNotCross() {
        var lines = Self.lines
        lines.append(Self.line(Self.marek, "A farby do magazynu nie zamawiam."))
        lines.append(Self.line(Self.anna, "Grafik zostaje."))
        let paint = Self.withdrawal(
            7, promise: "Zamówię farbę do magazynu", on: [2], quote: "A farby do magazynu nie zamawiam.")
        let meeting = Self.meeting(lines: lines, withdrawals: [Self.named, paint])
        let first = Self.reply(cards: #"{"K1": "same", "K2": "other", "K3": "other"}"#)
        let second = Self.reply(
            promise: #"[{"line": 2, "words": "Zamówię farbę"}]"#,
            cards: #"{"K1": "other", "K2": "same", "K3": "other"}"#)
        #expect(Check.questions(meeting) == [0, 1])
        #expect(Self.cleared(meeting, first, second) == [2])
        #expect(Self.cleared(meeting, first).isEmpty)
        let crossed = Self.reply(
            promise: #"[{"line": 2, "words": "Zamówię farbę"}, {"line": 1, "words": "ofertę na regały"}]"#,
            cards: #"{"K1": "other", "K2": "same", "K3": "other"}"#)
        #expect(Self.cleared(meeting, first, crossed).isEmpty)
        // The same words reported twice are one withdrawal.
        let twice = Self.meeting(withdrawals: [Self.named, Self.named])
        #expect(Self.cleared(twice, Self.reply(), Self.reply()) == [1, 2])
    }

    /// Nobody knows who takes it back, the promise is not in the transcript before it, or two withdrawals share one
    /// promised line: nothing could be cleared, so nothing is asked.
    @Test func noQuestionWhenNoAnswerCouldClear() {
        var room = Self.lines
        room[4] = Self.line(nil, room[4].text)
        #expect(Check.questions(Self.meeting(lines: room)).isEmpty)
        for promised: Set<Int> in [[], [6]] {
            var unheard = Self.named
            unheard.promised = promised
            #expect(Check.questions(Self.meeting(withdrawals: [unheard])).isEmpty)
        }
        // Nothing before it says what a promise is about, or nothing there was said by who takes it back.
        var empty = Self.lines
        var others = Self.lines
        for place in 0..<4 {
            empty[place] = Self.line(Self.anna, "Tak, zajmę się tym.")
            others[place] = Self.line(Self.marek, others[place].text)
        }
        #expect(Check.questions(Self.meeting(lines: empty)).isEmpty)
        #expect(Check.questions(Self.meeting(lines: others)).isEmpty)
        var lines = Self.lines
        lines.append(Self.line(Self.anna, "Oferty na regały naprawdę nie wysyłam."))
        let again = Self.withdrawal(
            7, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1], quote: lines[6].text)
        #expect(Check.questions(Self.meeting(lines: lines, withdrawals: [Self.named, again])).isEmpty)
    }

    /// One line may take two promises back: two withdrawals, which may not rest on one promise.
    @Test func twoWithdrawalsOfOneLineAreTwo() {
        var lines = Self.lines
        lines[4] = Self.line(Self.anna, "Oferty na regały nie wysyłam i farby na regały też nie zamawiam.")
        let offer = Self.withdrawal(
            5, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1], quote: "Oferty na regały nie wysyłam")
        let paint = Self.withdrawal(
            5, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1],
            quote: "farby na regały też nie zamawiam")
        let meeting = Self.meeting(lines: lines, withdrawals: [offer, paint])
        #expect(Check.questions(meeting).isEmpty)
        #expect(Self.cleared(meeting, Self.reply(), Self.reply()).isEmpty)
        // With more lines of promises it asks, and two answers on one line still contradict each other.
        var wider = paint
        wider.promised = [1, 2]
        let asked = Self.meeting(lines: lines, withdrawals: [offer, wider])
        #expect(Check.questions(asked) == [0, 1])
        #expect(Self.cleared(asked, Self.reply(), Self.reply()).isEmpty)
    }

    /// One sentence may take two promises back, reported twice with the same words, or with words that differ in a
    /// symbol only. Whatever tells them apart makes them two.
    @Test(arguments: [
        ("Oferty nie wysyłam i farby nie zamawiam", "Oferty nie wysyłam i farby nie zamawiam", "oferta", "farba"),
        ("Oferty na kurs C++ nie wysyłam", "Oferty na kurs C# nie wysyłam", "oferta", "oferta"),
    ])
    func anyDifferenceMakesTwoWithdrawals(_ first: String, _ second: String, _ firstTitle: String, _ title: String) {
        var lines = Self.lines
        lines[4] = Self.line(Self.anna, "\(first). \(second).")
        let withdrawals = [(first, firstTitle), (second, title)].map {
            Self.withdrawal(
                5, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1], titles: [$0.1], quote: $0.0)
        }
        let meeting = Self.meeting(lines: lines, withdrawals: withdrawals)
        #expect(Check.questions(meeting).isEmpty)
        #expect(Self.cleared(meeting, Self.reply(), Self.reply()).isEmpty)
    }

    /// The same report twice is one withdrawal; one that names another promised line is not.
    @Test func theSameReportTwiceIsOne() {
        let meeting = Self.meeting(withdrawals: [Self.named, Self.named])
        #expect(Self.cleared(meeting, Self.reply(), Self.reply()) == [1, 2])
        var wider = Self.named
        wider.promised = [1, 3]
        let two = Self.meeting(withdrawals: [Self.named, wider])
        #expect(Self.cleared(two, Self.reply(), Self.reply()).isEmpty)
    }

    /// An earlier mention said more than the card holds: only the question says so.
    @Test func aCardThatLeftSomethingOutKeepsAsking() {
        var short = Self.paint
        short.leftSomethingOut = true
        let meeting = Self.meeting(cards: [Self.offer, short, Self.rota])
        #expect(Self.cleared(meeting, Self.reply()) == [2])
    }

    // MARK: It only takes a question off

    @Test(arguments: [Check.Variant.vagueHolds, .conditionsOnly])
    func noAnswerPutsAQuestionOnACard(variant: Check.Variant) {
        var quiet = Self.paint
        quiet.asks = false
        let meeting = Self.meeting(cards: [Self.offer, quiet, Self.rota], variant: variant)
        for verdict in ["other", "same", "unsure"] {
            let answer = Self.reply(cards: #"{"K1": "\#(verdict)", "K2": "\#(verdict)", "K3": "\#(verdict)"}"#)
            let cleared = Self.cleared(meeting, answer)
            #expect(cleared.isSubset(of: Set(meeting.cards.indices.filter { meeting.cards[$0].asks })))
            #expect(cleared == (verdict == "other" ? [2] : []))
        }
        var silent = meeting
        silent.cards = [quiet, quiet, quiet]
        #expect(Check.questions(silent).isEmpty)
        #expect(Self.cleared(silent, Self.reply()).isEmpty)
    }

    // MARK: A withdrawal that names nothing

    /// "Then I will not send it": no word of it is in the promise.
    private static let vague = withdrawal(
        5, promise: "Wyślę panu Nowakowi ofertę na regały", on: [1], quote: "To ja jednak tego nie zrobię.")

    /// Every card `other`, for three cards and for four.
    private static let vagueReply = reply(cards: #"{"K1": "other", "K2": "other", "K3": "other"}"#)
    private static let vagueReplyOfFour = reply(cards: #"{"K1": "other", "K2": "other", "K3": "other", "K4": "other"}"#)

    @Test(arguments: [
        ("Z ofertą na regały daję spokój.", false), ("Oferty nie wysyłam.", false),
        ("To ja jednak tego nie zrobię.", true), ("Jemu nie wysyłam.", true), ("Drabiny nie kupuję.", true),
    ])
    func aWordOfTheQuoteIsSaidInThePromise(quote: String, isVague: Bool) {
        var withdrawal = Self.named
        withdrawal.quote = quote
        #expect(Check.isVague(withdrawal, names: []) == isVague)
        // Nothing to compare with says nothing.
        withdrawal.promise = []
        #expect(Check.isVague(withdrawal, names: []))
    }

    @Test func itHoldsTheCardsOfItsPersonsThatStandBeforeItWhateverTheAnswerSays() {
        let meeting = Self.meeting(
            withdrawals: [Self.vague], cards: [Self.offer, Self.paint, Self.rota, Self.note], variant: .vagueHolds)
        #expect(Check.questions(meeting) == [0])
        // Somebody else's card and a later one of the same person may be freed; hers before it may not.
        #expect(Self.cleared(meeting, Self.vagueReplyOfFour) == [1, 3])
        let hers = Self.meeting(withdrawals: [Self.vague], cards: [Self.offer, Self.rota], variant: .vagueHolds)
        #expect(Check.questions(hers).isEmpty)
    }

    /// Marek drops what Anna promised: the cards of both are held, a third person's are not.
    @Test func itsPersonsAreWhoSaidItAndWhoPromised() {
        var lines = Self.lines
        lines[4] = Self.line(Self.marek, "To już nieaktualne.")
        var third = Self.paint
        third.people = ["ola"]
        let meeting = Self.meeting(
            lines: lines, withdrawals: [Self.vague], cards: [Self.paint, Self.rota, third], variant: .vagueHolds)
        #expect(Check.persons(of: Self.vague, in: meeting) == [Self.anna, Self.marek])
        #expect(Check.questions(meeting) == [0])
        var alone = meeting
        alone.cards = [Self.paint, Self.rota]
        #expect(Check.questions(alone).isEmpty)
    }

    @Test func itHoldsEveryCardBeforeItWithoutAPromiseOrACertainVoice() {
        let cards = [Self.offer, Self.paint, Self.rota]
        func asked(
            lines: [Check.Line] = Self.lines, _ withdrawal: Check.Withdrawal = Self.vague, cards: [Check.Card]
        ) -> [Int] {
            Check.questions(
                Self.meeting(lines: lines, withdrawals: [withdrawal], cards: cards, variant: .vagueHolds))
        }
        var unpromised = Self.vague
        unpromised.promise = []
        unpromised.promised = []
        #expect(asked(unpromised, cards: cards).isEmpty)
        for place in [0, 4] {
            var lines = Self.lines
            lines[place] = Self.line(nil, lines[place].text)
            #expect(asked(lines: lines, cards: cards).isEmpty)
        }
        // A card whose person nobody knows.
        var unsure = Self.paint
        unsure.people = nil
        #expect(asked(cards: [unsure]).isEmpty)
    }

    // MARK: The app's rule

    /// The cards of the persons of a withdrawal that names nothing are judged like any other.
    @Test func theAppJudgesAVagueWithdrawalByTheConditionsAlone() {
        #expect(Check.Meeting(lines: [], withdrawals: [], cards: []).variant == .conditionsOnly)
        let meeting = Self.meeting(withdrawals: [Self.vague])
        #expect(Check.questions(meeting) == [0])
        #expect(Self.cleared(meeting, Self.vagueReply) == [1, 2])
    }

    @Test func aVagueWithdrawalKeepsTheQuestionWithoutACertainAnswer() {
        let meeting = Self.meeting(withdrawals: [Self.vague])
        // Not sure of one card: that one keeps asking.
        let unsure = Self.reply(cards: #"{"K1": "other", "K2": "unsure", "K3": "other"}"#)
        #expect(Self.cleared(meeting, unsure) == [2])
        let all = Self.reply(cards: #"{"K1": "unsure", "K2": "unsure", "K3": "unsure"}"#)
        #expect(Self.cleared(meeting, all).isEmpty)
        // Cut.
        var cut = Self.vagueReply
        cut.stoppedByTokenLimit = true
        #expect(Self.cleared(meeting, cut).isEmpty)
        // Wrong: unreadable, a promise that is not there, a card left out.
        for wrong in [
            Check.Answer(text: "Both cards are other."),
            Self.reply(promise: #"[{"line": 1, "words": "ofertę na biurka"}]"#),
            Self.reply(cards: #"{"K2": "other", "K3": "other"}"#),
        ] {
            #expect(Self.cleared(meeting, wrong).isEmpty)
        }
        // None.
        #expect(Check.cleared(meeting, answers: [:]).isEmpty)
        #expect(Check.cleared(meeting, answers: [0: []]).isEmpty)
    }

    /// Every answer about one withdrawal holds up, names one promise and says `other`.
    @Test func severalAnswersAboutOneWithdrawalHaveToAgree() {
        var both = Self.named
        both.promised = [1, 3]
        let meeting = Self.meeting(withdrawals: [both], cards: [Self.paint, Self.note])
        let first = Self.reply(cards: #"{"K1": "other", "K2": "other"}"#)
        func cleared(_ second: Check.Answer) -> Set<Int> {
            Check.cleared(meeting, answers: [0: [first, second]])
        }
        #expect(cleared(first) == [0, 1])
        #expect(cleared(Self.reply(cards: #"{"K1": "unsure", "K2": "other"}"#)) == [1])
        #expect(
            cleared(
                Self.reply(
                    promise: #"[{"line": 3, "words": "grafik dyżurów"}]"#,
                    cards: #"{"K1": "other", "K2": "other"}"#)
            ).isEmpty)
        #expect(cleared(Check.Answer(text: "")).isEmpty)
    }
}
