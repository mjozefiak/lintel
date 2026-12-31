import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// One title, two matters (decision of 2026-12-28). Every case goes the whole way and reads what the user
/// sees on the cards: how many there are, whom and when each is for, and whether it is ready or asks whether it still
/// holds. Every sentence is made up.
struct ActionMattersTests {
    private typealias Fixture = PipelineFixtures

    // MARK: The meeting

    static let speakers: [MeetingDocument.Speaker] = ["Marta", "Tomek", "Ola", "Kuba", "Tom", "Anna", "Kate"]
        .enumerated().map { index, name in
            .init(id: Int64(index + 1), label: name, isSelf: index == 0, channel: index == 0 ? .mic : .system)
        }

    struct Card: Equatable, CustomStringConvertible {
        var people: Set<String>
        /// The day, or the day with its hours.
        var when: String = ""
        var isReady: Bool
        /// It asks whether it still holds.
        var asks: Bool

        var description: String {
            "\(people.sorted()) \(when) \(isReady ? "ready" : "needs you")\(asks ? ", still holds?" : "")"
        }

        static func ready(_ people: Set<String>, _ when: String = "") -> Card {
            Card(people: people, when: when, isReady: true, asks: false)
        }

        static func asking(_ people: Set<String>, _ when: String = "") -> Card {
            Card(people: people, when: when, isReady: false, asks: true)
        }
    }

    /// One line, said by Marta, and the action the writer makes of it. A line without one is only said.
    struct Line: Sendable {
        var text: String
        var type: String?
        var title = ""
        var people: [String] = []
        var date: String?
        var phrase: String?
        var time: String?
        /// The words that give the hour; without them the card gets none.
        var hourPhrase: String?
        /// The writer's quote; without one it is the whole line.
        var quote: String?

        static func said(_ text: String) -> Line { Line(text: text) }

        static func mail(_ text: String, _ people: [String], title: String = "Oferta") -> Line {
            Line(text: text, type: "mail", title: title, people: people)
        }

        static func demo(
            _ text: String, _ people: [String], day: (String, String)? = nil, hour: String? = nil
        ) -> Line {
            Line(
                text: text, type: "event", title: "Demo", people: people, date: day?.0, phrase: day?.1, time: hour)
        }

        static func task(
            _ text: String, _ people: [String], title: String = "Eksport", day: (String, String)? = nil
        ) -> Line {
            Line(text: text, type: "task", title: title, people: people, date: day?.0, phrase: day?.1)
        }

        var action: [String: Any]? {
            guard let type else { return nil }
            var more: [String: Any] = [:]
            if type == "event" {
                more["participants"] = people
                more["date"] = date
                more["time"] = time
                more["time_phrase"] = hourPhrase
                more["duration_min"] = 30
            } else if type == "task" {
                more["assignee"] = people.first
                more["due"] = date
            } else {
                more["to"] = people
            }
            more["date_phrase"] = phrase
            let quote = quote ?? String(text.dropLast())
            return Fixture.action(type, type == "task" ? "jira" : "google", quote, title: title, more)
        }
    }

    static func cards(_ lines: [Line], withdrawals: [[String: Any]] = []) throws -> [Card] {
        try detected(lines, withdrawals: withdrawals).map(card)
    }

    /// Whom each card names under its question whether these are two things; empty where it does not ask that.
    static func warned(_ lines: [Line]) throws -> [[String]] {
        try detected(lines).map { $0.content.flags.mergedPeople ?? [] }
    }

    private static func detected(_ lines: [Line], withdrawals: [[String: Any]] = []) throws -> [DetectedAction] {
        let document = Fixture.document(lines.map { (Fixture.marta, $0.text) }, speakers: speakers)
        let outcome = try Fixture.pipeline(document).detect([
            Fixture.answer(lines.compactMap(\.action), withdrawals: withdrawals)
        ])
        return outcome.actions
    }

    private static func card(_ action: DetectedAction) -> Card {
        let kind = action.content.kind
        let field = kind == .event ? "guests" : kind == .task ? "assignee" : "to"
        let value = action.value(kind == .event ? "when" : "due")
        return Card(
            people: Set(action.names(field)), when: value.map { $0 == .empty ? "" : "\($0)" } ?? "",
            isReady: action.content.readiness == .ready && !action.content.flags.asksAboutMergedPeople,
            asks: action.content.flags.withdrawalReported)
    }

    /// Whom each line with an action names.
    private static func people(_ lines: [Line]) -> [Set<String>] {
        lines.filter { $0.type != nil }.map { Set($0.people) }
    }

    private func check(_ lines: [Line], _ expected: [Card], withdrawals: [[String: Any]] = []) throws {
        let found = try Self.cards(lines, withdrawals: withdrawals)
        #expect(found.map(\.people) == expected.map(\.people), "\(lines.map(\.text)): \(found)")
        #expect(found.map(\.isReady) == expected.map(\.isReady), "\(lines.map(\.text)): \(found)")
        #expect(found.map(\.asks) == expected.map(\.asks), "\(lines.map(\.text)): \(found)")
    }

    // MARK: 1. Two matters

    private static let friday = ("2026-12-11", "w piątek")
    private static let monday = ("2026-12-14", "w poniedziałek")
    private static let enFriday = ("2026-12-11", "on Friday")
    private static let enMonday = ("2026-12-14", "on Monday")

    static let second: [[Line]] = [
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Osobno wyślę ofertę Oli.", ["Ola"])],
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę Oli drugą ofertę.", ["Ola"])],
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę też ofertę Oli.", ["Ola"])],
        [.mail("I will send the offer to Tom.", ["Tom"]), .mail("I will also send the offer to Anna.", ["Anna"])],
        [
            .mail("I will send the offer to Tom.", ["Tom"], title: "Offer"),
            .mail("I will send another offer to Anna.", ["Anna"], title: "Offer"),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek o 10.", ["Tomek"], day: friday, hour: "10:00"),
            .demo("Umówię drugie demo z Olą w poniedziałek o 12.", ["Ola"], day: monday, hour: "12:00"),
        ],
        [
            .demo("I will set up a demo with Tom on Friday at 10.", ["Tom"], day: enFriday, hour: "10:00"),
            .demo("Separately I will set up a demo with Anna on Monday.", ["Anna"], day: enMonday),
        ],
        [.task("Przypiszę eksport Tomkowi.", ["Tomek"]), .task("Osobno przypiszę eksport Oli.", ["Ola"])],
        [
            .task("I will assign the export to Tom.", ["Tom"], title: "Export"),
            .task("I will assign one more export to Anna.", ["Anna"], title: "Export"),
        ],
    ]

    @Test(arguments: second) func aSecondThingIsACardOfItsOwn(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.map(\.people) == lines.map { Set($0.people) }, "\(found)")
        #expect(found.allSatisfy { $0.asks }, "\(found)")
    }

    // MARK: 2. A correction

    static let corrections: [[Line]] = [
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Jednak wyślę ofertę Oli.", ["Ola"])],
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Ofertę wyślę nie Tomkowi, tylko Oli.", ["Ola"])],
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Zamiast Tomka, wyślę ofertę Oli.", ["Ola"])],
        [.mail("I will send the offer to Tom.", ["Tom"]), .mail("Actually I will send the offer to Anna.", ["Anna"])],
        [.mail("I will send the offer to Tom.", ["Tom"]), .mail("No, I will send the offer to Anna.", ["Anna"])],
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Przełóżmy to, umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .said("Jednak nie."),
            .demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek o 10.", ["Tomek"], day: friday, hour: "10:00"),
            .demo("Umówię demo z Tomkiem w piątek nie o 10, tylko o 12.", ["Tomek"], day: friday, hour: "12:00"),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("Let's move it, I will set up a demo with Tom on Monday.", ["Tom"], day: enMonday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday at 10.", ["Tom"], day: enFriday, hour: "10:00"),
            .demo(
                "I will set up a demo with Tom on Friday, not at 10 but at 12.", ["Tom"], day: enFriday, hour: "12:00"),
        ],
        [
            .task("Przypiszę eksport Tomkowi.", ["Tomek"]),
            .task("Jednak przypiszę eksport Oli.", ["Ola"]),
        ],
        [
            .task("I will assign the export to Tom.", ["Tom"]),
            .task("I will assign the export to Anna instead.", ["Anna"]),
        ],
    ]

    @Test(arguments: corrections) func aCorrectionKeepsOneCardWithTheLaterValue(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.count == 1, "\(lines.map(\.text)): \(found)")
        // Where the mentions name other people, the field has who is in every one, here nobody, and the card
        // names them all (decision of 2026-12-29).
        let first = Set(lines.first?.people ?? [])
        let last = Set(lines.last?.people ?? [])
        #expect(found.first?.people == (first == last ? last : []), "\(found)")
        // It asks where the mentions say other people, another day or another hour.
        let acting = lines.filter { $0.type != nil }
        let isChanged =
            Set(acting.map { Set($0.people) }.filter { !$0.isEmpty }).count > 1
            || Set(acting.compactMap(\.date)).count > 1
            || Set(acting.compactMap(\.time)).count > 1
        #expect(found.first?.asks == isChanged, "\(found)")
    }

    /// What was put aside and not replaced does not stay on a ready card.
    @Test(
        arguments: [
            [
                Line.demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
                .demo("Piątek odpada, umówię demo z Tomkiem.", ["Tomek"]),
            ],
            [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Ofertę wyślę, ale nie Tomkowi.", []),
            ],
            [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Ofertę wyślę, ale nie Tomkowi.", ["Tomek"]),
            ],
            [
                .mail("I will send the offer to Tom.", ["Tom"]),
                .mail("I will send the offer, but not to Tom.", []),
            ],
        ])
    func aValuePutAsideLeavesNoReadyCard(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.allSatisfy { !$0.isReady }, "\(lines.map(\.text)): \(found)")
    }

    /// Of two matters the one that is taken back goes, and leaves nothing on the other.
    @Test func ofTwoMattersTheOneTakenBackGoes() throws {
        try check(
            [
                .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: Self.friday),
                .demo("Umówię też drugie demo z Olą w poniedziałek.", ["Ola"], day: Self.monday),
                .said("Nie umówię demo z Tomkiem."),
            ],
            [.asking(["Ola"])],
            withdrawals: [Fixture.withdrawal("event", "Demo", "Nie umówię demo z Tomkiem")])
    }

    @Test func ofTwoMattersTheOneTakenBackGoesInEnglishToo() throws {
        try check(
            [
                .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: Self.enFriday),
                .demo("Separately I will set up a demo with Anna on Monday.", ["Anna"], day: Self.enMonday),
                .said("I will not set up a demo with Tom."),
            ],
            [.asking(["Anna"])],
            withdrawals: [Fixture.withdrawal("event", "Demo", "I will not set up a demo with Tom")])
    }

    /// A promise taken back and made again for another day is one card: the day taken back is no second
    /// matter. It asks because of the withdrawal, so the second question about that can still free it.
    @Test(
        arguments: [
            (
                [
                    Line.demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
                    .said("Nie umówię demo z Tomkiem."),
                    .demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday),
                ], "Nie umówię demo z Tomkiem"
            ),
            (
                [
                    .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
                    .said("I will not set up a demo with Tom."),
                    .demo("I will set up a demo with Tom on Monday.", ["Tom"], day: enMonday),
                ], "I will not set up a demo with Tom"
            ),
        ])
    func aDayTakenBackIsNoSecondMatter(_ lines: [Line], _ quote: String) throws {
        let withdrawals = [Fixture.withdrawal("event", "Demo", quote)]
        let found = try Self.cards(lines, withdrawals: withdrawals)
        #expect(found.map(\.people) == [Set(lines[0].people)], "\(found)")
        let document = Fixture.document(lines.map { (Fixture.marta, $0.text) }, speakers: Self.speakers)
        let meeting = try #require(
            try Fixture.pipeline(document).withdrawalMeeting([
                Fixture.answer(lines.compactMap(\.action), withdrawals: withdrawals)
            ]))
        #expect(meeting.cards.map(\.asks) == [Set(lines.compactMap(\.date)).count < 2], "\(found)")
    }

    // MARK: 3. Nobody can say

    static let unknown: [[Line]] = [
        // Two people and two days, two people and one day, one person and two days.
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Umówię demo z Olą w poniedziałek.", ["Ola"], day: monday),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: friday),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Anna on Monday.", ["Anna"], day: enMonday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Anna on Friday.", ["Anna"], day: enFriday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Tom on Monday.", ["Tom"], day: enMonday),
        ],
        // Mails to different people.
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę Oli.", ["Ola"])],
        [.mail("I will send the offer to Tom.", ["Tom"]), .mail("I will send the offer to Anna.", ["Anna"])],
        // Two names of one title, without a word of a second thing.
        [
            .task("Wyślę ofertę w piątek.", [], title: "Dokumenty", day: friday),
            .task("Propozycję wyślę w poniedziałek.", [], title: "Dokumenty", day: monday),
        ],
        // Three.
        [
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę Oli.", ["Ola"]),
            .mail("Wyślę ofertę Kubie.", ["Kuba"]),
        ],
        [
            .task("I will assign the export to Tom.", ["Tom"]), .task("I will assign the export to Anna.", ["Anna"]),
            .task("I will assign the export to Kate.", ["Kate"]),
        ],
        // A correction and a second thing at once.
        [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Jednak wyślę też ofertę Oli.", ["Ola"])],
        [
            .mail("I will send the offer to Tom.", ["Tom"]),
            .mail("Actually I will also send the offer to Anna.", ["Anna"]),
        ],
        // "Also" beside a person says who comes, not that it is one more thing.
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Umówię demo z Olą też w piątek.", ["Ola"], day: friday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Anna too.", ["Anna"]),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Anna also on Friday.", ["Anna"], day: enFriday),
        ],
        // "Too" that is not at the end of its clause.
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("It is too late, I will set up a demo with Anna.", ["Anna"]),
        ],
        // "Only" about something else, and "jednak" of a longer sentence about another thing, correct nothing.
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Tylko pamiętajcie, umówię demo z Olą w poniedziałek.", ["Ola"], day: monday),
        ],
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .said("Ankietę jednak wyśle dział obsługi, nie ja."),
            .demo("Umówię demo z Olą w poniedziałek.", ["Ola"], day: monday),
        ],
        // "No" that is a Polish filler.
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("No, umówię demo z Olą w poniedziałek.", ["Ola"], day: monday),
        ],
        // A word that counts a day or an hour speaks of a change.
        [
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
            .demo("Umówię demo z Olą w kolejny poniedziałek.", ["Ola"], day: monday),
        ],
        [
            .demo("I will set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
            .demo("I will set up a demo with Anna another day.", ["Anna"]),
        ],
    ]

    @Test(arguments: unknown) func whenNobodyCanSayEveryCardAsks(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.map(\.people) == Self.people(lines), "\(lines.map(\.text)): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(lines.map(\.text)): \(found)")
    }

    /// The rule leaves no word for these: "aha" and "ten ticket" may as well name two matters shown
    /// on a screen. Change the expectation here if the owner decides otherwise.
    @Test(
        "cicha zmiana",
        arguments: [
            [
                Line.demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday),
                .said("W poniedziałek mnie nie ma."),
                .demo("Aha, to umówię je w piątek.", [], day: friday),
            ],
            [
                .task("Założę ticket na eksport do piątku.", [], day: ("2026-12-11", "do piątku")),
                .said("W piątek jest wydanie."),
                .task("To założę ten ticket na eksport do wtorku.", [], day: ("2026-12-15", "do wtorku")),
            ],
            [
                .task("Ticket na eksport dam Tomkowi.", ["Tomek"]),
                .task("Aha, no to ticket na eksport dam Oli.", ["Ola"]),
            ],
        ])
    func aSilentChangeIsTwoCardsThatAsk(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.count == 2, "\(lines.map(\.text)): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(lines.map(\.text)): \(found)")
    }

    /// Answering one card says nothing of the other: each carries the question itself, and nothing that asks about two
    /// at once.
    @Test func eachCardAsksForItself() throws {
        let lines: [Line] = [
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę Oli.", ["Ola"]),
        ]
        let found = try Self.cards(lines)
        #expect(found == [.asking(["Tomek"]), .asking(["Ola"])])
    }

    /// "Still Holds" makes such a card ready: nothing else is noted as asked beside the question.
    @Test func theAnswerOfTheUserIsAllSuchACardWaitsFor() throws {
        let document = Fixture.document(
            [(Fixture.marta, "Wyślę ofertę Tomkowi."), (Fixture.marta, "Wyślę ofertę Oli.")], speakers: Self.speakers)
        let outcome = try Fixture.pipeline(document).detect([
            Fixture.answer([
                Line.mail("Wyślę ofertę Tomkowi.", ["Tomek"]).action ?? [:],
                Line.mail("Wyślę ofertę Oli.", ["Ola"]).action ?? [:],
            ])
        ])
        #expect(outcome.actions.map(\.content.flags.withdrawalReported) == [true, true])
        #expect(outcome.actions.map(\.content.flags.asksBesides) == [false, false])
    }

    /// The second question about a taken back promise is never about a card that asks for this reason as well.
    @Test(arguments: [("Wyślę ofertę Oli.", false), ("Osobno wyślę ofertę Oli.", false)])
    func noSecondQuestionTakesTheQuestionOff(_ second: String, _ isAsked: Bool) throws {
        let lines: [Line] = [
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail(second, ["Ola"]), .said("Może dział obsługi?"),
        ]
        let document = Fixture.document(lines.map { (Fixture.marta, $0.text) }, speakers: Self.speakers)
        let meeting = try #require(
            try Fixture.pipeline(document).withdrawalMeeting([
                Fixture.answer(
                    lines.compactMap(\.action),
                    withdrawals: [Fixture.withdrawal("mail", "Oferta", "Może dział obsługi")])
            ]))
        #expect(meeting.cards.map(\.asks) == [isAsked, isAsked])
    }

    // MARK: A shortened list

    static let shortened: [[Line]] = [
        [.mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]), .mail("Wyślę ofertę Tomkowi.", ["Tomek"])],
        [
            .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
            .mail("Wyślę ofertę Tomkowi, zrobię to sam.", ["Tomek"]),
        ],
        [
            .mail("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
            .mail("I will send the offer to Tom, I can do it alone.", ["Tom"]),
        ],
    ]

    /// The same words proposed twice make one card with who is on both lists; a shorter list said on its own is
    /// another card (decision of 2026-12-29).
    @Test(
        arguments: zip(
            shortened,
            [[["Tomek"]], [["Ola", "Tomek"], ["Tomek"]], [["Anna", "Tom"], ["Tom"]]] as [[[String]]]))
    func aShortenedListTakesNobodyAlong(_ lines: [Line], _ people: [[String]]) throws {
        let found = try Self.cards(lines)
        #expect(found.map(\.people) == people.map(Set.init), "\(lines.map(\.text)): \(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(lines.map(\.text)): \(found)")
        // One card of the same words asks whether these are two things; two cards ask whether they still hold.
        #expect(found.allSatisfy { $0.asks == (found.count > 1) }, "\(lines.map(\.text)): \(found)")
    }

    /// "Samemu Tomkowi" after a mail to both: one more mail, or a correction.
    @Test(
        arguments: [
            [
                Line.mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę samemu Tomkowi.", ["Tomek"]),
            ],
            [
                .mail("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                .mail("I will send the offer to Tom alone.", ["Tom"]),
            ],
        ])
    func oneOfAListAloneAsks(_ lines: [Line]) throws {
        let found = try Self.cards(lines)
        #expect(found.map(\.people) == lines.map { Set($0.people) }, "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    // MARK: 4. Nothing is taken over from another matter

    @Test func aMatterTakesNoDayOfAnother() throws {
        let found = try Self.cards([
            .demo("Umówię demo z Tomkiem w piątek o 10.", ["Tomek"], day: Self.friday, hour: "10:00"),
            .demo("Umówię drugie demo z Olą.", ["Ola"]),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Ola"]])
        #expect(found.last?.when == "" && found.last?.isReady == false, "\(found)")
    }

    @Test func aMatterTakesNoDayOfAnotherInEnglishToo() throws {
        let found = try Self.cards([
            .demo("I will set up a demo with Tom on Friday at 10.", ["Tom"], day: Self.enFriday, hour: "10:00"),
            .demo("Separately I will set up a demo with Anna.", ["Anna"]),
        ])
        #expect(found.map(\.people) == [["Tom"], ["Anna"]])
        #expect(found.last?.when == "" && found.last?.isReady == false, "\(found)")
    }

    // MARK: 5. Nothing goes without a trace

    /// A mention that names nobody and no day belongs to the one matter there is.
    @Test func aBareMentionOfTheOneMatterFillsIt() throws {
        try check(
            [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Ofertę wyślę z cennikiem.", [])],
            [.ready(["Tomek"])])
        try check(
            [.mail("Ofertę wyślę z cennikiem.", [])] + [.mail("Wyślę ofertę Tomkowi.", ["Tomek"])],
            [
                .ready(["Tomek"])
            ])
    }

    /// Between two it may be either: it goes to the one before it, which asks.
    @Test func aBareMentionBetweenTwoMattersAsks() throws {
        for (place, lines) in [
            [
                Line.mail("Ofertę wyślę z cennikiem.", []), .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Wyślę też ofertę Oli.", ["Ola"]),
            ],
            [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Ofertę wyślę z cennikiem.", []),
                .mail("Wyślę też ofertę Oli.", ["Ola"]),
            ],
            [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę też ofertę Oli.", ["Ola"]),
                .mail("Ofertę wyślę z cennikiem.", []),
            ],
        ].enumerated() {
            let found = try Self.cards(lines)
            #expect(found.map(\.people) == [["Tomek"], ["Ola"]], "\(place): \(found)")
            #expect(found.map(\.asks) == [true, true], "\(place): \(found)")
        }
    }

    @Test(arguments: 0...2) func anEnglishBareMentionIsNeverLost(_ place: Int) throws {
        var lines: [Line] = [
            .mail("I will send the offer to Tom.", ["Tom"], title: "Offer"),
            .mail("I will also send the offer to Anna.", ["Anna"], title: "Offer"),
        ]
        lines.insert(.mail("I will send the offer with the price list.", [], title: "Offer"), at: place)
        let found = try Self.cards(lines)
        #expect(found.map(\.people) == [["Tom"], ["Anna"]], "\(found)")
        #expect(found.map(\.asks) == [true, true], "\(found)")
    }

    // MARK: Random meetings

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return state >> 17
        }
    }

    /// Matters of one title, each with its person and some with a day, some said again: as many cards as matters, each
    /// person on one, and a card is ready only where the words say it is a second thing.
    @Test func thereAreAsManyCardsAsMatters() throws {
        let people = [("Tomek", "Tomkiem"), ("Ola", "Olą"), ("Kuba", "Kubą")]
        let days: [(String, String)?] = [nil, Self.friday, Self.monday]
        var random = Generator(state: 2812)
        for round in 0..<300 {
            let count = Int.random(in: 1...3, using: &random)
            let isSaid = Bool.random(using: &random)
            var lines: [Line] = []
            var matters: [Line] = []
            for (index, person) in people.shuffled(using: &random).prefix(count).enumerated() {
                let day = days.randomElement(using: &random) ?? nil
                let start = index > 0 && isSaid ? "Osobno umówię demo" : "Umówię demo"
                let line = Line.demo(
                    "\(start) z \(person.1)\(day.map { " \($0.1)" } ?? "").", [person.0], day: day)
                lines.append(line)
                matters.append(line)
                if Bool.random(using: &random) { lines.append(line) }
            }
            let found = try Self.cards(lines)
            #expect(found.map(\.people) == matters.map { Set($0.people) }, "\(round): \(lines.map(\.text)) \(found)")
            if count > 1 {
                #expect(found.allSatisfy { $0.asks == !isSaid }, "\(round): \(lines.map(\.text)) \(found)")
            }
        }
    }
}
