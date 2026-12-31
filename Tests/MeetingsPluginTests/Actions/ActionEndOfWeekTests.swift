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

    // MARK: Another day in the next sentence

    /// The same speaker names another day right after the words: neither day is taken, the card asks.
    static let anotherDayNext: [String] = [
        "Przygotuję raport do końca tygodnia. Mam na myśli niedzielę.",
        "Przygotuję raport do końca tygodnia. Czyli w czwartek.",
        "Przygotuję raport do końca tygodnia. A dokładnie jutro.",
        "Przygotuję raport do końca tygodnia. Właściwie w poniedziałek.",
        "Przygotuję raport do końca przyszłego tygodnia. Najlepiej we wtorek.",
        "Przygotuję raport do końca tygodnia. Chodzi mi o sobotę.",
        "Przygotuję raport do końca tygodnia? Tak, na dwunastego grudnia.",
        "I'll prepare the report by the end of the week. I mean Sunday.",
        "I'll prepare the report by the end of the week. Monday, actually.",
        "I'll prepare the report by the end of the week. Make that Thursday.",
        "I'll prepare the report by the end of next week. Well, on Tuesday.",
        "I'll prepare the report by the end of the week. Sunday, to be exact.",
        "I'll prepare the report by the end of the week! Tomorrow if I can.",
        "I'll prepare the report by the end of the week. Or rather on December 12th.",
    ]

    /// Nothing else was named right after the words: the Friday stays suggested.
    static let noOtherDayNext: [Row] = [
        Row("Przygotuję raport do końca tygodnia.", 11),
        Row("Przygotuję raport do końca tygodnia. Marta to sprawdzi.", 11),
        Row("Przygotuję raport do końca tygodnia. Mam na myśli ten duży.", 11),
        Row("Przygotuję raport do końca tygodnia. Będzie na dwie strony.", 11),
        Row("Przygotuję raport do końca tygodnia. Dziękuję za cierpliwość. Widzimy się w poniedziałek.", 11),
        Row("W poniedziałek o tym mówiliśmy. Przygotuję raport do końca tygodnia.", 11),
        Row("Przygotuję raport do końca przyszłego tygodnia. To tyle ode mnie.", 18),
        Row("I'll prepare the report by the end of the week.", 11),
        Row("I'll prepare the report by the end of the week. Mia will check it.", 11),
        Row("I'll prepare the report by the end of the week. I mean the long one.", 11),
        Row("I'll prepare the report by the end of the week. It will be two pages.", 11),
        Row("I'll prepare the report by the end of the week. Thanks for waiting. See you on Monday.", 11),
        Row("We talked about it on Monday. I'll prepare the report by the end of the week.", 11),
        Row("I'll prepare the report by the end of next week. That is all from me.", 18),
    ]

    /// One task of Marta's: its quote is the sentence with the words, its `due` what the writer gave.
    private func weekTask(_ line: String, due: String?, more: [(Int64?, String)] = []) throws -> DetectedAction {
        let sentence =
            line.split(whereSeparator: { ".?!".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.contains("tygodnia") || $0.contains("week") } ?? line
        let isNext = line.contains("przyszłego") || line.contains("next week")
        let phrase =
            line.contains("tygodnia")
            ? (isNext ? "do końca przyszłego tygodnia" : "do końca tygodnia")
            : (isNext ? "by the end of next week" : "by the end of the week")
        var given: [String: Any] = ["date_phrase": phrase, "assignee": "ja"]
        if let due { given["due"] = due }
        let card = Fixture.action("task", "jira", sentence, title: "Raport", given)
        let lines = [(Fixture.marta, line)] + more
        return try #require(try Fixture.pipeline(lines).detect([Fixture.answer([card])]).actions.first)
    }

    @Test(arguments: anotherDayNext)
    func anotherDayInTheNextSentenceAsks(_ line: String) throws {
        // Whatever day the writer gives: none, the Friday or the Sunday of that week.
        for given in [nil, "2026-12-11", "2026-12-13"] {
            let action = try weekTask(line, due: given)
            #expect(action.content.flags.unconfirmedDate, "\(given ?? "no day")")
            #expect(action.content.readiness == .needsYou, "\(given ?? "no day")")
            // As with two days in one sentence: the writer's day, if any, is only offered under the question.
            #expect(due(action) == given.map { day(Int($0.suffix(2)) ?? 0) }, "\(given ?? "no day")")
            #expect(action.content.flags.suggestedDate == (given != nil), "\(given ?? "no day")")
        }
    }

    /// The card of the next sentence is the card of one sentence that names both days.
    @Test func theNextSentenceAsksAsOneSentenceDoes() throws {
        for given in [nil, "2026-12-11", "2026-12-13"] {
            let one = try weekTask("Przygotuję raport do końca tygodnia, a właściwie do czwartku.", due: given)
            let two = try weekTask("Przygotuję raport do końca tygodnia. A właściwie do czwartku.", due: given)
            #expect(two.due == one.due, "\(given ?? "no day")")
            #expect(two.content.flags == one.content.flags, "\(given ?? "no day")")
            #expect(two.content.readiness == one.content.readiness, "\(given ?? "no day")")
        }
    }

    @Test(arguments: noOtherDayNext)
    func withoutAnotherDayTheFridayStays(_ row: Row) throws {
        // The writer's Sunday of that week is the same answer as its Friday.
        for given in [nil, "2026-12-\(row.friday + 2)"] {
            let action = try weekTask(row.phrase, due: given)
            #expect(due(action) == day(row.friday), "\(given ?? "no day")")
            #expect(action.content.flags.suggestedDate, "\(given ?? "no day")")
            #expect(action.content.readiness == .ready, "\(given ?? "no day")")
        }
    }

    /// Only the speaker's own words of that utterance are read.
    @Test func aDayNamedByAnotherOrLaterChangesNothing() throws {
        for (line, more) in [
            ("Przygotuję raport do końca tygodnia.", (Fixture.tomek, "W niedzielę mi pasuje.")),
            ("I'll prepare the report by the end of the week.", (Fixture.tomek, "Sunday works for me.")),
            ("I'll prepare the report by the end of the week.", (Fixture.marta, "Sunday was long.")),
        ] {
            let action = try weekTask(line, due: nil, more: [more])
            #expect(due(action) == day(11), "\(more.1)")
            #expect(action.content.readiness == .ready, "\(more.1)")
        }
    }

    /// A Friday that was said is no suggestion, so the next sentence takes nothing from it.
    @Test func aFridayThatWasSaidStays() throws {
        for (line, phrase) in [
            ("Przygotuję raport do piątku, do końca tygodnia. W sobotę mam wolne.", "do piątku, do końca tygodnia"),
            (
                "I'll prepare the report by Friday, the end of the week. Sunday I'm off.",
                "by Friday, the end of the week"
            ),
        ] {
            let card = Fixture.action(
                "task", "jira", String(line.prefix { $0 != "." }), title: "Raport",
                ["date_phrase": phrase, "assignee": "ja"])
            let action = try #require(
                try Fixture.pipeline([(Fixture.marta, line)]).detect([Fixture.answer([card])]).actions.first)
            #expect(due(action) == day(11), "\(line)")
            #expect(action.content.readiness == .ready, "\(line)")
        }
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
