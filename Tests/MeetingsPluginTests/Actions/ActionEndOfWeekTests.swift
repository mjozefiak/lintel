import LintelKit
import Testing

@testable import MeetingsPlugin

/// "Do końca (przyszłego) tygodnia" gives the Friday, marked as Lintel's suggestion (an assumption of 2026-12-23, spec
/// "Detection guard", rule 6). Meetings are on Wednesday 2026-12-09 unless a test says otherwise; no name is real.
struct ActionEndOfWeekTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var phrase: String
        var friday: Int
        var testDescription: String { phrase }

        init(_ phrase: String, _ friday: Int) {
            self.phrase = phrase
            self.friday = friday
        }
    }

    private typealias Fixture = PipelineFixtures

    private func day(_ day: Int) -> ActionDay { ActionTestFixtures.day(2026, 12, day) }

    private func end(_ phrase: String, on meetingDay: Int = 9) -> (friday: ActionDay, isSuggestion: Bool)? {
        ActionDateResolver(meetingDay: day(meetingDay)).endOfWeek(phrase)
    }

    static let suggested: [Row] = [
        Row("do końca tygodnia", 11), Row("do końca tego tygodnia", 11), Row("przed końcem tygodnia", 11),
        Row("by the end of the week", 11), Row("end of this week", 11), Row("by end of week", 11),
        Row("do końca przyszłego tygodnia", 18), Row("do końca następnego tygodnia", 18),
        Row("by the end of next week", 18), Row("end of the following week", 18),
    ]

    @Test(arguments: suggested)
    func theFridayIsSuggested(_ row: Row) throws {
        let end = try #require(end(row.phrase))
        #expect(end.friday == day(row.friday))
        #expect(end.isSuggestion)
    }

    static let nothing: [String] = [
        "pod koniec tygodnia", "po końcu tygodnia", "od końca przyszłego tygodnia",
        "towards the end of the week", "after the end of next week", "do końca tygodnia po świętach",
        "end of the week after next", "do czwartku, do końca tygodnia", "do końca tygodnia albo w poniedziałek",
        "nie do końca tygodnia", "do trzydziestego lutego, czyli do końca tygodnia",
        "do końca tygodnia, do końca przyszłego tygodnia", "do końca miesiąca", "do piątku", "w weekend",
    ]

    @Test(arguments: nothing)
    func nothingIsSuggestedBesideOtherWords(_ phrase: String) {
        #expect(end(phrase) == nil)
    }

    /// The Friday the phrase names as well was said, so it is no suggestion.
    @Test func aFridayThatWasSaidIsNoSuggestion() throws {
        for phrase in [
            "do jedenastego grudnia, czyli do końca tego tygodnia", "do piątku, do końca tygodnia",
        ] {
            let end = try #require(end(phrase), "\(phrase)")
            #expect(end.friday == day(11) && !end.isSuggestion, "\(phrase)")
        }
        let next = try #require(end("do osiemnastego grudnia, czyli do końca przyszłego tygodnia"))
        #expect(next.friday == day(18) && !next.isSuggestion)
        // Another Friday than the one said is two days.
        #expect(end("do siedemnastego grudnia, czyli do końca przyszłego tygodnia") == nil)
    }

    @Test func theDayOfTheMeetingMovesTheFriday() throws {
        // On a Friday it is that day, on a Sunday next week's Friday is five days on.
        #expect(try #require(end("do końca tygodnia", on: 11)).friday == day(11))
        #expect(try #require(end("do końca przyszłego tygodnia", on: 13)).friday == day(18))
        // "This week" said on a weekend has no Friday left.
        #expect(end("do końca tygodnia", on: 12) == nil)
        #expect(end("do końca tygodnia", on: 13) == nil)
    }

    // MARK: On the card

    private func task(_ line: String, phrase: String, more: [(Int64?, String)] = []) throws -> [DetectedAction] {
        let lines = [(Fixture.marta, line)] + more
        let cards = lines.map { said in
            Fixture.action(
                "task", "jira", String(said.1.dropLast()), title: "Raport",
                ["date_phrase": said.1 == line ? phrase : Self.phrase(in: said.1), "assignee": "ja"])
        }
        return try Fixture.pipeline(lines).detect([Fixture.answer(cards)]).actions
    }

    /// The date phrase of a later line of these tests: what stands after "raport".
    private static func phrase(in line: String) -> String {
        line.split(separator: " ").drop { $0 != "raport" }.dropFirst().joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters)
    }

    private func due(_ action: DetectedAction) -> ActionDay? {
        guard case .date(.day(let year, let month, let day))? = action.due else { return nil }
        return ActionDay(year: year, month: month, day: day)
    }

    @Test func theCardCarriesTheSuggestion() throws {
        for (line, phrase, friday) in [
            ("Przygotuję raport do końca tygodnia.", "do końca tygodnia", 11),
            ("I'll prepare the report by the end of next week.", "by the end of next week", 18),
        ] {
            let action = try #require(try task(line, phrase: phrase).first)
            #expect(due(action) == day(friday), "\(line)")
            #expect(action.content.flags.suggestedDate && !action.content.flags.ambiguousDate, "\(line)")
            #expect(action.content.readiness == .ready, "\(line)")
        }
        let said = try #require(
            try task("Przygotuję raport do piątku, do końca tygodnia.", phrase: "do piątku, do końca tygodnia").first)
        #expect(due(said) == day(11))
        #expect(!said.content.flags.suggestedDate)
    }

    /// A day in the same sentence, outside the phrase, takes the suggestion away.
    @Test func noSuggestionStandsBesideAnotherDay() throws {
        let action = try #require(
            try task(
                "Przygotuję raport do końca tygodnia, a właściwie do czwartku.", phrase: "do końca tygodnia"
            ).first)
        #expect(due(action) == nil)
        #expect(action.content.flags.ambiguousDate && !action.content.flags.suggestedDate)
    }

    @Test func aLaterMentionKeepsOrDropsTheMarkWithTheDay() throws {
        let first = "Przygotuję raport do końca tygodnia."
        // A repeat without a day keeps the suggestion and its mark.
        let kept = try task(first, phrase: "do końca tygodnia", more: [(Fixture.marta, "Tak, przygotuję raport.")])
        #expect(kept.map(due) == [day(11)])
        #expect(kept.first?.content.flags.suggestedDate == true)
        // A day said later is what was said.
        let replaced = try task(
            first, phrase: "do końca tygodnia", more: [(Fixture.marta, "Przygotuję raport w czwartek.")])
        #expect(replaced.map(due) == [day(10)])
        #expect(replaced.first?.content.flags.suggestedDate == false)
        // A day said before is not replaced by a suggested one: the user picks.
        let open = try task(
            "Przygotuję raport w czwartek.", phrase: "w czwartek", more: [(Fixture.marta, first)])
        #expect(open.map(due) == [nil])
        #expect(open.first?.content.flags.suggestedDate == false)
    }
}
