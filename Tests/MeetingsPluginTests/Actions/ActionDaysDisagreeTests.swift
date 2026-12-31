import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The model and the words give two days for one promise (LIN-124): nobody is known to be right, so the card asks about
/// the day, holds none and offers none. No name or sentence is real.
@Suite(.ownThread) struct ActionDaysDisagreeTests {
    private typealias Fixture = PipelineFixtures

    /// Friday 2027-08-27, Monday 2027-07-05, Tuesday 2027-07-13, Tuesday 2027-08-10 and Friday 2027-04-02.
    private static let august = ActionDayFromQuoteTests.at(2027, 8, 27)
    private static let panel = ActionDayFromQuoteTests.at(2027, 7, 5)
    private static let rehearsal = ActionDayFromQuoteTests.at(2027, 7, 13)
    private static let tenth = ActionDayFromQuoteTests.at(2027, 8, 10)
    private static let april = ActionDayFromQuoteTests.at(2027, 4, 2)

    struct Said: Sendable, CustomTestStringConvertible {
        var lines: [String]
        var startedAt: Date
        /// The day the model gave, and the words it pointed at.
        var day: String
        var phrase: String
        var quote: String

        var testDescription: String { lines.joined(separator: " / ") }
    }

    private static func said(
        _ lines: [String], on startedAt: Date, _ day: String, _ phrase: String, quote: String? = nil
    ) -> Said {
        Said(lines: lines, startedAt: startedAt, day: day, phrase: phrase, quote: quote ?? lines[lines.count - 1])
    }

    static let disputed: [Said] = [
        said(
            ["Wstawię przegląd za 2 tygodnie w środę 8 września, a nie, piątek o dziesiątej"], on: august,
            "2027-09-10", "piątek"),
        said(
            ["Wstawię przegląd za 2 tygodnie w środę 8 września, kurczę, wtedy mam urlop, dam czwartek o dziesiątej"],
            on: august, "2027-09-09", "czwartek"),
        said(
            ["Next panel, same time in September?", "Yes, I'll get the community room booked for the fourteenth"],
            on: panel, "2027-09-14", "the fourteenth"),
        said(
            ["A próba w przyszłym tygodniu?", "Zabukuję salkę na środę, wrzucę nam do kalendarza"], on: rehearsal,
            "2027-07-21", "na środę"),
        said(
            ["Zarezerwuję studio u znajomych na dziesiątego i wpiszę nam w kalendarz"], on: tenth, "2027-09-10",
            "na dziesiątego"),
        said(
            [
                "Wrzucę w kalendarz następny termin, za dwa tygodnie, żebyśmy nie odpłynęli", "Środy mam wolne",
                "Niech będzie środa",
            ], on: april, "2027-04-14", "środa"),
    ]

    private func cards(
        _ said: Said, _ actions: [[String: Any]], withdrawals: [[String: Any]] = []
    ) throws -> [DetectedAction] {
        let document = Fixture.document(said.lines.map { (Fixture.marta, $0 + ".") }, startedAt: said.startedAt)
        return try Fixture.pipeline(document).detect([Fixture.answer(actions, withdrawals: withdrawals)]).actions
    }

    private func event(_ said: Said, title: String = "Przegląd", _ more: [String: Any] = [:]) -> [String: Any] {
        let given: [String: Any] = ["date": said.day, "date_phrase": said.phrase]
        return Fixture.action("event", "google", said.quote, title: title, given.merging(more) { $1 })
    }

    private func card(_ said: Said, title: String = "Przegląd", _ more: [String: Any] = [:]) throws -> DetectedAction {
        try #require(try cards(said, [event(said, title: title, more)]).first)
    }

    /// The card asks about the day, has none and suggests none.
    private func asksForTheDay(_ card: DetectedAction, sourceLocation: SourceLocation = #_sourceLocation) {
        let value = card.value("when") ?? card.value("due")
        #expect(value == .empty, sourceLocation: sourceLocation)
        #expect(card.content.flags.unconfirmedDate, sourceLocation: sourceLocation)
        #expect(!card.content.flags.suggestedDate, sourceLocation: sourceLocation)
        #expect(card.content.readiness == .needsYou, sourceLocation: sourceLocation)
    }

    /// The day in the card's field, as `yyyy-MM-dd` in Warsaw; empty when it has none.
    private func day(_ card: DetectedAction) -> String {
        switch card.value("when") ?? card.value("due") {
        case .timeRange(let range):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = Fixture.warsaw
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: range.start)
        case .date(.day(let year, let month, let day)):
            return String(format: "%04d-%02d-%02d", year, month, day)
        default:
            return ""
        }
    }

    // MARK: Two days

    @Test(arguments: disputed) func twoDaysForOnePromiseAsk(_ said: Said) throws {
        asksForTheDay(try card(said))
    }

    @Test(arguments: disputed) func aTaskAsksTheSameWay(_ said: Said) throws {
        let action = Fixture.action(
            "task", "jira", said.quote, title: "Przegląd",
            ["due": said.day, "date_phrase": said.phrase, "assignee": "Marta"])
        asksForTheDay(try #require(try cards(said, [action]).first))
    }

    /// The hour and the guests are all there, so nothing but the day would have kept a wrong one from being sent.
    @Test func anHourAndGuestsDoNotMakeItReady() throws {
        let said = Self.said(
            [
                "A próba w przyszłym tygodniu?",
                "Zabukuję salkę na środę o dziesiątej dla mnie i Tomka, wrzucę nam do kalendarza",
            ], on: Self.rehearsal, "2027-07-21", "na środę")
        let card = try card(said, ["time": "10:00", "time_phrase": "o dziesiątej", "participants": ["Tomek"]])
        #expect(card.names("guests") == ["Tomek"])
        asksForTheDay(card)
    }

    /// Asked also when the card asks about something else, here about a person nobody named.
    @Test func itIsAskedBesideAnotherQuestion() throws {
        let card = try card(Self.disputed[3], ["participants": ["Bernard"]])
        #expect(card.content.flags.personUnconfirmed)
        asksForTheDay(card)
    }

    // MARK: Unchanged

    @Test(arguments: disputed) func aDayOnlyTheWordsGiveIsFilledIn(_ said: Said) throws {
        let action = Fixture.action("event", "google", said.quote, title: "Przegląd", ["date_phrase": said.phrase])
        let card = try #require(try cards(said, [action]).first)
        #expect(day(card) != "")
        #expect(!card.content.flags.unconfirmedDate)
    }

    @Test func equalDaysAreTheDay() throws {
        let said = Self.said(
            ["Zabukuję salkę na środę o dziesiątej i wrzucę nam do kalendarza"], on: Self.rehearsal, "2027-07-14",
            "na środę")
        let card = try card(said, ["time": "10:00", "time_phrase": "o dziesiątej"])
        #expect(day(card) == "2027-07-14")
        #expect(card.content.readiness == .ready)
    }

    /// The end of a week is its Friday or its Sunday, so the model's Sunday is no dispute.
    @Test func theEndOfAWeekStillSuggestsItsFriday() throws {
        let said = Self.said(
            ["Zabukuję salkę do końca tygodnia i wrzucę nam do kalendarza"], on: Self.rehearsal, "2027-07-18",
            "do końca tygodnia")
        let card = try card(said)
        #expect(day(card) == "2027-07-16")
        #expect(card.content.flags.suggestedDate)
        #expect(!card.content.flags.unconfirmedDate)
    }

    /// A day said in another line is only suggested, as before.
    @Test func aDayOfAnotherLineIsStillSuggested() throws {
        let said = Self.said(
            ["Próba może być na środę", "Zabukuję salkę i wrzucę nam do kalendarza"], on: Self.rehearsal,
            "2027-07-21", "na środę")
        let card = try card(said)
        #expect(day(card) == "2027-07-14")
        #expect(card.content.flags.unconfirmedDate)
        #expect(card.content.flags.suggestedDate)
    }

    // MARK: The end of a week

    /// Only the model's Sunday of a suggested Friday is no dispute. Any other day beside "do końca tygodnia" is a
    /// second day, and so is any beside a Friday the words name themselves. The meeting is on Tuesday 13 July.
    @Test(arguments: [
        ("do końca przyszłego tygodnia", "2027-07-16"), ("do końca tygodnia", "2027-07-23"),
        ("do końca tygodnia", "2027-07-14"), ("do końca tygodnia", "2027-07-17"),
        ("do piątku do końca tygodnia", "2027-07-23"), ("do piątku do końca tygodnia", "2027-07-18"),
    ])
    func anotherDayBesideTheEndOfAWeekAsks(_ phrase: String, _ given: String) throws {
        let said = Self.said(
            ["Zabukuję salkę \(phrase) i wrzucę nam do kalendarza"], on: Self.rehearsal, given, phrase)
        asksForTheDay(try card(said))
        let action = Fixture.action(
            "task", "jira", said.quote, title: "Przegląd",
            ["due": given, "date_phrase": phrase, "assignee": "Marta"])
        asksForTheDay(try #require(try cards(said, [action]).first))
    }

    @Test func theSundayOfTheNextWeekIsNoDisputeEither() throws {
        let said = Self.said(
            ["Zabukuję salkę do końca przyszłego tygodnia i wrzucę nam do kalendarza"], on: Self.rehearsal,
            "2027-07-25", "do końca przyszłego tygodnia")
        let card = try card(said)
        #expect(day(card) == "2027-07-23")
        #expect(card.content.flags.suggestedDate)
        #expect(!card.content.flags.unconfirmedDate)
    }

    // MARK: The card's texts

    /// One of `disputed` and a text that names one of its two days. A number of a day has to be one the line says,
    /// or the guard drops the whole card, so the dates are those of "na dziesiątego": 10 August or 10 September.
    @Test(arguments: [
        (3, "Próba w środę"), (3, "Rehearsal on Wednesday"), (4, "Studio dziesiątego"), (4, "Studio 10 sierpnia"),
        (4, "Studio we wtorek"), (4, "Studio on Friday"),
    ])
    func neitherDayStaysInATitleOrADescription(_ index: Int, _ text: String) throws {
        let said = Self.disputed[index]
        let card = try card(said, title: text, ["text": text])
        #expect(card.value("title") == .empty)
        #expect(card.value("description") == .empty)
        // The row shows the speaker's own words instead.
        #expect(said.quote.hasPrefix(card.content.title))
        asksForTheDay(card)
    }

    @Test func aTextWithoutEitherDayStays() throws {
        let card = try card(Self.disputed[3], title: "Salka na próbę", ["text": "Próba zespołu."])
        #expect(card.value("title") == .text("Salka na próbę"))
        #expect(card.value("description") == .longText("Próba zespołu."))
    }

    // MARK: Later mentions

    private static let again = [
        "Zabukuję salkę na środę i wrzucę nam do kalendarza", "Tę salkę zabukuję na próbę",
    ]

    private func joined(
        _ lines: [String], first: [String: Any], then second: [String: Any], title: String = "Salka"
    ) throws -> DetectedAction {
        let said = Self.said(lines, on: Self.rehearsal, "2027-07-21", "na środę")
        let actions = [
            Fixture.action("event", "google", lines[0], title: title, first),
            Fixture.action("event", "google", lines.count > 1 ? lines[1] : lines[0], title: title, second),
        ]
        let cards = try cards(said, actions)
        #expect(cards.count == 1)
        return try #require(cards.first)
    }

    private static var twoDays: [String: Any] { ["date": "2027-07-21", "date_phrase": "na środę"] }

    /// The model's day comes back with a later mention that has no words for it.
    @Test(arguments: ["2027-07-21", "2027-07-14", "2027-07-28"])
    func aLaterDayWithoutWordsDoesNotBringOneBack(_ given: String) throws {
        asksForTheDay(try joined(Self.again, first: Self.twoDays, then: ["date": given]))
    }

    @Test func aLaterMentionWithNoDayKeepsTheQuestion() throws {
        asksForTheDay(try joined(Self.again, first: Self.twoDays, then: [:]))
    }

    /// The same words proposed twice, once with the model's day and once without: they were said once.
    @Test func theSameWordsProposedAgainAnswerNothing() throws {
        let line = [Self.again[0]]
        let wordsOnly: [String: Any] = ["date_phrase": "na środę"]
        asksForTheDay(try joined(line, first: Self.twoDays, then: wordsOnly))
        asksForTheDay(try joined(line, first: wordsOnly, then: Self.twoDays))
    }

    /// The first word after the disputed quote is already later.
    @Test func aDaySaidRightAfterTheDisputedQuoteAnswersIt() throws {
        let line = "Zabukuję salkę na środę. Zabukuję salkę na czwartek"
        let said = Self.said([line], on: Self.rehearsal, "2027-07-21", "na środę")
        let actions = [
            Fixture.action("event", "google", "Zabukuję salkę na środę", title: "Salka", Self.twoDays),
            Fixture.action(
                "event", "google", "Zabukuję salkę na czwartek", title: "Salka",
                ["date": "2027-07-15", "date_phrase": "na czwartek"]),
        ]
        let cards = try cards(said, actions)
        #expect(cards.count == 1)
        #expect(day(try #require(cards.first)) == "2027-07-15")
    }

    /// The same sentence proposed again from a later word says nothing new, so it answers nothing.
    @Test(arguments: [false, true]) func theSameSentenceFromALaterWordAnswersNothing(_ isAgreed: Bool) throws {
        var again: [String: Any] = ["date_phrase": "na środę"]
        if isAgreed { again["date"] = "2027-07-14" }
        let said = Self.said([Self.again[0]], on: Self.rehearsal, "2027-07-21", "na środę")
        let actions = [
            Fixture.action("event", "google", Self.again[0], title: "Salka", Self.twoDays),
            Fixture.action("event", "google", "salkę na środę i wrzucę", title: "Salka", again),
        ]
        let cards = try cards(said, actions)
        #expect(cards.count == 1)
        asksForTheDay(try #require(cards.first))
    }

    /// A short disputed quote inside a longer one does not end the longer one early.
    @Test func aShortQuoteInsideTheDisputedOneDoesNotEndItEarly() throws {
        let said = Self.said([Self.again[0]], on: Self.rehearsal, "2027-07-21", "na środę")
        let actions = [
            Fixture.action("event", "google", Self.again[0], title: "Salka", Self.twoDays),
            Fixture.action("event", "google", "salkę na środę", title: "Salka", Self.twoDays),
            Fixture.action(
                "event", "google", "wrzucę nam do kalendarza", title: "Salka", ["date_phrase": "na środę"]),
        ]
        let cards = try cards(said, actions)
        #expect(cards.count == 1)
        asksForTheDay(try #require(cards.first))
    }

    /// The day of an earlier mention whose weekday could not be read is only suggested there. It may be one of the two a
    /// later mention disputes, so the joined card suggests none.
    @Test func anOlderSuggestionDoesNotComeBackToADisputedCard() throws {
        let lines = ["Zabukuję salkę za tydzień w piontek i wrzucę nam do kalendarza", Self.again[0]]
        let garbled: [String: Any] = ["date": "2027-07-23", "date_phrase": "za tydzień w piontek"]
        let alone = try joined([lines[0]], first: garbled, then: garbled)
        #expect(day(alone) == "2027-07-23")
        #expect(alone.content.flags.suggestedDate)
        asksForTheDay(try joined(lines, first: garbled, then: Self.twoDays))
    }

    /// A day of another sentence is no answer, and it may be one of the two.
    @Test func aDayOfAnotherSentenceIsNotSuggested() throws {
        let lines = [Self.again[0], "Tę salkę zabukuję na próbę. Demo jest w środę"]
        let said = Self.said(lines, on: Self.rehearsal, "2027-07-21", "na środę")
        let actions = [
            Fixture.action("event", "google", lines[0], title: "Salka", Self.twoDays),
            Fixture.action(
                "event", "google", "Tę salkę zabukuję na próbę", title: "Salka", ["date_phrase": "w środę"]),
        ]
        asksForTheDay(try #require(try cards(said, actions).first))
    }

    /// An earlier mention's day does not fill a later dispute.
    @Test func anEarlierDayDoesNotFillALaterDispute() throws {
        let lines = [Self.again[1], Self.again[0]]
        asksForTheDay(try joined(lines, first: ["date_phrase": "na środę"], then: Self.twoDays))
    }

    /// Somebody says the day again and both readings agree: that is the day.
    @Test func aLaterDayBothAgreeOnAnswersIt() throws {
        let lines = [Self.again[0], "Tę salkę zabukuję na czwartek"]
        let card = try joined(lines, first: Self.twoDays, then: ["date": "2027-07-15", "date_phrase": "na czwartek"])
        #expect(day(card) == "2027-07-15")
        #expect(!card.content.flags.unconfirmedDate)
    }

    /// The second question takes off the question of a withdrawal, never that of the day.
    @Test func theSecondQuestionDoesNotBringADayBack() throws {
        let lines = [
            "Wyślę Tomkowi ofertę na regały", "Zabukuję salkę na środę", "Oferty na regały jednak nie wysyłam",
        ]
        let said = Self.said(lines, on: Self.rehearsal, "2027-07-21", "na środę", quote: lines[1])
        let taken = Fixture.withdrawal("mail", "Oferta na regały", lines[2]).merging(["promise": [lines[0]]]) { $1 }
        let document = Fixture.document(lines.map { (Fixture.marta, $0 + ".") }, startedAt: said.startedAt)
        let outcome = try Fixture.pipeline(document).detect([
            Fixture.answer([event(said, title: "Salka")], withdrawals: [taken])
        ])
        asksForTheDay(try #require(outcome.actions.first))
        asksForTheDay(try #require(outcome.second?.cards.first).freed)
    }

    // MARK: Two guards a review found without a test

    /// A date beside a count joins it only when both are one day.
    @Test func aCountJoinsOnlyTheDateOfItsOwnDay() {
        let resolver = ActionDateResolver(meetingDate: Self.august, timeZone: Fixture.warsaw)
        func pairs(_ text: String) -> [ActionDay?] {
            let (words, breaks) = ActionDateResolver.clauseWords(text)
            return resolver.countsBesideTheirDates(in: words, breaks: breaks).map(\.day)
        }
        #expect(pairs("za 2 tygodnie w środę 8 września") == [ActionDay(year: 2027, month: 9, day: 8)])
        #expect(pairs("za 2 tygodnie w środę 9 września") == [])
        #expect(pairs("za 2 tygodnie w środę 15 września") == [])
    }

    /// "Half 10" is an hour only where a word before it says an hour comes.
    @Test(arguments: [
        ("I'll send you the half 10", false), ("I'll put it in the book, half 10", false),
        ("I'll book it at, half 10", false), ("I'll book it at half 10", true),
        ("I'll book it on Friday, half 10", true),
    ])
    func halfAndANumberNeedsItsAnnouncement(_ line: String, _ isHour: Bool) {
        #expect(ActionDateResolver.saysHalfHours(line, folded: ActionText.folded(line)) == isHour)
    }
}
