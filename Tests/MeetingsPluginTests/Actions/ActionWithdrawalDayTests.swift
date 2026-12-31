import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card that asks whether its promise still stands keeps the day said for it, as a suggestion and with its hour,
/// and goes on asking about that day (LIN-124). No name or sentence is real.
@Suite(.ownThread) struct ActionWithdrawalDayTests {
    private typealias Fixture = PipelineFixtures

    private static let promise = "Wyślę Tomkowi ofertę na regały."
    private static let takenBack = "Oferty na regały jednak nie wysyłam."
    static let quote = "Umówię nas na przegląd magazynu"
    /// The meeting is on Wednesday 2026-12-09, in Warsaw.
    private static let friday = ActionTestFixtures.day(2026, 12, 11)

    static func event(_ quote: String, date: String?, phrase: String?) -> [String: Any] {
        var more: [String: Any] = ["time": "14:30", "time_phrase": "o 14:30"]
        more["date"] = date
        more["date_phrase"] = phrase
        return Fixture.action("event", "google", quote, title: "Przegląd magazynu", more)
    }

    private static var withdrawal: [String: Any] {
        Fixture.withdrawal("mail", "Oferta na regały", "Oferty na regały jednak nie wysyłam")
            .merging(["promise": ["Wyślę Tomkowi ofertę na regały"]]) { $1 }
    }

    static func detect(_ lines: [String], _ actions: [[String: Any]]) throws -> ActionsPipeline.Outcome {
        try Fixture.pipeline(lines.map { (Fixture.marta, $0) })
            .detect([Fixture.answer(actions, withdrawals: [withdrawal])])
    }

    private static func start() throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Fixture.warsaw
        return try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 30)))
    }

    private static func when(_ card: DetectedAction) -> ActionValue? {
        card.value("when")
    }

    /// The day is said on another line than the promise, so it is only suggested.
    static let dayElsewhere = [
        promise, "Przegląd magazynu jest w piątek o 14:30.", quote + ".", takenBack,
    ]

    @Test func theDaySaidForTheCardStaysWithItsHour() throws {
        let outcome = try Self.detect(
            Self.dayElsewhere, [Self.event(Self.quote, date: "2026-12-11", phrase: "w piątek")])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
        #expect(card.content.readiness == .needsYou)
        let start = try Self.start()
        #expect(Self.when(card) == .timeRange(ActionTimeRange(start: start, end: start + 1_800)))
    }

    /// The second question takes only the other question off: such a day never makes a card ready by itself.
    @Test func theSecondQuestionLeavesTheDayQuestion() throws {
        let outcome = try Self.detect(
            Self.dayElsewhere, [Self.event(Self.quote, date: "2026-12-11", phrase: "w piątek")])
        let card = try #require(ActionWithdrawalWiringTests.allCleared(outcome).actions.first)
        #expect(!card.content.flags.withdrawalReported)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
        #expect(card.content.readiness == .needsYou)
        let start = try Self.start()
        #expect(Self.when(card) == .timeRange(ActionTimeRange(start: start, end: start + 1_800)))
    }

    /// The model's own day for words that leave it open: said, so it is offered.
    @Test func theModelsDayForWordsInDoubtStays() throws {
        let quote = "Umówię nas na przegląd w piątek zamiast w czwartek"
        let outcome = try Self.detect(
            [Self.promise, quote + ".", Self.takenBack],
            [Self.event(quote, date: "2026-12-11", phrase: "w piątek zamiast w czwartek")])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.withdrawalReported && card.content.flags.unconfirmedDate)
        #expect(card.content.flags.suggestedDate)
    }

    @Test(arguments: [
        "A przegląd nie w piątek, tylko w przyszłym tygodniu.",
        "Piątek jednak odpada.",
        "Przesuńmy to z piątku na kiedy indziej.",
    ])
    func aDayTheLaterWordsPutAsideIsNotSuggested(_ later: String) throws {
        let outcome = try Self.detect(
            Self.dayElsewhere + [later], [Self.event(Self.quote, date: "2026-12-11", phrase: "w piątek")])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.withdrawalReported && card.content.flags.unconfirmedDate)
        #expect(!card.content.flags.suggestedDate)
        #expect(Self.when(card) == .empty)
        // What was left off keeps the question about the promise, whatever the second answer says.
        let answered = try #require(ActionWithdrawalWiringTests.allCleared(outcome).actions.first)
        #expect(answered.content.flags.withdrawalReported)
    }

    /// "Not Thursday, only Friday": Friday is the new day and stays.
    @Test func theDayThatTookAnothersPlaceStays() throws {
        let outcome = try Self.detect(
            [Self.promise, "Przegląd nie w czwartek, tylko w piątek o 14:30.", Self.quote + ".", Self.takenBack],
            [Self.event(Self.quote, date: "2026-12-11", phrase: "w piątek")])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
    }

    /// A day of an earlier mention of the matter is not carried to the card that asks.
    @Test func anEarlierMentionsSuggestionIsNotTaken() throws {
        let first = "Zrobię przegląd za tydzień w piontek"
        let again = "przegląd zrobię ja"
        let task = { (quote: String, more: [String: Any]) in
            Fixture.action("task", "jira", quote, title: "Przegląd", ["assignee": "Marta"].merging(more) { $1 })
        }
        let outcome = try Self.detect(
            [Self.promise, first + ".", "Tak, " + again + ".", Self.takenBack],
            [task(first, ["due": "2026-12-18", "date_phrase": "za tydzień w piontek"]), task(again, [:])])
        #expect(outcome.actions.count == 1)
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.withdrawalReported && card.content.flags.unconfirmedDate)
        #expect(card.due == .empty)
    }

    @Test(arguments: [
        "Nie w piątek, tylko w sobotę", "Zamiast piątku bierzemy sobotę", "Przesuwam to z piątku na sobotę",
        "Piątek odpada", "W piątek jednak nie dam rady", "Let's do Saturday instead of Friday", "Not on Friday",
        "Friday doesn't work", "Friday's off", "We moved it from Friday to Saturday", "Rather than Friday, Saturday",
    ])
    func aDayIsPutAside(_ sentence: String) {
        #expect(ActionDateResolver(meetingDay: ActionTestFixtures.day(2026, 12, 9)).replaces(Self.friday, in: sentence))
    }

    @Test(arguments: [
        "W piątek o ósmej", "Nie, w piątek", "No, Friday works", "Czyli nie w czwartek, tylko w piątek",
        "Let's do Friday instead of Thursday", "W piątek nie później niż o dziesiątej", "A week from Friday",
        "Nie w sobotę", "W piątek, nie ma sprawy", "Leokadia mówiła, że piątek ma cały wolny",
    ])
    func aDayStands(_ sentence: String) {
        #expect(
            !ActionDateResolver(meetingDay: ActionTestFixtures.day(2026, 12, 9)).replaces(Self.friday, in: sentence))
    }
}
