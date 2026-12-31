import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The findings of the review of PR #418, each with its own sentences and with the ordinary case beside it that must
/// not change. The meeting is the one of `PipelineFixtures`: Wednesday 2026-12-09, Marta is the user.
@Suite(.ownThread) struct ActionsReviewTests {
    private typealias Fixture = PipelineFixtures
    private let marta = Fixture.marta
    private let tomek = Fixture.tomek
    private let ola = Fixture.ola

    private func mail(_ quote: String, _ title: String, _ more: [String: Any] = [:]) -> [String: Any] {
        Fixture.action("mail", "google", quote, title: title, more)
    }

    private func event(_ quote: String, _ title: String, _ more: [String: Any] = [:]) -> [String: Any] {
        Fixture.action("event", "google", quote, title: title, more)
    }

    /// A withdrawal for these people; without `to` it is one that names nobody.
    private func withdrawal(_ type: String, _ title: String, _ quote: String, to: Any? = nil) -> [String: Any] {
        var result = Fixture.withdrawal(type, title, quote)
        if let to { result["to"] = to }
        return result
    }

    private func detect(
        _ lines: [(Int64?, String)], _ actions: [[String: Any]], _ withdrawals: [[String: Any]] = []
    ) throws -> ActionsPipeline.Outcome {
        try Fixture.pipeline(lines).detect([Fixture.answer(actions, withdrawals: withdrawals)])
    }

    private static let fridayAtTen: [String: String] = [
        "date": "2026-12-11", "date_phrase": "w piątek", "time": "10:00", "time_phrase": "o 10",
    ]

    // MARK: 1. When

    /// The calendar connector (`LintelConnectors.ActionDraft.calendarEvent()`, PR #408) takes `when` only as a time
    /// range and refuses a day or a start alone, so only a start with an end is ready. A start with no length said gets
    /// Lintel's half hour (`ActionCardContent.suggestedMinutes`).
    @Test func onlyAStartWithAnEndIsReady() throws {
        let line = "Umówię nas z Tomkiem w piątek o 10 na pół godziny."
        func card(_ more: [String: Any]) throws -> DetectedAction {
            let outcome = try detect(
                [(marta, line)],
                [event("Umówię nas z Tomkiem w piątek", "Spotkanie", ["participants": ["Tomek"]].merging(more) { $1 })])
            return try #require(outcome.actions.first)
        }
        let range = try card((Self.fridayAtTen as [String: Any]).merging(["duration_min": 30]) { $1 })
        let start = try card(Self.fridayAtTen)
        let day = try card(["date": "2026-12-11", "date_phrase": "w piątek"])
        let nothing = try card([:])
        #expect(range.content.fields[1].type == .timeRange)
        #expect(start.content.fields[1].type == .timeRange)
        #expect(day.content.fields[1].type == .date)
        #expect(nothing.value("when") == .empty)
        for (card, isReady) in [(range, true), (start, true), (day, false), (nothing, false)] {
            let isAccepted =
                if case .timeRange(let when)? = card.value("when") { when.start <= when.end } else { false }
            #expect(isAccepted == isReady)
            #expect(card.content.readiness == (isReady ? .ready : .needsYou))
            #expect(card.names("guests") == ["Tomek"])
        }
    }

    // MARK: 2. Withdrawals with recipients

    private var twoOffers: [(Int64?, String)] {
        [
            (marta, "Wyślę ofertę Tomkowi."), (marta, "Wyślę też ofertę Oli."), (ola, "Ja już mam ofertę."),
            (marta, "To Oli jednak nie wyślę oferty."), (marta, "Kasi oferty jednak nie wyślę."),
            (marta, "W ogóle nie wyślę oferty."),
        ]
    }
    private var toTomek: [String: Any] { mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]]) }
    private var toOla: [String: Any] { mail("Wyślę też ofertę Oli", "Oferta", ["to": ["Ola"]]) }

    @Test func aWithdrawalForOnePersonLeavesTheCardOfAnother() throws {
        let forOla = withdrawal("mail", "Oferta", "Oli jednak nie wyślę oferty", to: ["Ola"])
        // The model lists only the promise that stands, as the prompt asks.
        #expect(try detect(twoOffers, [toTomek], [forOla]).actions.map { $0.names("to") } == [["Tomek"]])
        #expect(try detect(twoOffers, [toTomek, toOla], [forOla]).actions.map { $0.names("to") } == [["Tomek"]])
        #expect(try detect(twoOffers, [toOla], [forOla]).actions.isEmpty)
        // Somebody who is on no card.
        let forKasia = withdrawal("mail", "Oferta", "Kasi oferty jednak nie wyślę", to: ["Kasia"])
        #expect(
            try detect(twoOffers, [toTomek, toOla], [forKasia]).actions.map { $0.names("to") }
                == [["Tomek"], ["Ola"]])
        // Nobody named takes all of them back.
        let all = withdrawal("mail", "Oferta", "nie wyślę oferty", to: [String]())
        #expect(
            try detect(
                [
                    (marta, "Wyślę ofertę Tomkowi."), (marta, "Wyślę też ofertę Oli."),
                    (marta, "Jednak nie wyślę oferty."),
                ], [toTomek, toOla], [all]
            ).actions.isEmpty)
    }

    @Test func aWithdrawalForOnePersonInEnglish() throws {
        let lines: [(Int64?, String)] = [
            (marta, "I'll send the report to Tomek."), (marta, "And I'll send the report to Ola."),
            (ola, "I have it already."), (marta, "Okay, then I won't send the report to Ola."),
        ]
        let action = mail("I'll send the report to Tomek", "Report", ["to": ["Tomek"]])
        let outcome = try detect(
            lines, [action], [withdrawal("mail", "Report", "I won't send the report to Ola", to: ["Ola"])])
        #expect(outcome.actions.map { $0.names("to") } == [["Tomek"]])
    }

    /// The same for the guests of an event and the person of a ticket.
    @Test func aWithdrawalNamesAGuestOrAnAssignee() throws {
        let events: [(Int64?, String)] = [
            (marta, "Umówię przegląd z Tomkiem w piątek o 10."), (marta, "Przeglądu z Olą jednak nie umówię."),
            (marta, "Przeglądu z Tomkiem jednak nie umówię."),
        ]
        let demo = event("Umówię przegląd z Tomkiem w piątek o 10", "Przegląd", ["participants": ["Tomek"]])
        func demos(_ quote: String, _ name: String) throws -> Int {
            try detect(events, [demo], [withdrawal("event", "Przegląd", quote, to: [name])]).actions.count
        }
        #expect(try demos("Przeglądu z Olą jednak nie umówię", "Ola") == 1)
        #expect(try demos("Przeglądu z Tomkiem jednak nie umówię", "Tomek") == 0)
    }

    @Test func aTicketTakenBackForOnePersonLeavesTheOneOfAnother() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Założę ticket na eksport i przypiszę Tomkowi."),
            (marta, "Ticketu na eksport dla Oli jednak nie założę."),
            (marta, "Ticketu na eksport dla Tomka jednak nie założę."),
        ]
        let ticket = Fixture.action(
            "task", "jira", "Założę ticket na eksport i przypiszę Tomkowi", title: "Eksport", ["assignee": "Tomek"])
        func left(_ quote: String, _ name: String) throws -> Int {
            try detect(lines, [ticket], [withdrawal("task", "Eksport", quote, to: [name])]).actions.count
        }
        #expect(try left("Ticketu na eksport dla Oli jednak nie założę", "Ola") == 1)
        #expect(try left("Ticketu na eksport dla Tomka jednak nie założę", "Tomek") == 0)
    }

    /// A mention without a recipient is for the person named before it; a card that names nobody is for nobody known.
    @Test func aMentionWithoutARecipientIsForTheOneBeforeIt() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi."), (marta, "Ofertę wyślę w piątek."),
            (marta, "Tomkowi jednak nie wyślę oferty."),
        ]
        let later = mail("Ofertę wyślę w piątek", "Oferta")
        let back = withdrawal("mail", "Oferta", "Tomkowi jednak nie wyślę oferty", to: ["Tomek"])
        #expect(try detect(lines, [toTomek, later], [back]).actions.isEmpty)
        let unnamed = try detect(lines, [later], [back])
        #expect(unnamed.actions.count == 1 && unnamed.counts.idleWithdrawals == 1)
    }

    /// One mail for two people, taken back for one of them.
    @Test func onePersonOfTwoIsTakenOffTheCard() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi i Oli."), (marta, "Oli oferty jednak nie wyślę."),
            (marta, "Jednak nie wyślę im oferty."),
        ]
        let offer = mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]])
        func left(_ quote: String, _ to: [String]) throws -> [[String]] {
            try detect(lines, [offer], [withdrawal("mail", "Oferta", quote, to: to)]).actions.map { $0.names("to") }
        }
        #expect(try left("Oli oferty jednak nie wyślę", ["Ola"]) == [["Tomek"]])
        // The words decide, whatever the answer says beside them.
        #expect(try left("Oli oferty jednak nie wyślę", ["Tomek", "Ola"]) == [["Tomek"]])
        #expect(try left("Oli oferty jednak nie wyślę", []) == [["Tomek"]])
        // A name the words do not say takes nobody off a card.
        #expect(try left("Jednak nie wyślę im oferty", ["Ola"]) == [["Tomek", "Ola"]])
    }

    /// For somebody nobody can read: it takes nothing back, and it is counted.
    @Test func aWithdrawalWithUnreadablePeopleIsRefused() throws {
        let quote = "Oli jednak nie wyślę oferty"
        for people in [["name": "Ola"], [["name": "Ola"]], 5] as [Any] {
            let outcome = try detect(twoOffers, [toTomek, toOla], [withdrawal("mail", "Oferta", quote, to: people)])
            #expect(outcome.actions.count == 2, "\(people)")
            #expect(outcome.counts.refusedWithdrawals == 1, "\(people)")
        }
        let bare = try detect(twoOffers, [toTomek, toOla], [withdrawal("mail", "Oferta", quote, to: "Ola")])
        #expect(bare.actions.map { $0.names("to") } == [["Tomek"]])
    }

    // MARK: 3. Promised again

    @Test func aPromiseMadeAgainInTheSameWordsStays() throws {
        let polish: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi."), (marta, "Albo nie, jednak nie wyślę oferty."), (tomek, "Przyda się."),
            (marta, "Dobra, wyślę ofertę Tomkowi."),
        ]
        let offer = mail("wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        let back = withdrawal("mail", "Oferta", "jednak nie wyślę oferty")
        let again = try detect(polish, [offer], [back])
        #expect(again.actions.map(\.evidence.segmentID) == [104])
        #expect(try detect(Array(polish[..<3]), [offer], [back]).actions.isEmpty)
        // Without a withdrawal the evidence is the first place, as before.
        #expect(try detect(polish, [offer]).actions.map(\.evidence.segmentID) == [101])
        // Somebody else's same words are not the promise again.
        var other = polish
        other[3].0 = tomek
        #expect(try detect(other, [offer], [back]).actions.allSatisfy { $0.evidence.segmentID == 101 })

        let english: [(Int64?, String)] = [
            (marta, "I'll send the report to Tomek."), (marta, "Actually, I won't send the report."),
            (tomek, "We do need it."), (marta, "Fine, I'll send the report to Tomek."),
        ]
        let report = mail("I'll send the report to Tomek", "Report", ["to": ["Tomek"]])
        let outcome = try detect(english, [report], [withdrawal("mail", "Report", "I won't send the report")])
        #expect(outcome.actions.map(\.evidence.segmentID) == [104])
    }

    /// The same words later are the promise again only when they promise.
    @Test(arguments: [
        ("As I said, I won't send the report to Tomek.", false), ("If I send the report to Tomek, he'll ask.", false),
        ("Should I send the report to Tomek?", false), ("I'm not going to send the report to Tomek.", false),
        ("No, I'll send the report to Tomek.", true), ("Okay, I can send the report to Tomek.", true),
    ])
    func theSameWordsLaterMustPromise(_ last: String, _ isPromise: Bool) throws {
        let lines: [(Int64?, String)] = [
            (marta, "I'll send the report to Tomek."), (marta, "Actually, I won't send the report."), (marta, last),
        ]
        let outcome = try detect(
            lines, [mail("send the report to Tomek", "Report", ["to": ["Tomek"]])],
            [withdrawal("mail", "Report", "I won't send the report")])
        #expect(outcome.actions.map(\.evidence.segmentID) == (isPromise ? [103] : []))
        #expect(outcome.counts.takenBack == (isPromise ? 0 : 1))
    }

    /// Taken back twice: only what was promised after the last time stays.
    @Test func theLastWithdrawalDecides() throws {
        var lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi."), (marta, "Jednak nie wyślę oferty."),
            (marta, "Dobra, wyślę ofertę Tomkowi."),
            (marta, "Nie, oferty nie wyślę."),
        ]
        let actions = [mail("wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])]
        let both = [
            withdrawal("mail", "Oferta", "Jednak nie wyślę oferty"), withdrawal("mail", "Oferta", "oferty nie wyślę"),
        ]
        #expect(try detect(lines, actions, both).actions.isEmpty)
        lines.append((marta, "Okej, wyślę ofertę Tomkowi."))
        #expect(try detect(lines, actions, both).actions.map(\.evidence.segmentID) == [105])
    }

    /// "If I don't send it" is no decision (issue #416).
    @Test(arguments: [
        ("Jeśli nie wyślę oferty, to klient odejdzie.", "nie wyślę oferty", false),
        ("Jeśli nie wyślę oferty, to klient odejdzie.", "Jeśli nie wyślę oferty", false),
        ("A co jak nie wyślę oferty na czas?", "nie wyślę oferty", false),
        ("Nie wyślę oferty, jeśli klient nie odpisze.", "Nie wyślę oferty", true),
        ("Jednak nie wyślę oferty.", "nie wyślę oferty", true),
    ])
    func aCaseThatIsThoughtOfTakesNothingBack(_ line: String, _ quote: String, _ isTaken: Bool) throws {
        let outcome = try detect(
            [(marta, "Wyślę ofertę Tomkowi."), (marta, line)], [toTomek], [withdrawal("mail", "Oferta", quote)])
        #expect(outcome.actions.count == (isTaken ? 0 : 1))
        #expect(outcome.counts.refusedWithdrawals == (isTaken ? 0 : 1))
    }

    // MARK: 4. Shapes

    @Test func aValueInAnotherShapeIsNotFilledFromAnOlderPerson() throws {
        let offers: [(Int64?, String)] = [(marta, "Wyślę ofertę Tomkowi."), (marta, "Wyślę ofertę Oli z cennikiem.")]
        func recipients(_ to: Any) throws -> [[String]] {
            try detect(offers, [toTomek, mail("Wyślę ofertę Oli z cennikiem", "Oferta", ["to": to])]).actions
                .map { $0.names("to") }
        }
        #expect(try recipients("Ola") == [["Tomek"], ["Ola"]])
        #expect(try recipients(["Ola"]) == [["Tomek"], ["Ola"]])
        #expect(try recipients(["name": "Ola"]).last == [])
        #expect(try recipients([["name": "Ola"]]).last == [])
        // Nothing was said about a recipient.
        #expect(try recipients(NSNull()) == [["Tomek"]])
        #expect(try recipients([String]()) == [["Tomek"]])
    }

    @Test func aGuestAnAssigneeAndALengthInAnotherShape() throws {
        let events: [(Int64?, String)] = [
            (marta, "Umówię demo z Tomkiem w piątek o 10 na godzinę."),
            (marta, "Jednak umówię demo z Olą na 30 minut."),
        ]
        func demo(_ later: [String: Any]) throws -> DetectedAction {
            let first = event(
                "Umówię demo z Tomkiem w piątek o 10 na godzinę", "Demo",
                ["participants": ["Tomek"], "duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
            return try #require(
                try detect(events, [first, event("umówię demo z Olą na 30 minut", "Demo", later)]).actions.first)
        }
        // Tomek first and Ola later: nobody is in both, so no guest is in the field (decision of 2026-12-29).
        #expect(try demo(["participants": "Ola"]).names("guests") == [])
        #expect(try demo(["participants": ["name": "Ola"]]).names("guests") == [])
        #expect(try demo([:]).names("guests") == ["Tomek"])
        #expect(try demo([:]).content.fields[1].type == .timeRange)
        #expect(try demo(["duration_min": 30]).content.fields[1].type == .timeRange)
        for length in ["30", 0.5, [30]] as [Any] {
            #expect(try demo(["duration_min": length]).content.fields[1].type == .dateTime, "\(length)")
        }

        let tickets: [(Int64?, String)] = [
            (marta, "Przypiszę eksport Tomkowi."), (marta, "Jednak przypiszę eksport Oli."),
        ]
        func assignee(_ later: Any) throws -> [String] {
            try detect(
                tickets,
                [
                    Fixture.action(
                        "task", "jira", "Przypiszę eksport Tomkowi", title: "Eksport", ["assignee": "Tomek"]),
                    Fixture.action("task", "jira", "przypiszę eksport Oli", title: "Eksport", ["assignee": later]),
                ]
            ).actions.first?.names("assignee") ?? []
        }
        // The same for the person of a task (decision of 2026-12-29).
        #expect(try assignee("Ola") == [])
        #expect(try assignee(["Ola"]) != ["Tomek"])
        // The model names nobody: the card asks, also where the later words do name somebody.
        #expect(try assignee(NSNull()) == [])
    }

    // MARK: 5. Length

    @Test(arguments: [
        "Czekałem wczoraj godzinę na kuriera.", "Muszę lecieć za godzinę.", "To było godzinę temu.",
        "Wysyłka idzie co godzinę.", "I've been waiting an hour.",
    ])
    func aLengthSaidAboutSomethingElseConfirmsNothing(_ other: String) throws {
        let outcome = try detect(
            [(tomek, other), (marta, "Umówię nas z Tomkiem w piątek o 10.")],
            [
                event(
                    "Umówię nas z Tomkiem w piątek o 10", "Spotkanie",
                    ["participants": ["Tomek"], "duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
            ])
        #expect(outcome.actions.map { $0.content.fields[1].type } == [.dateTime])
        #expect(outcome.counts.report.durationRemoved == 1)
    }

    @Test func aLengthCountsInTheLineOfTheQuoteOrOfTheHour() throws {
        func type(_ lines: [(Int64?, String)], _ minutes: Int = 60) throws -> ActionFieldType? {
            try detect(
                lines,
                [
                    event(
                        "Umówię nas z Tomkiem w piątek", "Spotkanie",
                        ["duration_min": minutes].merging(Self.fridayAtTen as [String: Any]) { $1 })
                ]
            ).actions.first?.content.fields[1].type
        }
        #expect(try type([(marta, "Umówię nas z Tomkiem w piątek o 10 na godzinę.")]) == .timeRange)
        #expect(try type([(marta, "Umówię nas z Tomkiem w piątek o 10 na godzinę.")], 30) == .dateTime)
        #expect(
            try type([(tomek, "Może o 10, godzina wystarczy."), (marta, "Umówię nas z Tomkiem w piątek.")])
                == .timeRange)
        // The hour stands in two lines, so neither says alone which event the length is about.
        #expect(
            try type([
                (tomek, "Wczoraj o 10 czekałem godzinę."), (tomek, "To o 10."),
                (marta, "Umówię nas z Tomkiem w piątek."),
            ]) == .dateTime)
        #expect(
            try type([(marta, "Umówię nas z Tomkiem w piątek o 10."), (tomek, "Czekałem godzinę.")]) == .dateTime)
    }

    // MARK: 6. A meeting in a room

    @Test func inARoomNobodyIsCertainlySomebodyElse() throws {
        func detect(_ labels: [String], selfName: String?) throws -> ActionsPipeline.Outcome {
            let speakers = labels.enumerated().map { index, label in
                MeetingDocument.Speaker(id: Int64(index + 1), label: label, isSelf: false, channel: .mic)
            }
            let document = Fixture.document(
                [(1, "Wyślę ofertę klientowi w piątek."), (speakers.count > 1 ? 2 : 1, "Super, dzięki.")],
                speakers: speakers)
            return try Fixture.pipeline(document, selfName: selfName).detect([
                Fixture.answer([
                    Fixture.action(
                        "mail", "google", "Wyślę ofertę klientowi w piątek", speaker: labels[0], title: "Oferta",
                        ["to": ["klient"]])
                ])
            ])
        }
        for (labels, name) in [
            (["Marta", "Tomek"], "Marta"), (["Marta", "Tomek"], nil), (["Mówca 1"], nil),
            (["Mówca 1", "Mówca 2"], nil),
        ] as [([String], String?)] {
            let outcome = try detect(labels, selfName: name)
            #expect(outcome.counts.othersDropped == 0, "\(labels)")
            #expect(outcome.actions.map(\.evidence.speakerRole) == [.unsure], "\(labels)")
            #expect(outcome.actions.map(\.content.readiness) == [.needsYou], "\(labels)")
            #expect(outcome.actions.allSatisfy { $0.evidence.speakerID == nil }, "\(labels)")
        }
    }

    /// The voices are known although nobody is marked, so a restated and a withdrawn promise work as in a call.
    @Test func inARoomAVoiceStillTakesItsOwnPromiseBack() throws {
        let speakers = ["Marta", "Tomek"].enumerated().map { index, label in
            MeetingDocument.Speaker(id: Int64(index + 1), label: label, isSelf: false, channel: .mic)
        }
        let lines: [(Int64?, String)] = [
            (1, "Wyślę ofertę Oli."), (1, "Ofertę wyślę Oli w piątek."), (2, "Jednak nie wyślę oferty."),
            (1, "Jednak oferty nie wyślę."),
        ]
        let actions = [
            mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]]),
            mail("Ofertę wyślę Oli w piątek", "Oferta", ["to": ["Ola"]]),
        ]
        func count(_ withdrawals: [[String: Any]]) throws -> Int {
            try Fixture.pipeline(Fixture.document(lines, speakers: speakers), selfName: "Marta")
                .detect([Fixture.answer(actions, withdrawals: withdrawals)]).actions.count
        }
        #expect(try count([]) == 1)
        #expect(try count([withdrawal("mail", "Oferta", "Jednak nie wyślę oferty")]) == 1)
        #expect(try count([withdrawal("mail", "Oferta", "Jednak oferty nie wyślę")]) == 0)
    }

    /// Every action of an answer is on a card or in exactly one count.
    @Test func nothingIsDroppedWithoutACount() throws {
        let outcome = try detect(
            twoOffers,
            [
                toTomek, toTomek, toOla, mail("Nikt tego nie mówił", "Oferta"),
                mail("Wyślę ofertę Tomkowi", "Oferta 77"),
                mail("Wyślę ofertę Tomkowi", "Oferta", ["promised_by": "Ola"]), ["type": "nothing"],
                Fixture.action("mail", "google", "Ja już mam ofertę", speaker: "Ola", title: "Oferta"),
            ],
            [
                withdrawal("mail", "Oferta", "Oli jednak nie wyślę oferty", to: ["Ola"]),
                withdrawal("mail", "Oferta", "Kasi oferty jednak nie wyślę", to: ["Kasia"]),
            ])
        let counts = outcome.counts
        // The title with a number nobody said keeps its card, which asks about it.
        #expect(outcome.actions.map { $0.names("to") } == [["Tomek"], []])
        #expect(outcome.actions.filter { $0.content.flags.titleFromQuote == true }.count == 1)
        #expect(counts.unreadActions == 1 && counts.cutActions == 0 && counts.withoutCard == 0)
        #expect(counts.report.droppedQuote == 1 && counts.report.quotedTitleNumber == 1)
        #expect(counts.report.droppedPromiser == 1 && counts.othersDropped == 1)
        #expect(counts.merged == 1 && counts.takenBack == 1)
        #expect(counts.withdrawals == 2 && counts.refusedWithdrawals == 0 && counts.idleWithdrawals == 1)
    }

    // MARK: 8. The prompt's own words

    /// What the prompt gives as examples of taking back is what the guard connects to the action.
    @Test func theExamplesOfThePromptTakeAPromiseBack() throws {
        let system = Fixture.pipeline(twoOffers).messages()[0].content
        let examples: [(quote: String, promise: String, title: String)] = [
            ("I won't send the report after all", "I'll send the report to Tomek", "Report"),
            ("jednak nie wyślę oferty", "Wyślę ofertę Tomkowi", "Oferta"),
            ("skreślam tę ankietę u siebie", "Wyślę ankietę Tomkowi", "Ankieta"),
            ("Then forget the survey", "And I'll send Tom the survey", "Survey"),
        ]
        for example in examples {
            #expect(system.contains("\"\(example.quote)\""))
            let outcome = try detect(
                [(marta, example.promise + "."), (marta, example.quote + ".")], [mail(example.promise, example.title)],
                [withdrawal("mail", example.title, example.quote, to: [String]())])
            #expect(outcome.actions.isEmpty, "\(example.quote)")
        }
        // Words that name nothing leave the card, and the count shows it.
        let vague = try detect(
            [(marta, "Wyślę ofertę Tomkowi."), (marta, "Skreślam to u siebie.")], [toTomek],
            [withdrawal("mail", "Oferta", "Skreślam to u siebie")])
        #expect(vague.actions.count == 1 && vague.counts.idleWithdrawals == 1)
    }

    // MARK: 9 to 12

    @Test func anOpenDayIsFlaggedOnlyWhereTheCardHasADay() throws {
        let lines: [(Int64?, String)] = [(marta, "Wyślę ofertę Tomkowi w przyszły wtorek.")]
        let day: [String: Any] = ["due": "2026-12-15", "date_phrase": "w przyszły wtorek"]
        let quote = "Wyślę ofertę Tomkowi w przyszły wtorek"
        let outcome = try detect(
            lines, [mail(quote, "Oferta", day), Fixture.action("task", "jira", quote, title: "Oferta", day)])
        #expect(outcome.actions.map(\.content.flags.ambiguousDate) == [false, true])
    }

    @Test func theUserIsNoGuestUnderTheFirstNameEither() throws {
        func guests(_ line: String, others: String, invited: [ActionGuard.Guest] = []) throws -> [String] {
            var speakers = Fixture.speakers
            speakers[0].label = "Marta Kowalska"
            speakers[2].label = others
            let document = Fixture.document([(tomek, "Marta, umów nas."), (marta, line)], speakers: speakers)
            return try Fixture.pipeline(document, guests: invited).detect([
                Fixture.answer([event(line, "Spotkanie", ["participants": ["Marta", "Tomek"]])])
            ]).actions.first?.names("guests") ?? []
        }
        #expect(try guests("Umówię nas z Tomkiem w piątek", others: "Ola") == ["Tomek"])
        // Another Marta may be meant.
        #expect(try guests("Umówię nas z Tomkiem w piątek", others: "Marta Nowak") == ["Marta", "Tomek"])
        #expect(try guests("Umówię nas z Martą i Tomkiem", others: "Ola") == ["Marta", "Tomek"])
        let invited = ActionGuard.Guest(name: "Marta Nowak", address: "marta@firma.example")
        #expect(
            try guests("Umówię nas z Tomkiem w piątek", others: "Ola", invited: [invited]) == ["Marta", "Tomek"])
    }

    @Test func oneQuoteWithAListInsideTheOtherIsOneCard() throws {
        let lines: [(Int64?, String)] = [(marta, "Wyślę ofertę Tomkowi i Oli.")]
        func lists(_ first: [String], _ second: [String]) throws -> [[String]] {
            try detect(
                lines,
                [
                    mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": first]),
                    mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": second]),
                ]
            ).actions.map { $0.names("to") }
        }
        // One card with who is on both lists (decision of 2026-12-29).
        #expect(try lists(["Tomek", "Ola"], ["Tomek"]) == [["Tomek"]])
        #expect(try lists(["Ola"], ["Tomek", "Ola"]) == [["Ola"]])
        #expect(try lists(["Tomek"], ["Ola"]) == [["Tomek"], ["Ola"]])
        // Said twice, the second time for one of them: two promises.
        let twice = try detect(
            lines + [(marta, "Ofertę wyślę samemu Tomkowi.")],
            [mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]]), toTomek2])
        #expect(twice.actions.map { $0.names("to") } == [["Tomek", "Ola"], ["Tomek"]])
        // Also when both stand in one line.
        let inOneLine = try detect(
            [(marta, "Wyślę ofertę Tomkowi i Oli, a potem ofertę wyślę samemu Tomkowi.")],
            [mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]]), toTomek2])
        #expect(inOneLine.actions.map { $0.names("to") } == [["Tomek", "Ola"], ["Tomek"]])
    }

    /// In other words than the first line, so that it is found in its own.
    private var toTomek2: [String: Any] { mail("Ofertę wyślę samemu Tomkowi", "Oferta", ["to": ["Tomek"]]) }

    @Test func actionsPastTheCapAreCounted() throws {
        let outcome = try detect(twoOffers, Array(repeating: toTomek, count: 43))
        #expect(outcome.actions.count == 1)
        #expect(outcome.counts.cutActions == 3 && outcome.counts.unreadActions == 0 && outcome.counts.merged == 39)
    }

    @Test func anyCutAnswerMakesTheWholePartial() throws {
        let pipeline = Fixture.pipeline(twoOffers)
        let whole = Fixture.answer([toTomek])
        let cut = ActionsPipeline.Answer(text: String(whole.text.dropLast(1)), stoppedByTokenLimit: true)
        #expect(try pipeline.detect([cut, whole]).isPartial)
        #expect(try pipeline.detect([whole, cut]).isPartial)
        #expect(try !pipeline.detect([whole, whole]).isPartial)
    }

    @Test func anAddressTheUserSaidIsNoFlag() throws {
        let outcome = try detect(
            twoOffers,
            [mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"], "text": "Pisz na jan@firma.example."])])
        #expect(outcome.actions.map(\.content.flags.otherSpeakerAddress) == [false])
        #expect(outcome.counts.report.emailRemoved + outcome.counts.report.linkRemoved > 0)
    }
}

// MARK: - The second review

/// Which place of a promise and of a withdrawal counts, whom a withdrawal takes off a card, and what is left there.
extension ActionsReviewTests {
    private func recipients(
        _ lines: [String], _ actions: [[String: Any]], _ withdrawals: [[String: Any]]
    ) throws -> [[String]] {
        try detect(lines.map { (marta, $0) }, actions, withdrawals).actions.map { $0.names("to") }
    }

    // MARK: A. Promised again, for whom

    @Test func theSameWordsForSomebodyElseAreNotThePromiseAgain() throws {
        let polish = ["Wyślę ofertę Tomkowi.", "Tomkowi jednak nie wyślę oferty.", "Wyślę ofertę Oli."]
        let short = mail("Wyślę ofertę", "Oferta", ["to": ["Tomek"]])
        let back = withdrawal("mail", "Oferta", "Tomkowi jednak nie wyślę oferty", to: ["Tomek"])
        let ola = mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])
        #expect(try recipients(polish, [short, ola], [back]) == [["Ola"]])
        #expect(try recipients(polish, [short], [back]) == [])
        // Also with the short quote for both.
        let shortOla = mail("Wyślę ofertę", "Oferta", ["to": ["Ola"]])
        #expect(try recipients(polish, [short, shortOla], [back]) == [["Ola"]])

        let english = [
            "I'll send the report to Tomek.", "I won't send the report to Tomek after all.",
            "I'll send the report to Ola.",
        ]
        let report = mail("I'll send the report", "Report", ["to": ["Tomek"]])
        let notTomek = withdrawal("mail", "Report", "I won't send the report to Tomek after all", to: ["Tomek"])
        let reportToOla = mail("I'll send the report to Ola", "Report", ["to": ["Ola"]])
        #expect(try recipients(english, [report, reportToOla], [notTomek]) == [["Ola"]])
        #expect(try recipients(english, [report], [notTomek]) == [])
    }

    @Test(arguments: [
        ("Dobra, wyślę ofertę Tomkowi.", true), ("Dobra, wyślę ofertę.", true),
        ("Wyślę ofertę Tomkowi i Oli.", true), ("Ola, dobra, wyślę ofertę.", true), ("Olu, wyślę ofertę.", true),
        ("Dobra, wyślę ofertę, Ola pytała.", true), ("Dobra, wyślę ofertę w piątek.", true),
        ("Dobra, wyślę ofertę PDF.", true), ("Powiedz Oli. Wyślę ofertę.", true),
        ("Dobra, wyślę ofertę. Oli wyślę raport.", true),
        ("Wyślę ofertę Oli.", false), ("Wyślę ofertę, ale Oli.", false), ("Oli wyślę ofertę.", false),
        ("Tomek, wyślę ofertę Oli.", false), ("Wyślę ofertę dla Oli.", false),
        // Nobody of the meeting, and on no other card.
        ("Wyślę ofertę Kasi.", false), ("Wyślę ofertę do Kasi.", false),
    ])
    func aLaterPlaceCountsForThePeopleOfTheActionOrNobody(_ last: String, _ isAgain: Bool) throws {
        let outcome = try detect(
            [(marta, "Wyślę ofertę Tomkowi."), (marta, "Jednak nie wyślę oferty."), (marta, last)],
            [mail("wyślę ofertę", "Oferta", ["to": ["Tomek"]])],
            [withdrawal("mail", "Oferta", "Jednak nie wyślę oferty", to: [String]())])
        #expect(outcome.actions.map(\.evidence.segmentID) == (isAgain ? [103] : []))
    }

    @Test(arguments: [
        ("Okay, I'll send the report to Tomek.", true), ("Okay, I'll send the report.", true),
        ("Ola, I'll send the report.", true), ("I'll send the report, Ola asked for it.", true),
        ("I'll send the report on Friday.", true), ("I'll send the report Monday.", true),
        ("I'll send the report to Ola.", false), ("Tomek, I'll send the report to Ola.", false),
        ("I'll send the report, but to Ola.", false), ("I'll send the report to Kate.", false),
    ])
    func aLaterPlaceCountsForThePeopleOfTheActionInEnglish(_ last: String, _ isAgain: Bool) throws {
        let outcome = try detect(
            [(marta, "I'll send the report to Tomek."), (marta, "Actually, I won't send the report."), (marta, last)],
            [mail("I'll send the report", "Report", ["to": ["Tomek"]])],
            [withdrawal("mail", "Report", "I won't send the report", to: [String]())])
        #expect(outcome.actions.map(\.evidence.segmentID) == (isAgain ? [103] : []))
    }

    /// A card for nobody known, and a ticket the speaker does, have nobody to mistake for another person.
    @Test func anActionForNobodyTakesAnyLaterPlace() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Założę ticket na eksport."), (marta, "Nie, ticketu na eksport nie założę."),
            (marta, "Dobra, założę ticket na eksport dla Oli."),
        ]
        let ticket = Fixture.action(
            "task", "jira", "założę ticket na eksport", title: "Eksport", ["assignee": "Marta"])
        let back = withdrawal("task", "Eksport", "ticketu na eksport nie założę")
        #expect(try detect(lines, [ticket], [back]).actions.map(\.evidence.segmentID) == [103])
    }

    // MARK: C. Taken back again

    @Test func aWithdrawalSaidTwiceCountsTheLastTime() throws {
        let polish = [
            "Wyślę ofertę Tomkowi.", "Nie wyślę oferty.", "Dobra, wyślę ofertę Tomkowi.", "Nie, nie wyślę oferty.",
        ]
        let offer = mail("wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        let back = withdrawal("mail", "Oferta", "nie wyślę oferty", to: [String]())
        #expect(try recipients(polish, [offer], [back]) == [])
        #expect(try recipients(polish, [offer], [back, back]) == [])
        #expect(try recipients(Array(polish[..<3]), [offer], [back]) == [["Tomek"]])
        #expect(try recipients(polish + ["Okej, wyślę ofertę Tomkowi."], [offer], [back]) == [["Tomek"]])
        // The last time they only suppose it.
        let supposed = Array(polish[..<3]) + ["Jeśli nie wyślę oferty, to klient odejdzie."]
        #expect(try recipients(supposed, [offer], [back]) == [["Tomek"]])

        let english = [
            "I'll send the report to Tomek.", "I won't send the report.", "Fine, I'll send the report to Tomek.",
            "No, I won't send the report.",
        ]
        let report = mail("I'll send the report to Tomek", "Report", ["to": ["Tomek"]])
        let notReport = withdrawal("mail", "Report", "I won't send the report", to: [String]())
        #expect(try recipients(english, [report], [notReport]) == [])
        #expect(try recipients(Array(english[..<3]), [report], [notReport]) == [["Tomek"]])
    }

    /// Of the same words said for two people, those for the person of the withdrawal.
    @Test func aWithdrawalForOnePersonIsNotPlacedAtTheWordsForAnother() throws {
        let lines = [
            "Wyślę ofertę Oli.", "Oli nie wyślę oferty.", "Dobra, wyślę ofertę Oli.", "Tomkowi nie wyślę oferty.",
        ]
        let offer = mail("wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])
        #expect(
            try recipients(lines, [offer], [withdrawal("mail", "Oferta", "nie wyślę oferty", to: ["Ola"])])
                == [["Ola"]])
        // Nothing is promised after it.
        #expect(
            try recipients(
                [lines[0], lines[1], lines[3]], [offer], [withdrawal("mail", "Oferta", "nie wyślę oferty", to: ["Ola"])]
            ) == [])
    }

    // MARK: B. Only the people the words name

    @Test(arguments: [["Tomek", "Ola"], ["Ola"], ["Tomek"], []])
    func theWordsSayWhoIsTakenOffTheCard(_ to: [String]) throws {
        let polish = ["Wyślę ofertę Tomkowi i Oli.", "Oli jednak oferty nie wyślę."]
        let offer = mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]])
        let back = withdrawal("mail", "Oferta", "Oli jednak oferty nie wyślę", to: to)
        #expect(try recipients(polish, [offer], [back]) == [["Tomek"]])
        // The words around a short quote name Ola just as well.
        let short = withdrawal("mail", "Oferta", "jednak oferty nie wyślę", to: to)
        #expect(try recipients(polish, [offer], [short]) == [["Tomek"]])

        let english = ["I'll send the report to Tomek and Ola.", "I won't send the report to Ola after all."]
        let report = mail("I'll send the report to Tomek and Ola", "Report", ["to": ["Tomek", "Ola"]])
        let notOla = withdrawal("mail", "Report", "I won't send the report to Ola after all", to: to)
        #expect(try recipients(english, [report], [notOla]) == [["Tomek"]])
        let without = ["I'll send the report to Tomek and Ola.", "Actually I won't send Ola the report."]
        let object = withdrawal("mail", "Report", "I won't send Ola the report", to: to)
        #expect(try recipients(without, [report], [object]) == [["Tomek"]])
    }

    @Test func guestsAreTakenOffByTheWordsToo() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Umówię przegląd z Tomkiem i Olą w piątek o 10."), (marta, "Przeglądu z Olą jednak nie umówię."),
        ]
        let review = event(
            "Umówię przegląd z Tomkiem i Olą w piątek o 10", "Przegląd", ["participants": ["Tomek", "Ola"]])
        for to in [["Tomek", "Ola"], []] {
            let back = withdrawal("event", "Przegląd", "Przeglądu z Olą jednak nie umówię", to: to)
            #expect(try detect(lines, [review], [back]).actions.map { $0.names("guests") } == [["Tomek"]])
        }
    }

    private static let wholeOrNobody: [(line: String, left: [String])] = [
        ("Tomkowi i Oli oferty jednak nie wyślę.", []), ("Tomkowi, Oli, jednak nie wyślę oferty.", []),
        ("Jednak nie wyślę oferty.", []), ("Tomek, jednak nie wyślę wam oferty.", ["Tomek+Ola asks"]),
        ("Olu, jednak nie wyślę oferty.", ["Tomek+Ola asks"]),
        ("Ofertę jednak wyśle Ola, nie ja.", ["Tomek+Ola asks"]),
        ("Oferty od Oli jednak nie wyślę.", ["Tomek+Ola asks"]),
    ]

    /// Everybody named or nobody: the whole promise goes. Beside a name that is only called, or does it instead, nobody
    /// can tell, and the whole list asks.
    @Test(arguments: wholeOrNobody)
    func theWholePromiseIsTakenBack(_ line: String, _ left: [String]) throws {
        let offer = mail("Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]])
        let back = withdrawal("mail", "Oferta", String(line.dropLast()), to: [String]())
        #expect(try cards(["Wyślę ofertę Tomkowi i Oli.", line], [offer], [back], "to") == left)
    }

    @Test(arguments: [
        ("I won't send the report to Tomek and Ola.", [String]()), ("I won't send the report.", []),
        ("Tomek, I won't send the report.", ["Tomek+Ola asks"]),
        ("I won't send the report to Tomek, Ola, and Kate.", []),
        ("I won't send the report to Tomek.", ["Ola asks"]), ("I won't send Ola's report.", ["Tomek+Ola asks"]),
        ("I won't send the report to our Ola.", ["Tomek asks"]),
    ])
    func theWordsDecideInEnglish(_ line: String, _ left: [String]) throws {
        let report = mail("I'll send the report to Tomek and Ola", "Report", ["to": ["Tomek", "Ola"]])
        let back = withdrawal("mail", "Report", String(line.dropLast()), to: [String]())
        #expect(try cards(["I'll send the report to Tomek and Ola.", line], [report], [back], "to") == left)
    }

    /// The words name somebody of the meeting who is not on the card, and `to` is empty.
    @Test func wordsForSomebodyOnNoCardLeaveAQuestion() throws {
        let toTomekOnly = mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        let notOla = withdrawal("mail", "Oferta", "Oli jednak oferty nie wyślę", to: [String]())
        #expect(
            try cards(["Wyślę ofertę Tomkowi.", "Oli jednak oferty nie wyślę."], [toTomekOnly], [notOla], "to")
                == ["Tomek asks"])
        // Ola is whom the offer is about, also in the promise.
        let about = mail("Wyślę Tomkowi ofertę dla Oli", "Oferta", ["to": ["Tomek"]])
        let notIt = withdrawal("mail", "Oferta", "Oferty dla Oli jednak nie wyślę", to: [String]())
        #expect(
            try cards(["Wyślę Tomkowi ofertę dla Oli.", "Oferty dla Oli jednak nie wyślę."], [about], [notIt], "to")
                == ["Tomek asks"])
        // The speaker's own ticket is for nobody else.
        let ticket = Fixture.action("task", "jira", "Założę ticket na eksport", title: "Eksport")
        let notTicket = withdrawal("task", "Eksport", "Ticketu na eksport dla Oli nie założę", to: [String]())
        #expect(
            try detect(
                [(marta, "Założę ticket na eksport."), (marta, "Ticketu na eksport dla Oli nie założę.")], [ticket],
                [notTicket]
            ).actions.isEmpty)
    }

    /// A role is no name with a capital letter, and it is named all the same.
    @Test func aRoleIsNamedInSmallLetters() throws {
        let lines = ["Wyślę ofertę Tomkowi.", "Wyślę też ofertę klientowi.", "Jednak klientowi nie wyślę oferty."]
        let client = mail("Wyślę też ofertę klientowi", "Oferta", ["to": ["klient"]])
        let back = withdrawal("mail", "Oferta", "Jednak klientowi nie wyślę oferty", to: [String]())
        #expect(try recipients(lines, [toTomek, client], [back]) == [["Tomek"]])
    }

    /// The ending does not always say it, and then the word before the name does.
    @Test func theWordBeforeANameThatKeepsItsEndingCounts() throws {
        let lines = ["Wyślę ofertę do Tomka i do Hugo.", "Do Hugo jednak oferty nie wyślę."]
        let offer = mail("Wyślę ofertę do Tomka i do Hugo", "Oferta", ["to": ["Tomek", "Hugo"]])
        let back = withdrawal("mail", "Oferta", "Do Hugo jednak oferty nie wyślę", to: [String]())
        #expect(try recipients(lines, [offer], [back]) == [["Tomek"]])
    }

    /// A short name is also an ordinary word when it is written small.
    @Test func aShortWordInSmallLettersIsNoName() throws {
        let lines = ["I'll send the report to Tomek and Penn.", "I won't send the report with penn data."]
        let report = mail("I'll send the report to Tomek and Penn", "Report", ["to": ["Tomek", "Penn"]])
        let back = withdrawal("mail", "Report", "I won't send the report with penn data", to: [String]())
        #expect(try recipients(lines, [report], [back]) == [])
    }

    /// Two people with one first name: the surname says which.
    @Test func theSurnameTellsTwoPeopleApart() throws {
        let lines = ["Wyślę ofertę Annie Nowak i Annie Kowalskiej.", "Annie Kowalskiej jednak oferty nie wyślę."]
        let offer = mail(
            "Wyślę ofertę Annie Nowak i Annie Kowalskiej", "Oferta", ["to": ["Anna Nowak", "Anna Kowalska"]])
        let back = withdrawal("mail", "Oferta", "Annie Kowalskiej jednak oferty nie wyślę", to: [String]())
        #expect(try recipients(lines, [offer], [back]) == [["Anna Nowak"]])
    }

    // MARK: D. The text about somebody taken off

    @Test func theCardKeepsNoTextAboutThePersonTakenOff() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi i Oli, Oli z rabatem 10 procent."), (marta, "Oli jednak oferty nie wyślę."),
        ]
        func card(_ title: String, _ text: String) throws -> DetectedAction {
            let offer = mail("Wyślę ofertę Tomkowi i Oli", title, ["to": ["Tomek", "Ola"], "text": text])
            let back = withdrawal("mail", title, "Oli jednak oferty nie wyślę", to: ["Ola"])
            return try #require(try detect(lines, [offer], [back]).actions.first)
        }
        let both = try card(
            "Oferta dla Tomka i Oli", "Cześć Tomku i Olu, przesyłam ofertę. Ola ma rabat 10 procent.")
        #expect(both.names("to") == ["Tomek"] && both.content.readiness == .needsYou)
        #expect(both.value("subject") == .empty && both.value("body") == .empty)
        // The row says what was said; that is evidence and nothing that is sent.
        #expect(both.content.title == "Wyślę ofertę Tomkowi i Oli")
        let title = try card("Oferta dla Tomka i Oli", "Przesyłam ofertę.")
        #expect(title.value("subject") == .empty && title.value("body") == .longText("Przesyłam ofertę."))
        #expect(title.content.readiness == .needsYou)
        let text = try card("Oferta", "Ola ma rabat 10 procent.")
        #expect(text.value("subject") == .text("Oferta") && text.value("body") == .empty)
        #expect(text.content.readiness == .needsYou)
        // Nothing about Ola.
        let clean = try card("Oferta", "Cześć Tomku, przesyłam ofertę.")
        #expect(clean.value("body") == .longText("Cześć Tomku, przesyłam ofertę."))
        #expect(clean.value("subject") == .text("Oferta") && clean.content.readiness == .needsYou)
    }

    @Test func theEventKeepsNoTextAboutThePersonTakenOff() throws {
        let lines: [(Int64?, String)] = [
            (marta, "I'll book the workshop with Tomek and Ola on Friday at 10 for an hour."),
            (marta, "I won't book the workshop with Ola."),
        ]
        func card(_ text: String) throws -> DetectedAction {
            let review = event(
                "I'll book the workshop with Tomek and Ola on Friday at 10 for an hour", "Workshop",
                [
                    "participants": ["Tomek", "Ola"], "date": "2026-12-11", "date_phrase": "on Friday",
                    "time": "10:00", "time_phrase": "at 10", "duration_min": 60, "text": text,
                ])
            let back = withdrawal("event", "Workshop", "I won't book the workshop with Ola", to: ["Ola"])
            return try #require(try detect(lines, [review], [back]).actions.first)
        }
        let named = try card("Workshop for Tomek and Ola.")
        #expect(named.names("guests") == ["Tomek"] && named.value("description") == .empty)
        #expect(named.content.readiness == .needsYou)
        let clean = try card("Workshop about the report.")
        #expect(clean.names("guests") == ["Tomek"] && clean.content.readiness == .needsYou)
        #expect(clean.value("description") == .longText("Workshop about the report."))
    }

    /// Promised to both again, so Ola is on the card and the text about her is right. The card
    /// asks, as every card beside a withdrawal does.
    @Test(arguments: [
        ("ofertę dostaną Tomek i Ola, wyślę ją obojgu", ActionReadiness.needsYou),
        ("ofertę wyślę Tomkowi i Oli", .needsYou),
    ])
    func theTextStaysWhenThePersonIsBackOnTheCard(_ again: String, _ readiness: ActionReadiness) throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi i Oli."), (marta, "Oli jednak oferty nie wyślę."),
            (marta, "Dobra, \(again)."),
        ]
        let people: [String: Any] = ["to": ["Tomek", "Ola"], "text": "Cześć Tomku i Olu."]
        let cards = try detect(
            lines, [mail("Wyślę ofertę Tomkowi i Oli", "Oferta", people), mail(again, "Oferta", people)],
            [withdrawal("mail", "Oferta", "Oli jednak oferty nie wyślę", to: ["Ola"])]
        ).actions
        #expect(cards.map { $0.names("to") } == [["Tomek", "Ola"]])
        #expect(cards.map { $0.value("body") } == [.longText("Cześć Tomku i Olu.")])
        #expect(cards.map(\.content.readiness) == [readiness])
    }

    /// The text of an older or of a later mention is held to the same.
    @Test func noMentionBringsTheTextBack() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi i Oli."), (marta, "Ofertę wyślę im obojgu."),
            (marta, "Oli jednak oferty nie wyślę."), (marta, "Ofertę wyślę w piątek."),
        ]
        let first = mail(
            "Wyślę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"], "text": "Cześć Tomku i Olu."])
        let second = mail("Ofertę wyślę im obojgu", "Oferta", ["text": ""])
        let third = mail("Ofertę wyślę w piątek", "Oferta", ["text": "Oferta dla Oli i Tomka."])
        let back = withdrawal("mail", "Oferta", "Oli jednak oferty nie wyślę", to: ["Ola"])
        for actions in [[first, second], [first, second, third], [first, third]] {
            let cards = try detect(lines, actions, [back]).actions
            #expect(cards.map { $0.names("to") } == [["Tomek"]])
            #expect(cards.map { $0.value("body") } == [.empty] && cards.map(\.content.readiness) == [.needsYou])
        }
    }

    // MARK: E. Two names in one string

    @Test(arguments: [
        ("Tomek, Ola", false), ("Tomek; Ola", false), ("Tomek i Ola", false), ("Tomek oraz Ola", false),
        ("Tomek and Ola", false), ("Tomek & Ola", false), ("Tomek,Ola", false), ("Tomek", true),
        ("Anna Maria", true), ("Iga", true), ("Andrzej", true), ("Ola Iwańska", true), ("Ola,", true),
    ])
    func twoNamesInOneStringAreNotOnePerson(_ text: String, _ isOne: Bool) throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę: Tomek, Ola, Anna Maria, Iga, Andrzej, Ola Iwańska."),
            (marta, "Umówię demo: Tomek, Ola."), (marta, "Przypiszę eksport Tomkowi."),
        ]
        for to in [text, [text]] as [Any] {
            let offer = try #require(
                try detect(lines, [mail("Wyślę ofertę", "Oferta", ["to": to])]).actions.first)
            #expect(offer.names("to").count == (isOne ? 1 : 0))
            #expect(offer.content.readiness == (isOne ? .ready : .needsYou))
            let parsed = try ActionsParser.parse(
                Fixture.answer(
                    [
                        event("Umówię demo", "Demo", ["participants": to]),
                        Fixture.action("task", "jira", "Przypiszę eksport", title: "Eksport", ["assignee": text]),
                    ], withdrawals: [withdrawal("mail", "Oferta", "nie wyślę oferty", to: to)]
                ).text, targets: Fixture.targets.map(\.promptTarget))
            #expect(parsed.proposals.map(\.unreadable) == (isOne ? [[], []] : [[.participants], [.assignee]]))
            // Nobody can read for whom, so it takes nothing back.
            #expect(parsed.withdrawals.count == (isOne ? 1 : 0))
        }
    }

    /// "Nowak, Ola" is one person when the meeting writes the name so.
    @Test func aNameTheMeetingWritesWithACommaIsOnePerson() throws {
        var speakers = Fixture.speakers
        speakers[2].label = "Nowak, Ola"
        let document = Fixture.document(
            [(marta, "Wyślę ofertę Oli."), (ola, "Ja już mam ofertę.")], speakers: speakers)
        let guests = [ActionGuard.Guest(name: "Kos, Jan", address: "jan@firma.example")]
        func names(_ to: String) throws -> [String] {
            try Fixture.pipeline(document, guests: guests).detect([
                Fixture.answer([mail("Wyślę ofertę Oli", "Oferta", ["to": [to]])])
            ]).actions.first?.names("to") ?? []
        }
        #expect(try names("Nowak, Ola") == ["Nowak, Ola"])
        #expect(try names("Nowak, Ola, Tomek") == [])
        let parsed = try ActionsParser.parse(
            Fixture.answer([mail("Wyślę ofertę Oli", "Oferta", ["to": "Kos, Jan"])]).text,
            targets: Fixture.targets.map(\.promptTarget), names: ["Kos, Jan"])
        #expect(parsed.proposals.map(\.to) == [["Kos, Jan"]])
    }

    // MARK: F. A case that is thought of

    @Test(arguments: [
        ("Jeśli jednak nie wyślę oferty, klient odejdzie.", "nie wyślę oferty", false),
        ("A co jak ja nie wyślę oferty na czas?", "nie wyślę oferty", false),
        ("Jeśli ja jednak nie wyślę oferty, klient odejdzie.", "nie wyślę oferty", false),
        ("Jeśli skreślam ofertę, to klient odejdzie.", "skreślam ofertę", false),
        ("Jeśli skreślam ofertę, to klient odejdzie.", "Jeśli skreślam ofertę", false),
        // Another clause, and words farther away.
        ("Jeśli tak, nie wyślę oferty.", "nie wyślę oferty", true),
        ("Nie wiem, czy zdążę. Nie wyślę oferty.", "Nie wyślę oferty", true),
        ("No to ja jednak nie wyślę oferty.", "nie wyślę oferty", true),
        ("Skreślam ofertę.", "Skreślam ofertę", true),
    ])
    func threeWordsBeforeTheQuoteMayPutACondition(_ line: String, _ quote: String, _ isTaken: Bool) throws {
        let left = try recipients(["Wyślę ofertę Tomkowi.", line], [toTomek], [withdrawal("mail", "Oferta", quote)])
        #expect(left == (isTaken ? [] : [["Tomek"]]))
    }

    @Test(arguments: [
        ("If for once I won't send the report, they'll leave.", "I won't send the report", false),
        ("If I cancel the report, they'll leave.", "cancel the report", false),
        ("If I cancel the report, they'll leave.", "If I cancel the report", false),
        ("If so, I won't send the report.", "I won't send the report", true),
        ("Okay, I cancel the report.", "I cancel the report", true),
    ])
    func threeWordsBeforeTheQuoteInEnglish(_ line: String, _ quote: String, _ isTaken: Bool) throws {
        let report = mail("I'll send the report to Tomek", "Report", ["to": ["Tomek"]])
        let left = try recipients(
            ["I'll send the report to Tomek.", line], [report], [withdrawal("mail", "Report", quote)])
        #expect(left == (isTaken ? [] : [["Tomek"]]))
    }

    // MARK: G. The length in the same sentence

    @Test(arguments: [
        ("Wczoraj czekałam godzinę na kuriera. Umówię nas z Tomkiem w piątek o 10.", false),
        ("Umówię nas z Tomkiem w piątek o 10. Dziś mam już tylko godzinę.", false),
        ("Umówię nas z Tomkiem w piątek o 10 na godzinę. Dziś nie zdążę.", true),
        ("Umówię nas z Tomkiem w piątek o 10 na godzinę", true),
        ("Umówię nas z Tomkiem w piątek o 10.00 na godzinę. Dobrze?", true),
        ("Umówię nas z Tomkiem w piątek o godz. 10 na godzinę. Dobrze?", true),
        ("Umówię nas z Tomkiem w piątek o 10... na godzinę.", true),
    ])
    func aLengthCountsInTheSentenceOfTheQuote(_ line: String, _ isSaid: Bool) throws {
        let outcome = try detect(
            [(marta, line)],
            [
                event(
                    "Umówię nas z Tomkiem w piątek", "Spotkanie",
                    [
                        "date": "2026-12-11", "date_phrase": "w piątek", "time": "10:00",
                        "time_phrase": line.contains("godz.")
                            ? "o godz. 10" : line.contains("10.00") ? "o 10.00" : "o 10",
                        "duration_min": 60,
                    ])
            ])
        #expect(outcome.actions.map { $0.content.fields[1].type } == [isSaid ? .timeRange : .dateTime])
    }

    @Test(arguments: [
        ("I waited an hour for the courier. I'll book a call with Tomek on Friday at 10 am.", false),
        ("I'll book a call with Tomek on Friday at 10 a.m. for an hour. Fine?", true),
        ("I'll book a call with Mr. Tomek on Friday at 10 am for an hour. Fine?", true),
    ])
    func aLengthCountsInTheSentenceInEnglish(_ line: String, _ isSaid: Bool) throws {
        let outcome = try detect(
            [(marta, line)],
            [
                event(
                    "I'll book a call", "Call",
                    [
                        "date": "2026-12-11", "date_phrase": "on Friday", "time": "10:00", "time_phrase": "at 10",
                        "duration_min": 60,
                    ])
            ])
        #expect(outcome.actions.map { $0.content.fields[1].type } == [isSaid ? .timeRange : .dateTime])
    }

    /// The dot of "Mr." ends no sentence, also when the hour is in another line.
    @Test func theDotOfATitleEndsNoSentence() throws {
        let outcome = try detect(
            [(tomek, "At 10 works for me."), (marta, "I'll book a call with Mr. Tomek on Friday for an hour.")],
            [
                event(
                    "I'll book a call", "Call",
                    [
                        "date": "2026-12-11", "date_phrase": "on Friday", "time": "10:00", "time_phrase": "At 10",
                        "duration_min": 60,
                    ])
            ])
        #expect(outcome.actions.map { $0.content.fields[1].type } == [.timeRange])
    }

    /// The line that gave the hour is held to the same.
    @Test func aLengthCountsInTheSentenceOfTheHour() throws {
        func type(_ hour: String) throws -> ActionFieldType? {
            try detect(
                [(tomek, hour), (marta, "Umówię nas z Tomkiem w piątek.")],
                [
                    event(
                        "Umówię nas z Tomkiem w piątek", "Spotkanie",
                        ["duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
                ]
            ).actions.first?.content.fields[1].type
        }
        #expect(try type("Dobrze. Może o 10, godzina wystarczy.") == .timeRange)
        #expect(try type("Może o 10. Wczoraj czekałem godzinę.") == .dateTime)
    }

    // MARK: J. What no test held

    /// Words before the first name are for that person, so they go with them.
    @Test func aMentionBeforeTheFirstNameIsForThatPerson() throws {
        let lines = ["Ofertę wyślę w piątek.", "Wyślę ofertę Tomkowi.", "Tomkowi jednak nie wyślę oferty."]
        let back = withdrawal("mail", "Oferta", "Tomkowi jednak nie wyślę oferty", to: ["Tomek"])
        #expect(try recipients(lines, [mail("Ofertę wyślę w piątek", "Oferta"), toTomek], [back]) == [])
    }

    // MARK: Cost

    /// Which cards a withdrawal names was found again for every card, so the time grew with the square of the cards.
    @Test func theCardsOfAWithdrawalAreFoundInLinearTime() throws {
        let names = (0..<20).map { String(UnicodeScalar(UInt8(65 + $0))) + "osobak" }
        try expectLinearTime("cards of one title", 20) { count in
            let offers = (0..<count).map { "Wyślę ofertę numer \($0) " + names.joined(separator: " ") + "." }
            let back = "nie wyślę oferty " + Array(repeating: "ok", count: 100).joined(separator: " ")
            let checker = ActionGuard(
                meeting: ActionGuard.Meeting(
                    date: ActionTestFixtures.day(2026, 12, 9),
                    speakers: [ActionGuard.Speaker(id: "1", label: "Marta", isSelf: true, channel: .mic)],
                    utterances: (offers + [back]).enumerated().map { index, text in
                        ActionGuard.Utterance(id: index + 1, speakerID: "1", speaker: "Marta", text: text)
                    }))
            // Every card has its own two people.
            let kept = checker.check(
                (0..<count).map { index in
                    ActionGuard.Proposal(
                        kind: .mail, quote: "Wyślę ofertę numer \(index)", speaker: "Marta", title: "Oferta",
                        to: [index % 20, (index % 20 + 1 + index / 20) % 20].map { ActionPerson(name: names[$0]) })
                }
            ).kept
            let withdrawal = try #require(checker.withdrawal(kind: .mail, title: "Oferta", quote: back))
            return {
                let outcome = ActionMerger.outcome(of: kept, withdrawing: [withdrawal], reported: [])
                #expect(outcome.actions.isEmpty && outcome.takenBack == count)
            }
        }
    }
}

// MARK: - The third review

/// Somebody who is only mentioned beside a withdrawal or a promise is not whom it is for, and a list of people that
/// could not be read whole leaves the card to the user.
extension ActionsReviewTests {
    // MARK: 1. A withdrawal beside somebody who is only mentioned

    private static let offers = [("Tomek", "Wyślę ofertę Tomkowi."), ("Ola", "Wyślę ofertę Oli.")]
    private static let reports = [("Tomek", "I'll send the report to Tomek."), ("Ola", "I'll send the report to Ola.")]

    /// One mail per promise, then the line that takes something back; who is left on the cards, and whether they ask.
    private func left(
        _ promises: [([String], String)], _ line: String, quote: String? = nil, to: [String]
    ) throws -> [String] {
        let title = promises.contains { $0.1.contains("report") } ? "Report" : "Oferta"
        return try cards(
            promises.map(\.1) + [line],
            promises.map { mail(String($0.1.dropLast()), title, ["to": $0.0]) },
            [withdrawal("mail", title, quote ?? String(line.dropLast()), to: to)], "to")
    }

    /// Two mails, and the withdrawal is for Ola only, whatever the model lists.
    @Test(
        arguments: [
            ("Rozmawiałam z Tomkiem i nie wyślę oferty Oli.", "nie wyślę oferty Oli"),
            ("Rozmawiałam z Tomkiem i nie wyślę oferty Oli.", "Rozmawiałam z Tomkiem i nie wyślę oferty Oli"),
            ("Po rozmowie z Tomkiem nie wyślę oferty Oli.", "nie wyślę oferty Oli"),
            ("I talked to Tomek and I won't send the report to Ola.", "I won't send the report to Ola"),
            ("After talking to Tomek I won't send the report to Ola.", "I won't send the report to Ola"),
        ], [["Ola"], []])
    func aPersonTalkedToKeepsTheirOwnMail(_ said: (line: String, quote: String), _ to: [String]) throws {
        let promises = (said.line.contains("report") ? Self.reports : Self.offers).map { ([$0.0], $0.1) }
        #expect(try left(promises, said.line, quote: said.quote, to: to) == ["Tomek asks"])
    }

    @Test(arguments: [
        ("Wyślę ofertę Tomkowi i Oli.", "Po rozmowie z Tomkiem nie wyślę oferty Oli.", ["Ola"]),
        ("Wyślę ofertę Tomkowi i Oli.", "Po rozmowie z Tomkiem nie wyślę oferty Oli.", []),
        ("I'll send the report to Tomek and Ola.", "After talking to Tomek I won't send the report to Ola.", ["Ola"]),
        ("I'll send the report to Tomek and Ola.", "After talking to Tomek I won't send the report to Ola.", []),
    ])
    func aPersonTalkedToStaysOnTheCard(_ promise: String, _ line: String, _ to: [String]) throws {
        #expect(try left([(["Tomek", "Ola"], promise)], line, to: to) == ["Tomek+Ola asks"])
    }

    /// The mail is for Ola and the words name Tomek beside it. Most likely nothing is left, but no list of words tells
    /// whom it is about, so the card asks. One for both of them asks with its whole list.
    @Test(
        arguments: [
            "Po rozmowie z Tomkiem jednak nie wyślę oferty.", "Rozmawiałam z Tomkiem i jednak nie wyślę oferty.",
            "Zgodnie z ustaleniami z Tomkiem nie wyślę oferty.", "Nie wyślę oferty razem z Tomkiem.",
            "Po rozmowie z Tomkiem i Kubą jednak nie wyślę oferty.", "Po rozmowie z Kubą i Tomkiem nie wyślę oferty.",
            "Obiecałam Tomkowi że nie wyślę oferty.", "Obiecałam Tomkowi, że nie wyślę oferty.",
            "Nie wyślę jednak oferty Tomka.", "Dzięki Tomkowi nie wyślę oferty.",
            "After talking to Tomek I won't send the report.", "I talked to Tomek and I won't send the report.",
            "I talked with Tomek and I won't send the report.", "I spoke to Tomek so I won't send the report.",
            "After speaking to Tomek I won't send the report.", "I've spoken to Tomek and I won't send the report.",
            "I said to Tomek that I won't send the report.", "Thanks to Tomek I won't send the report.",
            "I had to talk to Tomek and I won't send the report.",
            "I had to speak to Tomek and I won't send the report.",
            "I had to say to Tomek that I won't send the report.",
            "I won't talk to Tomek and I won't send the report.", "I won't speak to Tomek, so I won't send the report.",
            "Nie wyślę oferty bo Olę to denerwuje.", "Po rozmowie z Kubą i Olą nie wyślę oferty.",
        ], [["Ola"], []])
    func aPersonTalkedToLeavesAQuestion(_ line: String, _ to: [String]) throws {
        let isEnglish = line.contains("report")
        let promise = isEnglish ? Self.reports[1].1 : Self.offers[1].1
        #expect(try left([(["Ola"], promise)], line, to: to) == ["Ola asks"])
        let both = isEnglish ? "I'll send the report to Tomek and Ola." : "Wyślę ofertę Tomkowi i Oli."
        for list in [["Tomek", "Ola"], []] {
            #expect(try left([(["Tomek", "Ola"], both)], line, to: list) == ["Tomek+Ola asks"], "\(list)")
        }
    }

    /// The words name only somebody without a card. The model does not decide whose promise it was.
    @Test(arguments: [["Ola"], ["Tomek"], []])
    func theModelDoesNotDecideWhenTheWordsNameSomebody(_ to: [String]) throws {
        let line = "Powiedziałam Tomkowi i nie wyślę oferty."
        #expect(try left([(["Ola"], Self.offers[1].1)], line, to: to) == ["Ola asks"])
    }

    private static let listsForNobody: [(to: [String], left: [String])] = [
        (["Tomek", "Ola"], []), ([], []), (["Tomek"], ["Tomek+Ola asks"]), (["Kuba"], ["Tomek+Ola asks"]),
    ]

    /// The list counts when the words name nobody, and then it has to have everybody.
    @Test(arguments: listsForNobody)
    func theModelDecidesWhenTheWordsNameNobody(_ to: [String], _ expected: [String]) throws {
        #expect(
            try left([(["Tomek", "Ola"], "Wyślę ofertę Tomkowi i Oli.")], "Nie wyślę oferty.", to: to) == expected)
    }

    /// The mail is for Tomek, and Ola is named in a case nobody is sent a thing in.
    @Test(arguments: [
        "Po rozmowie z Kubą i Olą nie wyślę oferty.", "Nie wyślę oferty bo Olę to denerwuje.",
    ])
    func anotherCaseIsNoRecipient(_ line: String) throws {
        #expect(try left([(["Tomek"], Self.offers[0].1)], line, to: []) == ["Tomek asks"])
    }

    @Test(arguments: [["Tomek", "Ola"], []])
    func aPersonTalkedToLeavesAQuestionAboutBoth(_ to: [String]) throws {
        let both = ["Tomek", "Ola"]
        #expect(
            try left(
                [(both, "Wyślę ofertę Tomkowi i Oli.")], "Po rozmowie z Tomkiem jednak nie wyślę oferty.", to: to)
                == ["Tomek+Ola asks"])
        #expect(
            try left(
                [(both, "I'll send the report to Tomek and Ola.")], "After talking to Tomek I won't send the report.",
                to: to) == ["Tomek+Ola asks"])
    }

    private static let namedRecipients: [(line: String, left: [String])] = [
        ("Tomkowi nie wyślę oferty.", ["Ola asks"]), ("Do Tomka nie wyślę oferty.", ["Ola asks"]),
        ("Powiem że Tomkowi nie wyślę oferty.", ["Ola asks"]), ("Dzięki, Tomkowi nie wyślę oferty.", ["Ola asks"]),
        // The offer for Tomek, the one he made, or the one about him: the ending does not say it.
        ("Nie wyślę jednak oferty Tomka.", ["Tomek asks", "Ola asks"]),
        ("Oferty od Tomka jednak nie wyślę.", ["Tomek asks", "Ola asks"]),
        ("I won't send the report to Tomek.", ["Ola asks"]),
        ("I won't talk and send the report to Tomek.", ["Ola asks"]),
    ]

    /// The ordinary case beside each rule: here the name is whom it is for.
    @Test(arguments: namedRecipients)
    func theNameOfTheRecipientStillCounts(_ line: String, _ expected: [String]) throws {
        let promises = (line.contains("report") ? Self.reports : Self.offers).map { ([$0.0], $0.1) }
        #expect(try left(promises, line, to: []) == expected)
    }

    private static let severalNames: [(line: String, to: [String], left: [String])] = [
        ("Powiedziałam Tomkowi i dlatego nie wyślę oferty Oli.", ["Ola"], ["Tomek asks"]),
        ("Tomkowi i Oli nie wyślę oferty.", ["Ola"], ["Tomek asks"]),
        ("Tomkowi i Oli nie wyślę oferty.", ["Tomek"], ["Ola asks"]),
        ("Tomkowi i Oli nie wyślę oferty.", ["Tomek", "Ola"], []), ("Tomkowi i Oli nie wyślę oferty.", [], []),
        ("Do Tomka ani do Oli nie wyślę oferty.", ["Tomek"], ["Ola asks"]),
        ("Tomkowi oraz Oli nie wyślę oferty.", ["Ola"], ["Tomek asks"]),
        ("Dla Tomka i dla Oli nie wyślę oferty.", ["Tomek"], ["Ola asks"]),
        // The model lists somebody without a card, and the words do not.
        ("Oli nie wyślę oferty.", ["Kuba"], ["Tomek asks", "Ola asks"]),
    ]

    /// The model's list never makes the words mean fewer people: the card of the one it leaves out asks.
    @Test(arguments: severalNames)
    func theModelsListDoesNotNarrowTheNames(_ line: String, _ to: [String], _ expected: [String]) throws {
        let others = "Kuba dzwonił."
        // Kuba's call comes after the withdrawal, so that only its title and people say whether it asks.
        let lines = Self.offers.map(\.1) + [line, others]
        let offers = Self.offers.map { mail(String($0.1.dropLast()), "Oferta", ["to": [$0.0]]) }
        let kuba = mail("Kuba dzwonił", "Telefon", ["to": ["Kuba"]])
        let back = withdrawal("mail", "Oferta", String(line.dropLast()), to: to)
        #expect(try cards(lines, offers + [kuba], [back], "to").filter { $0 != "Kuba ready" } == expected)
    }

    @Test(
        arguments: [
            "I won't send the report to Tomek and Ola.", "I won't send the report to Tomek or to Ola.",
            "I won't send the report for Tomek and for Ola.",
        ], [(["Ola"], ["Tomek asks"]), (["Tomek"], ["Ola asks"]), (["Tomek", "Ola"], []), ([], [])])
    func aListInEnglishCountsWhole(_ line: String, _ listed: (to: [String], left: [String])) throws {
        #expect(try left(Self.reports.map { ([$0.0], $0.1) }, line, to: listed.to) == listed.left)
    }

    @Test(arguments: [
        "Przeglądu z Tomkiem i z Olą nie umówię.", "I won't schedule the demo with Tomek and with Ola.",
    ])
    func aListOfGuestsCountsWhole(_ line: String) throws {
        let isEnglish = line.contains("demo")
        let promise = isEnglish ? "I'll schedule the demo with Tomek and Ola." : "Umówię przegląd z Tomkiem i Olą."
        let title = isEnglish ? "Demo" : "Przegląd"
        let review = event(String(promise.dropLast()), title, ["participants": ["Tomek", "Ola"]])
        func left(_ to: [String]) throws -> [String] {
            try cards(
                [promise, line], [review], [withdrawal("event", title, String(line.dropLast()), to: to)], "guests")
        }
        #expect(try left([]) == [] && left(["Tomek", "Ola"]) == [])
        #expect(try left(["Ola"]) == ["Tomek+Ola asks"])
    }

    private static let namedGuests: [(line: String, left: [[String]])] = [
        ("Przeglądu z Tomkiem jednak nie umówię.", [["Ola"]]), ("I won't schedule the demo with Tomek.", [["Ola"]]),
        // Somebody else is in the sentence, so the whole list stays and asks.
        ("Po rozmowie z Tomkiem nie umówię przeglądu z Olą.", [["Tomek", "Ola"]]),
        ("Rozmawiałam z Tomkiem i nie umówię przeglądu z Olą.", [["Tomek", "Ola"]]),
        ("After talking with Tomek I won't schedule the demo with Ola.", [["Tomek", "Ola"]]),
        ("I won't schedule the demo and the talk with Tomek.", [["Ola"]]),
    ]

    /// With whom an event is stands after "z" and "with", unless somebody talked to them.
    @Test(arguments: namedGuests)
    func anEventIsWithWhomTheWordsSay(_ line: String, _ expected: [[String]]) throws {
        let promise =
            line.contains("demo") ? "I'll schedule the demo with Tomek and Ola." : "Umówię przegląd z Tomkiem i Olą."
        let title = line.contains("demo") ? "Demo" : "Przegląd"
        let demo = event(String(promise.dropLast()), title, ["participants": ["Tomek", "Ola"]])
        let back = withdrawal("event", title, String(line.dropLast()), to: [String]())
        let cards = try detect([(marta, promise), (marta, line)], [demo], [back]).actions
        #expect(cards.map { $0.names("guests") } == expected)
        #expect(cards.allSatisfy { $0.content.readiness == .needsYou })
    }

    // MARK: 2. A promise made again beside somebody who is only mentioned

    @Test(arguments: [
        ("Rozmawiałam z Olą, wyślę ofertę.", true), ("Po rozmowie z Olą wyślę ofertę.", true),
        ("To ważne dla Oli, więc wyślę ofertę.", true), ("To ważne dla Oli więc wyślę ofertę.", true),
        ("Obiecałam Oli i wyślę ofertę.", true), ("Obiecałam Oli że wyślę ofertę.", true),
        ("Dobra, wyślę ofertę, bo obiecałam Oli.", true), ("Dobra, wyślę ofertę, ale powiem Oli.", true),
        ("Dobra, wyślę ofertę razem z Olą.", true), ("Dobra, wyślę ofertę. Oli.", true),
        ("Dobra, wyślę ofertę, ale Oli zadzwonię jutro.", true),
        ("Tomkowi i Oli wyślę ofertę.", true), ("Dobra, wyślę ofertę, ale Tomkowi.", true),
        // Directly before the words, after them in their clause, or alone in the next one.
        ("Dobra, Oli wyślę ofertę.", false), ("Oli też wyślę ofertę.", false), ("Oli także wyślę ofertę.", false),
        ("Oli również wyślę ofertę.", false), ("Oli jednak wyślę ofertę.", false),
        ("Do Oli wyślę ofertę.", false), ("Dobra, wyślę ofertę jutro rano Oli.", false),
        ("Dobra, wyślę ofertę, tylko Oli.", false), ("Dobra, wyślę ofertę, ale do Oli.", false),
        ("Rozmawiałam z Tomkiem, wyślę ofertę Oli.", false),
    ])
    func onlyANameOfThePromiseSaysWhomItIsFor(_ last: String, _ isAgain: Bool) throws {
        try aLaterPlaceCountsForThePeopleOfTheActionOrNobody(last, isAgain)
    }

    @Test(arguments: [
        ("I talked to Ola, I'll send the report.", true), ("After talking to Ola I'll send the report.", true),
        ("I'll send the report, I promised it to Ola.", true), ("Thanks to Ola I'll send the report.", true),
        ("I'll send the report with Ola.", true), ("To Ola I'll send the report.", false),
        ("I talked to Tomek, I'll send the report to Ola.", false), ("I'll send the report, only to Ola.", false),
    ])
    func onlyANameOfThePromiseSaysWhomItIsForInEnglish(_ last: String, _ isAgain: Bool) throws {
        try aLaterPlaceCountsForThePeopleOfTheActionInEnglish(last, isAgain)
    }

    // MARK: 3. A list that could not be read whole

    private static let lists: [(json: String, names: [String], readiness: ActionReadiness)] = [
        (#"["Kowalski i Wspólnicy", "Ola"]"#, ["Ola"], ActionReadiness.needsYou),
        (#"["Tomek i Ola", "Kuba"]"#, ["Kuba"], .needsYou), (#"[{"name": "Tomek"}, "Ola"]"#, ["Ola"], .needsYou),
        (#"[5, "Ola"]"#, ["Ola"], .needsYou), (#"["Tomek", "Ola"]"#, ["Tomek", "Ola"], .ready),
        (#"["Ola"]"#, ["Ola"], .ready), (#"["Tomek i Ola"]"#, [], .needsYou),
    ]

    @Test(arguments: lists)
    func aListWithAnUnreadableEntryIsNotReady(
        _ json: String, _ names: [String], _ readiness: ActionReadiness
    ) throws {
        let given = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let offer = "Wyślę ofertę do Kowalski i Wspólnicy, Tomkowi, Oli i Kubie."
        let mail = try #require(
            try detect([(marta, offer)], [mail("Wyślę ofertę", "Oferta", ["to": given])]).actions.first)
        #expect(mail.names("to") == names && mail.content.readiness == readiness)

        let line = "Umówię demo w piątek o 10 na godzinę z Kowalski i Wspólnicy, Tomkiem, Olą i Kubą."
        let demo = event(
            "Umówię demo w piątek o 10 na godzinę", "Demo",
            ["participants": given, "duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
        let card = try #require(try detect([(marta, line)], [demo]).actions.first)
        #expect(card.names("guests") == names && card.content.readiness == readiness)
    }

    /// The mark goes where the list goes: to a later mention without a list, and not to one with its own.
    @Test func theMarkOfAnUnreadableEntryFollowsItsList() throws {
        let lines: [(Int64?, String)] = [
            (marta, "Wyślę ofertę Tomkowi i Oli, i Kubie."), (marta, "To wyślę ofertę jutro."),
        ]
        let first = mail("Wyślę ofertę Tomkowi i Oli, i Kubie", "Oferta", ["to": ["Tomek i Ola", "Kuba"]])
        let later = mail("wyślę ofertę jutro", "Oferta")
        #expect(try detect(lines, [first, later]).actions.map(\.content.readiness) == [.needsYou])
        let laterKuba = mail("wyślę ofertę jutro", "Oferta", ["to": ["Kuba"]])
        #expect(try detect(lines, [first, laterKuba]).actions.map(\.content.readiness) == [.ready])
        // The same words with the whole list.
        let whole = mail("Wyślę ofertę Tomkowi i Oli, i Kubie", "Oferta", ["to": ["Tomek", "Ola", "Kuba"]])
        #expect(try detect(lines, [whole, first]).actions.map(\.content.readiness) == [.ready])
        // The guests of an event.
        let demos: [(Int64?, String)] = [
            (marta, "Umówię demo z Tomkiem i Olą, i z Kubą."), (marta, "Umówię demo w piątek o 10 na godzinę."),
        ]
        let guests = event("Umówię demo z Tomkiem i Olą, i z Kubą", "Demo", ["participants": ["Tomek i Ola", "Kuba"]])
        let time = event(
            "Umówię demo w piątek o 10 na godzinę", "Demo",
            ["duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
        #expect(try detect(demos, [guests, time]).actions.map(\.content.readiness) == [.needsYou])
        #expect(try detect(demos, [time]).actions.map(\.content.readiness) == [.ready])
        // A dropped action before it does not move the mark to another card.
        let unsaid = mail("Tego nikt nie powiedział", "Raport", ["to": ["Ola"]])
        let report = mail("wyślę ofertę jutro", "Raport", ["to": ["Ola"]])
        let cards = try detect(lines, [unsaid, first, report]).actions
        #expect(cards.map(\.content.readiness) == [.needsYou, .ready])
    }
}

// MARK: - The fourth review

/// Sentences the rules of the third review read worse than before them, each with the case beside it that must not
/// change.
extension ActionsReviewTests {
    // MARK: 1. A name farther before the promise

    @Test(arguments: [
        "jutro", "dzisiaj", "w piątek", "zaraz", "od razu", "na pewno", "za to", "oczywiście", "już", "też", "i tak",
    ])
    func wordsBetweenTheNameAndThePromiseDoNotPartThem(_ between: String) throws {
        try aLaterPlaceCountsForThePeopleOfTheActionOrNobody("Dobra, Oli \(between) wyślę ofertę.", false)
        try aLaterPlaceCountsForThePeopleOfTheActionOrNobody("Dobra, Tomkowi \(between) wyślę ofertę.", true)
    }

    @Test(arguments: [
        "Obiecałam to Oli i dobra wyślę ofertę.", "To ważne dla Oli więc jutro wyślę ofertę.",
        "Powiem to Oli bo jutro wyślę ofertę.", "To ważne dla Oli dlatego jutro wyślę ofertę.",
        "Obiecałam Oli wczoraj że jutro wyślę ofertę.", "Obiecałam Oli, wyślę ofertę.",
    ])
    func aConjunctionPartsTheNameFromThePromise(_ last: String) throws {
        try aLaterPlaceCountsForThePeopleOfTheActionOrNobody(last, true)
    }

    @Test(arguments: [
        ("I gave my word to Ola and tomorrow I'll send the report.", true),
        ("It matters to Ola so tomorrow I'll send the report.", true),
        ("I wrote to Ola because tomorrow I'll send the report.", true),
        ("I promised to Ola yesterday that I'll send the report.", true),
        ("To Ola tomorrow I'll send the report.", false),
    ])
    func aConjunctionPartsTheNameFromThePromiseInEnglish(_ last: String, _ isAgain: Bool) throws {
        try aLaterPlaceCountsForThePeopleOfTheActionInEnglish(last, isAgain)
    }

    /// The mail taken back stays away beside the one for Ola, as the model answers with the shortest quote.
    @Test func aMailTakenBackDoesNotReturnWithTheWordsForAnother() throws {
        let last = "Za to Oli na pewno wyślę ofertę"
        #expect(
            try recipients(
                ["Wyślę ofertę Tomkowi.", "Tomkowi jednak nie wyślę oferty.", last + "."],
                [mail("Wyślę ofertę", "Oferta", ["to": ["Tomek"]]), mail(last, "Oferta", ["to": ["Ola"]])],
                [withdrawal("mail", "Oferta", "Tomkowi jednak nie wyślę oferty", to: ["Tomek"])]) == [["Ola"]])
    }

    /// A name with a capital letter after the words is no stranger when the meeting knows it.
    @Test func aKnownNameAfterThePromiseIsNoStranger() throws {
        try aLaterPlaceCountsForThePeopleOfTheActionInEnglish("I'll send the report Ola asked for.", true)
        try aLaterPlaceCountsForThePeopleOfTheActionInEnglish("I'll send the report to Kate.", false)
    }

    // MARK: 2. Whom something is shared with

    private static let both = [["Tomek", "Ola"]]

    private static let shared: [(promise: String, line: String, title: String, left: [[String]])] = [
        ("I'll share the report with Tomek and Ola.", "I won't share the report with Tomek.", "Report", [["Ola"]]),
        ("I'll share the report with Tomek and Ola.", "I won't be sharing the report with Tomek.", "Report", [["Ola"]]),
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę się podzielić raportem z Tomkiem.", "Raport", [["Ola"]]),
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem z Tomkiem.", "Raport", [["Ola"]]),
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie będę się dzielić raportem z Tomkiem.", "Raport", [["Ola"]]),
        ("Podzielę się raportem z Tomkiem i Olą.", "Z Tomkiem nie mogę podzielić się raportem.", "Raport", [["Ola"]]),
        // The other verbs that reach somebody "with" or "z".
        (
            "I'll follow up with Tomek and Ola on the offer.", "I won't follow up with Tomek on the offer.", "Offer",
            [["Ola"]]
        ),
        (
            "I'll follow up with Tomek and Ola on the offer.", "I won't be following up with Tomek on the offer.",
            "Offer", [["Ola"]]
        ),
        (
            "I'll get in touch with Tomek and Ola about the offer.", "I won't get in touch with Tomek about the offer.",
            "Offer", [["Ola"]]
        ),
        (
            "Skontaktuję się z Tomkiem i Olą w sprawie oferty.", "Nie będę się kontaktować z Tomkiem w sprawie oferty.",
            "Oferta", [["Ola"]]
        ),
        (
            "Skontaktuję się z Tomkiem i Olą w sprawie oferty.",
            "Nie mogę skontaktować się z Tomkiem w sprawie oferty.", "Oferta", [["Ola"]]
        ),
        // More than one, in every place of the sentence.
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem z Tomkiem, Olą.", "Raport", []),
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem z Tomkiem i z Olą.", "Raport", []),
        ("Podzielę się raportem z Tomkiem i Olą.", "Z Tomkiem i Olą nie mogę podzielić się raportem.", "Raport", []),
        (
            "I'll share the report with Tomek and Ola.", "I won't share the report with Tomek and with Ola.", "Report",
            []
        ),
        // Met, in another statement: nobody can tell that from the name of a recipient.
        ("I'll share the report with Tomek and Ola.", "I won't share the report and I met with Ola.", "Report", both),
        ("I'll share the report with Tomek and Ola.", "I won't share the report, I met with Ola.", "Report", both),
        // Done before.
        (
            "I'll send the offer to Tomek and Ola.", "After the follow-up with Ola I won't send the offer.", "Offer",
            both
        ),
        ("I'll send the offer to Tomek and Ola.", "I got in touch with Ola and I won't send the offer.", "Offer", both),
        ("Wyślę ofertę Tomkowi i Oli.", "Skontaktowałam się z Olą i nie wyślę oferty.", "Oferta", both),
        // Both, also the one without a word before the name.
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem z Tomkiem i Olą.", "Raport", []),
        ("Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem z Olą i Tomkiem.", "Raport", []),
        // Somebody in another statement, or talked to.
        (
            "Podzielę się raportem z Tomkiem i Olą.", "Byłam z Olą i nie mogę podzielić się raportem z Tomkiem.",
            "Raport",
            both
        ),
        (
            "Podzielę się raportem z Tomkiem i Olą.", "Byłam z Olą, nie mogę podzielić się raportem z Tomkiem.",
            "Raport",
            both
        ),
        (
            "I'll share the report with Tomek and Ola.", "I spoke with Ola and I won't share the report with Tomek.",
            "Report", both
        ),
        // Shared before.
        (
            "Wyślę raport Tomkowi i Oli.", "Podzieliłam się wątpliwościami z Olą i nie wyślę raportu.", "Raport", both
        ),
        // The thing is somebody else's.
        (
            "Podzielę się raportem z Tomkiem i Olą.", "Nie mogę podzielić się raportem Tomka z Olą.", "Raport",
            both
        ),
    ]

    @Test(arguments: shared)
    func somethingIsSharedWithItsRecipient(
        _ promise: String, _ line: String, _ title: String, _ left: [[String]]
    ) throws {
        let offer = mail(String(promise.dropLast()), title, ["to": ["Tomek", "Ola"]])
        let back = withdrawal("mail", title, String(line.dropLast()), to: [String]())
        let cards = try detect([(marta, promise), (marta, line)], [offer], [back]).actions
        #expect(cards.map { $0.names("to") } == left && cards.allSatisfy { $0.content.readiness == .needsYou })
    }

    @Test(arguments: [
        ("I'll share the report", "Report", "with Tomek", "I won't share the report", "with Ola"),
        ("I'll follow up", "Offer", "with Tomek", "I won't follow up on the offer", "with Ola"),
        ("Skontaktuję się", "Oferta", "z Tomkiem", "Nie będę się kontaktować w sprawie oferty", "z Olą"),
        ("Dzielę się raportem", "Raport", "z Tomkiem", "Nie będę się dzielić raportem", "z Olą"),
        ("Podzielę się raportem", "Raport", "z Tomkiem", "Nie mogę podzielić się raportem", "z Olą"),
    ])
    func whatIsSharedWithAnotherIsNotThePromiseAgain(
        _ promise: String, _ title: String, _ tomek: String, _ denied: String, _ ola: String
    ) throws {
        let offer = mail(promise, title, ["to": ["Tomek"]])
        let back = withdrawal("mail", title, denied + " " + tomek, to: ["Tomek"])
        let lines = ["\(promise) \(tomek).", "\(denied) \(tomek)."]
        #expect(try recipients(lines + ["\(promise) \(ola)."], [offer], [back]) == [])
        #expect(try recipients(lines + ["\(promise) \(tomek)."], [offer], [back]) == [["Tomek"]])
    }

    // MARK: 3. An event that is the talk itself

    private static let talks: [(promise: String, line: String, title: String, left: [[String]])] = [
        ("I'll talk to Tomek and Ola on Friday.", "I won't talk to Tomek.", "Talk", [["Ola"]]),
        ("I'll talk to Tomek and Ola on Friday.", "I will not talk to Tomek.", "Talk", [["Ola"]]),
        ("I'll talk to Tomek and Ola on Friday.", "I won't be talking to Tomek.", "Talk", [["Ola"]]),
        (
            "I'll speak with Tomek and Ola about the budget.", "I won't speak with Tomek about the budget.", "Budget",
            [["Ola"]]
        ),
        (
            "I'll speak with Tomek and Ola about the budget.", "I won't be speaking with Tomek about the budget.",
            "Budget", [["Ola"]]
        ),
        ("Będę rozmawiać z Tomkiem i Olą o budżecie.", "Nie będę rozmawiać z Tomkiem o budżecie.", "Budżet", [["Ola"]]),
        (
            "I'll speak with Tomek and Ola about the budget.", "I'm not going to talk to Tomek about the budget.",
            "Budget", [["Ola"]]
        ),
        ("Będę rozmawiać z Tomkiem i Olą o budżecie.", "Nie mogę rozmawiać z Tomkiem o budżecie.", "Budżet", [["Ola"]]),
        // Somebody talked to them, and nobody can tell whether it is about them.
        (
            "I'll schedule the demo with Tomek and Ola.", "I won't schedule the demo after talking to Tomek.", "Demo",
            both
        ),
        (
            "I'll schedule the demo with Tomek and Ola.",
            "I'm not sure, talking to Tomek helped and I won't schedule the demo.",
            "Demo", both
        ),
        (
            "I'll schedule the demo with Tomek and Ola.",
            "I was not sure so talking to Tomek helped and I won't schedule the demo.", "Demo", both
        ),
        (
            "I'll schedule the demo with Tomek and Ola.", "I had to talk to Tomek and I won't schedule the demo.",
            "Demo", both
        ),
        (
            "I'll schedule the demo with Tomek and Ola.",
            "I will not wait and after talking to Tomek I won't schedule the demo.", "Demo",
            both
        ),
        (
            "Umówię przegląd z Tomkiem i Olą.", "Skończyłam rozmawiać z Tomkiem i przeglądu nie umówię.", "Przegląd",
            both
        ),
        // The comma parts the talk from the name.
        (
            "Umówię przegląd z Tomkiem i Olą.", "Skończyłam rozmawiać, z Tomkiem przeglądu nie umówię.", "Przegląd",
            [["Ola"]]
        ),
    ]

    @Test(arguments: talks)
    func anEventCanBeTheTalkItself(_ promise: String, _ line: String, _ title: String, _ left: [[String]]) throws {
        let talk = event(String(promise.dropLast()), title, ["participants": ["Tomek", "Ola"]])
        let back = withdrawal("event", title, String(line.dropLast()), to: [String]())
        let cards = try detect([(marta, promise), (marta, line)], [talk], [back]).actions
        #expect(cards.map { $0.names("guests") } == left && cards.allSatisfy { $0.content.readiness == .needsYou })
    }

    /// A mail is no talk, whoever is or is not talked to.
    @Test func aTalkThatIsDeniedLeavesAQuestion() throws {
        #expect(
            try left([(["Ola"], Self.reports[1].1)], "I won't talk to Tomek and I won't send the report.", to: [])
                == ["Ola asks"])
    }

    /// The quote can begin after "I'll", and the English "I" is no "i".
    @Test func theEnglishPronounDoesNotPartTheNameFromThePromise() {
        func names(_ text: String) -> Set<Int> {
            let words = text.split(separator: " ").enumerated().map { index, word in
                ActionNames.Word(
                    text: word.lowercased(), written: word.lowercased(), isCapitalised: word.first?.isUppercase == true,
                    startsClause: index == 0)
            }
            return ActionNames(words: words, isEnglish: true, kind: .mail)
                .recipients(among: [["ola"]], ofPromise: words.count - 3..<words.count)
        }
        #expect(names("To Ola tomorrow I ll send the report") == [0])
        #expect(names("To Ola and I ll send the report") == [])
    }

    /// The clause after a promise may be nothing but names, with any word of a list between them.
    @Test(arguments: [
        ("wyślę ofertę, Tomkowi i Oli", ActionKind.mail), ("wyślę ofertę, Tomkowi oraz Oli", .mail),
        ("wyślę ofertę, ani Tomkowi ani Oli", .mail), ("I'll send it, to Tomek and Ola", .mail),
        ("I'll send it, to Tomek or Ola", .mail), ("I'll send it, for Tomek and for Ola", .mail),
        ("I'll plan it, with Tomek and with Ola", .event),
    ])
    func aClauseOfNamesAfterAPromiseSaysWhomItIsFor(_ text: String, _ kind: ActionKind) {
        var (words, startsClause): ([ActionNames.Word], Bool) = ([], true)
        for part in text.split(separator: " ") {
            let written = part.trimmingCharacters(in: .punctuationCharacters)
            words.append(
                .init(
                    text: ActionText.fold(written), written: written.lowercased(),
                    isCapitalised: ActionNames.isCapitalised(written), startsClause: startsClause))
            startsClause = part.hasSuffix(",")
        }
        let end = words.lastIndex { $0.startsClause } ?? 0
        func people(_ words: [ActionNames.Word]) -> Set<Int> {
            ActionNames(words: words, isEnglish: text.hasPrefix("I"), kind: kind)
                .recipients(among: [["tomek"], ["ola"]], ofPromise: 0..<end)
        }
        #expect(people(words) == [0, 1])
        // With anything else in it the clause says something of its own.
        let more = ActionNames.Word(text: "jutro", written: "jutro", isCapitalised: false, startsClause: false)
        #expect(people(words + [more]) == [])
    }

    /// A name that looks like the verb is still a name.
    @Test func aNameThatLooksLikeSharingIsRead() {
        let names = ActionNames(
            words: [.init(text: "podziel", written: "podziel", isCapitalised: true, startsClause: true)],
            isEnglish: false, kind: .mail)
        #expect(names.recipients(among: [["podziel"]]).isEmpty)
    }

    @Test(arguments: [
        ("I'll talk", "to Tomek", "to Ola", "I won't talk to Tomek", "Talk"),
        ("I will talk", "to Tomek", "to Ola", "I won't talk to Tomek", "Talk"),
        ("Będę rozmawiać", "z Tomkiem", "z Olą", "Nie będę rozmawiać z Tomkiem o budżecie", "Budżet"),
    ])
    func aTalkWithAnotherIsNotThePromiseAgain(
        _ promise: String, _ tomek: String, _ ola: String, _ denied: String, _ title: String
    ) throws {
        let talk = event(promise, title, ["participants": ["Tomek"]])
        let back = withdrawal("event", title, denied, to: ["Tomek"])
        func guests(_ last: String) throws -> [[String]] {
            let lines = ["\(promise) \(tomek).", denied + ".", last + "."].map { (Optional(marta), $0) }
            return try detect(lines, [talk], [back]).actions.map { $0.names("guests") }
        }
        #expect(try guests("\(promise) \(ola)") == [])
        #expect(try guests("\(promise) \(tomek)") == [["Tomek"]])
    }
}

// MARK: - The fifth review

/// When the words do not say for whom it is, the card asks instead of being ready, and is not lost.
extension ActionsReviewTests {
    private static let demoWithBoth = "Umówię demo z Tomkiem i Olą w piątek o 10 na godzinę."

    /// Who the mail is for and whether it is ready, after "Wyślę ofertę Tomkowi" was taken back and `last` was said.
    private func again(_ last: String, then more: [String] = [], _ later: [[String: Any]] = []) throws -> [String] {
        let isEnglish = last.contains("report")
        let lines =
            isEnglish
            ? ["I'll send the report to Tomek.", "I won't send the report to Tomek."]
            : ["Wyślę ofertę Tomkowi.", "Tomkowi jednak nie wyślę oferty."]
        let title = isEnglish ? "Report" : "Oferta"
        let promise = mail(isEnglish ? "I'll send the report" : "wyślę ofertę", title, ["to": ["Tomek"]])
        let back = withdrawal("mail", title, String(lines[1].dropLast()), to: ["Tomek"])
        return try cards((lines + [last] + more), [promise] + later, [back], "to")
    }

    private func cards(
        _ lines: [String], _ actions: [[String: Any]], _ withdrawals: [[String: Any]], _ field: String
    ) throws -> [String] {
        try detect(lines.map { (marta, $0) }, actions, withdrawals).actions.map {
            let isReady = $0.content.readiness == .ready && !$0.content.flags.asksAboutMergedPeople
            return $0.names(field).joined(separator: "+") + (isReady ? " ready" : " asks")
        }
    }

    // MARK: 1. Promised again beside another name

    @Test(arguments: [
        // After a comma.
        ("Dobra, wyślę ofertę, tym razem Oli.", ["Tomek asks"]), ("Dobra, wyślę ofertę, ale już Oli.", ["Tomek asks"]),
        ("Dobra, wyślę ofertę, czyli dla Oli.", ["Tomek asks"]),
        ("I'll send the report, maybe to Ola.", ["Tomek asks"]),
        ("I'll send the report, but this time to Ola.", ["Tomek asks"]),
        // Whose offer it is says nothing about who gets it.
        ("Dobra, wyślę ofertę Tomka, tym razem Oli.", ["Tomek asks"]),
        // Before one.
        ("Co do Oli, wyślę ofertę.", ["Tomek asks"]), ("Oli, tak jak prosiła, wyślę ofertę.", ["Tomek asks"]),
        ("As for Ola, I'll send the report.", ["Tomek asks"]), ("With Ola, I'll send the report.", ["Tomek asks"]),
        // Kuba is nobody the meeting knows.
        ("Oli i Kubie jutro wyślę ofertę.", ["Tomek asks"]),
        // The words of the promise themselves say it.
        ("Dobra, Oli jutro wyślę ofertę.", []), ("Dobra, wyślę ofertę, ale Oli.", []),
        // Tomek is named, but not beside the promise, or nobody is.
        ("Dobra, wyślę ofertę, tym razem Tomkowi.", ["Tomek asks"]), ("Co do Tomka, wyślę ofertę.", ["Tomek asks"]),
        ("As for Tomek, I'll send the report.", ["Tomek asks"]), ("Dobra, wyślę ofertę.", ["Tomek asks"]),
        ("Co do Oli, Tomkowi wyślę ofertę.", ["Tomek asks"]), ("Powiem Oli. Wyślę ofertę.", ["Tomek asks"]),
        // Beside it, with nobody else in the sentence.
        ("Dobra, wyślę ofertę Tomkowi.", ["Tomek asks"]), ("Tomkowi wyślę ofertę.", ["Tomek asks"]),
        ("Dobra, wyślę ofertę do Tomka.", ["Tomek asks"]), ("Powiem Oli. Wyślę ofertę Tomkowi.", ["Tomek asks"]),
        ("Okay, I'll send the report to Tomek.", ["Tomek asks"]), ("To Tomek I'll send the report.", ["Tomek asks"]),
        // The price of asking.
        ("To ważne dla Oli, więc wyślę ofertę.", ["Tomek asks"]), ("Ola prosiła, więc wyślę ofertę.", ["Tomek asks"]),
        ("Po rozmowie z Olą, wyślę ofertę.", ["Tomek asks"]),
    ])
    func aPromiseAgainBesideAnotherNameAsks(_ last: String, _ expected: [String]) throws {
        #expect(try again(last) == expected)
    }

    /// The mail for Ola is another card with the same title, and the withdrawal names Tomek: both ask.
    @Test func aPromiseAgainForAnotherLeavesBothAsking() throws {
        let last = "Dobra, wyślę ofertę, tym razem Oli"
        #expect(try again(last + ".", [mail(last, "Oferta", ["to": ["Ola"]])]) == ["Tomek asks", "Ola asks"])
    }

    /// A later promise without a name takes over the people and the question; one with the name answers it.
    @Test func theQuestionGoesWithThePeople() throws {
        let last = "Co do Oli, wyślę ofertę."
        let open = mail("Ofertę wyślę w piątek", "Oferta")
        #expect(try again(last, then: ["Ofertę wyślę w piątek."], [open]) == ["Tomek asks"])
        let named = mail("Ofertę wyślę Tomkowi w piątek", "Oferta", ["to": ["Tomek"]])
        #expect(try again(last, then: ["Ofertę wyślę Tomkowi w piątek."], [named]) == ["Tomek asks"])
    }

    @Test(arguments: [
        ("Umówię demo, tym razem z Olą.", ["Tomek asks"]), ("Co do Oli, umówię demo.", ["Tomek asks"]),
        ("Umówię demo, tym razem z Tomkiem.", ["Tomek asks"]), ("Dobra, umówię demo.", ["Tomek asks"]),
        ("Dobra, umówię demo z Tomkiem.", ["Tomek asks"]), ("Z Tomkiem umówię demo.", ["Tomek asks"]),
    ])
    func anEventAgainBesideAnotherNameAsks(_ last: String, _ expected: [String]) throws {
        let first = event("Umówię demo w piątek o 10 na godzinę z Tomkiem", "Demo", Self.hour(["Tomek"]))
        let short = event("umówię demo", "Demo", Self.hour(["Tomek"]))
        let back = withdrawal("event", "Demo", "Nie umówię demo z Tomkiem", to: ["Tomek"])
        // The time is in the sentence the quote moves to.
        let line = String(last.dropLast()) + " w piątek o 10 na godzinę."
        #expect(
            try cards(
                ["Umówię demo w piątek o 10 na godzinę z Tomkiem.", "Nie umówię demo z Tomkiem.", line], [short],
                [back], "guests") == expected)
        #expect(
            try cards(["Umówię demo w piątek o 10 na godzinę z Tomkiem."], [first], [], "guests") == ["Tomek ready"])
    }

    @Test func theQuestionGoesWithTheGuests() throws {
        let hour = " w piątek o 10 na godzinę"
        let lines = ["Umówię demo\(hour) z Tomkiem.", "Nie umówię demo z Tomkiem.", "Co do Oli, umówię demo\(hour)."]
        let first = event("umówię demo", "Demo", Self.hour(["Tomek"]))
        let back = withdrawal("event", "Demo", "Nie umówię demo z Tomkiem", to: ["Tomek"])
        func guests(_ later: String, _ who: [String]) throws -> [String] {
            let again = event(later, "Demo", Self.hour(who))
            return try cards(lines + [later + "."], [first, again], [back], "guests")
        }
        #expect(try guests("To demo umówię" + hour, []) == ["Tomek asks"])
        #expect(try guests("To demo z Tomkiem umówię" + hour, ["Tomek"]) == ["Tomek asks"])
    }

    /// Also an event without guests.
    @Test func anEventForNobodyAgainAsks() throws {
        let demo = event("umówię demo w piątek o 10 na godzinę", "Demo", Self.hour([]))
        let lines = [
            "Umówię demo w piątek o 10 na godzinę.", "Nie umówię demo.",
            "Co do Oli, umówię demo w piątek o 10 na godzinę.",
        ]
        #expect(try cards(lines, [demo], [withdrawal("event", "Demo", "Nie umówię demo")], "guests") == [" asks"])
    }

    private static func hour(_ guests: [String]) -> [String: Any] {
        ["participants": guests, "duration_min": 60].merging(fridayAtTen as [String: Any]) { $1 }
    }

    /// A ticket its speaker does herself.
    @Test func aTicketAgainBesideAnotherNameAsks() throws {
        func left(_ last: String) throws -> [String] {
            let ticket = Fixture.action("task", "jira", "sama założę ticket", title: "Eksport", ["assignee": "Marta"])
            let back = withdrawal("task", "Eksport", "Nie założę ticketu na eksport")
            let lines = ["Na eksport sama założę ticket.", "Nie założę ticketu na eksport.", last]
            return try cards(lines, [ticket], [back], "assignee")
        }
        #expect(try left("Co do Oli, sama założę ticket.") == ["Marta asks"])
        // "Sama" names nobody beside the promise either.
        #expect(try left("Dobra, sama założę ticket.") == ["Marta asks"])
    }

    // MARK: 2. Taken off by a name the quote does not have

    private static let beside: [(promise: String, title: String, before: String, quote: String)] = [
        ("I'll share the report with Tomek and Ola.", "Report", "After meeting with Tomek", "I won't share the report"),
        (
            "Podzielę się raportem z Tomkiem i Olą.", "Raport", "Po spotkaniu z Tomkiem",
            "nie mogę podzielić się raportem"
        ),
        ("Wyślę ofertę Tomkowi i Oli.", "Oferta", "Dzwoniłam do Tomka i", "nie wyślę oferty"),
        (demoWithBoth, "Demo", "I didn't talk to Tomek so", "I won't schedule the demo"),
        (demoWithBoth, "Demo", "Nie mogę rozmawiać z Tomkiem i", "nie umówię demo"),
    ]

    /// Nobody can tell whether it is Tomek who is taken off or only somebody the speaker met: the rest asks.
    @Test(arguments: beside, [["Tomek", "Ola"], []])
    func whoIsTakenOffByTheWordsAroundTheQuoteLeavesAQuestion(
        _ said: (promise: String, title: String, before: String, quote: String), _ to: [String]
    ) throws {
        let isEvent = said.title == "Demo"
        let quote = String(said.promise.dropLast())
        let promise =
            isEvent
            ? event(quote, said.title, Self.hour(["Tomek", "Ola"])) : mail(quote, said.title, ["to": ["Tomek", "Ola"]])
        func left(_ back: String) throws -> [String] {
            try cards(
                [said.promise, "\(said.before) \(said.quote)."], [promise],
                [withdrawal(isEvent ? "event" : "mail", said.title, back, to: to)], isEvent ? "guests" : "to")
        }
        #expect(try left(said.quote) == ["Ola asks"])
    }

    @Test(arguments: [["Tomek"], []])
    func whoIsTakenOffByTheQuoteItselfLeavesTheRestAsking(_ to: [String]) throws {
        let both = ["to": ["Tomek", "Ola"]]
        func offer(_ line: String, _ quote: String, _ who: [String]) throws -> [String] {
            try cards(
                ["Wyślę ofertę Tomkowi i Oli.", line], [mail("Wyślę ofertę Tomkowi i Oli", "Oferta", both)],
                [withdrawal("mail", "Oferta", quote, to: who)], "to")
        }
        #expect(
            try offer("Tomkowi jednak nie wyślę oferty.", "Tomkowi jednak nie wyślę oferty", to) == ["Ola asks"])
        // The same words with the short quote.
        #expect(try offer("Tomkowi jednak nie wyślę oferty.", "nie wyślę oferty", to) == ["Ola asks"])
        #expect(try offer("Nie wyślę oferty.", "Nie wyślę oferty", []) == [])
        #expect(
            try offer("Rozmawiałam z Tomkiem i nie wyślę oferty.", "nie wyślę oferty", []) == ["Tomek+Ola asks"])
        let demo = event(String(Self.demoWithBoth.dropLast()), "Demo", Self.hour(["Tomek", "Ola"]))
        #expect(
            try cards(
                [Self.demoWithBoth, "Nie umówię demo z Tomkiem."], [demo],
                [withdrawal("event", "Demo", "Nie umówię demo z Tomkiem", to: to)], "guests") == ["Ola asks"])
    }

    /// Of two taken off, one is only in the words around the quote, or both are in it: whoever is left asks.
    @Test func whoIsLeftOfThreeAsks() throws {
        let line = "Wyślę ofertę Tomkowi, Oli i Kubie."
        let promise = mail("Wyślę ofertę Tomkowi, Oli i Kubie", "Oferta", ["to": ["Tomek", "Ola", "Kuba"]])
        func left(_ quote: String) throws -> [String] {
            try cards(
                [line, "Tomkowi i Oli jednak nie wyślę oferty."], [promise],
                [withdrawal("mail", "Oferta", quote, to: [String]())], "to")
        }
        #expect(try left("Tomkowi i Oli jednak nie wyślę oferty") == ["Kuba asks"])
        #expect(try left("Oli jednak nie wyślę oferty") == ["Kuba asks"])
    }

    // MARK: 3. Long clauses

    @Test func longClausesAreReadOnTheirOwnThread() {
        #expect(OwnThreadTrait.isCurrent)
    }

    /// Names and verbs that share, in one clause of 20,000 words. Looked for again at every name, the verbs of a clause
    /// this long take minutes.
    @Test(arguments: [
        "Tomkowi i Oli ", "z Tomkiem i z Olą ", "podzielę się z Tomkiem ", "Tomkowi Oli Tomkowi Oli rozmawiać ",
    ])
    func aLongClauseIsReadOnce(_ piece: String) throws {
        let count = piece.split(separator: " ").count
        let filler = String(repeating: piece, count: 20_000 / count)
        let offer = mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        let elapsed = try ownTime {
            _ = try detect(
                [(marta, "Wyślę ofertę Tomkowi."), (marta, filler + "nie wyślę oferty")], [offer],
                [withdrawal("mail", "Oferta", "nie wyślę oferty", to: [String]())])
        }
        #expect(elapsed < .seconds(20), "\(piece)")
    }
}

// MARK: - The sixth review

/// Two more sentences that leave open for whom it is: somebody else is mentioned, and a withdrawal no rule of the words
/// reads, although it names somebody of the card.
extension ActionsReviewTests {
    // MARK: 1. Somebody else is mentioned

    /// The mail for `person` was taken back, and `last` promises it again in the same words.
    private func againFor(_ person: String, _ dative: String, _ last: String) throws -> [String] {
        let isEnglish = last.contains("report")
        let (title, quote) = isEnglish ? ("Report", "I'll send the report") : ("Oferta", "wyślę ofertę")
        let lines =
            isEnglish
            ? ["I'll send the report to \(dative).", "I won't send the report to \(dative)."]
            : ["Wyślę ofertę \(dative).", "Nie wyślę oferty \(dative)."]
        let back = withdrawal("mail", title, String(lines[1].dropLast()), to: [person])
        return try cards(lines + [last], [mail(quote, title, ["to": [person]])], [back], "to")
    }

    /// What points to Ola has no end of forms, so none is read: that she is mentioned, and Tomek is not, is enough.
    @Test(arguments: [
        "Rozmawiałam z Olą, jej wyślę ofertę.", "Rozmawiałam z Olą, która czeka, wyślę ofertę.",
        "Rozmawiałam z Olą i właśnie tej osobie wyślę ofertę.", "Rozmawiałam z Olą, wyślę ofertę na jej adres.",
        "I talked to Ola, she needs it, so I'll send the report.",
        "I talked to Ola, I'll send the report to their office.",
        // Before and after the words, and by another role than whom it is for.
        "Od Oli mam dane, wyślę ofertę.", "Wyślę ofertę po rozmowie z Olą.", "Ola is back, I'll send the report.",
        // It may still be for Tomek: the price of asking.
        "Rozmawiałam z Olą, wyślę ofertę.", "I talked to Ola on Monday, I'll send the report.",
        // Tomek is only mentioned, and it is for Ola.
        "Rozmawiałam z Tomkiem i z nim ustalone, wyślę ofertę, tym razem Oli.",
        "With Ola, as I told Tomek, I'll send the report.",
    ])
    func somebodyElseMentionedAsks(_ last: String) throws {
        #expect(try againFor("Tomek", last.contains("report") ? "Tomek" : "Tomkowi", last) == ["Tomek asks"])
    }

    /// Tomek is only pointed to, or nobody is. What points to him has no end of forms either.
    @Test(arguments: [
        // It is Tomek, also beside Ola, or nobody is there.
        "Rozmawiałam z Tomkiem, jemu wyślę ofertę.", "Rozmawiałam z Olą i z Tomkiem, jemu wyślę ofertę.",
        "I talked to Tomek, he needs it, so I'll send the report.", "Dobra, do niego mailem wyślę ofertę.",
        "Okay, I'll send the report to him.", "Dobra, on czeka, wyślę ofertę.",
        // In another sentence.
        "Rozmawiałam z Olą. Jej powiem jutro. Wyślę ofertę.", "I talked to Ola. She is fine. I'll send the report.",
    ])
    func aPromiseAgainWithoutItsRecipientAsks(_ last: String) throws {
        #expect(try againFor("Tomek", last.contains("report") ? "Tomek" : "Tomkowi", last) == ["Tomek asks"])
    }

    /// Only a promise that was taken back and made again is asked about.
    @Test func somebodyElseMentionedBesideAFirstPromiseIsNoQuestion() throws {
        let offer = mail("wyślę ofertę", "Oferta", ["to": ["Tomek"]])
        let lines = ["Tomek czeka na ofertę.", "Rozmawiałam z Olą, wyślę ofertę."]
        #expect(try cards(lines, [offer], [], "to") == ["Tomek ready"])
    }

    /// The card can say why it asks (`ActionFlags.withdrawalReported`, also after it is stored: `ActionsStoreTests`).
    @Test func theQuestionSaysThatItWasTakenBack() throws {
        let offer = mail("wyślę ofertę", "Oferta", ["to": ["Tomek"]])
        let demo = event(
            "umówię demo w piątek o 10 na godzinę", "Demo",
            ["participants": ["Tomek"], "duration_min": 60].merging(Self.fridayAtTen) { $1 })
        let note = mail("Wyślę notatkę Oli", "Notatka", ["to": ["Ola"]])
        func questions(
            _ lines: [String], _ actions: [[String: Any]], _ back: [[String: Any]]
        ) throws -> [String: ActionGuard.Question] {
            let outcome = try detect(lines.map { (marta, $0) }, actions, back)
            let reported = outcome.actions.indices.filter { outcome.actions[$0].content.flags.withdrawalReported }
            #expect(reported == outcome.questions.keys.sorted())
            return Dictionary(uniqueKeysWithValues: outcome.questions.map { (outcome.actions[$0].content.title, $1) })
        }
        let lines = ["Wyślę ofertę Tomkowi.", "Nie wyślę oferty Tomkowi.", "Wyślę notatkę Oli."]
        let back = withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi", to: ["Tomek"])
        #expect(
            try questions(lines + ["Rozmawiałam z Olą, wyślę ofertę."], [note, offer], [back])
                == ["Oferta": .withdrawalReported])
        #expect(
            try questions(lines + ["Dobra, wyślę ofertę."], [note, offer], [back])
                == ["Oferta": .withdrawalReported])
        // A later mention for nobody takes the people over, and what is asked about them.
        #expect(
            try questions(
                lines + ["Rozmawiałam z Olą, wyślę ofertę.", "Ofertę wyślę jutro."],
                [offer, mail("Ofertę wyślę jutro", "Oferta", ["to": [String]()])], [back])
                == ["Oferta": .withdrawalReported])
        #expect(
            try questions(
                [
                    "Tomek, umówię demo w piątek o 10 na godzinę.", "Nie umówię demo z Tomkiem.",
                    "Rozmawiałam z Olą, umówię demo w piątek o 10 na godzinę.",
                ], [demo], [withdrawal("event", "Demo", "Nie umówię demo z Tomkiem", to: ["Tomek"])])
                == ["Demo": .withdrawalReported])
        #expect(
            try questions(
                [
                    "Tomek, umówię demo w piątek o 10 na godzinę.", "Nie umówię demo z Tomkiem.",
                    "Rozmawiałam z Olą, umówię demo w piątek o 10 na godzinę.", "Demo zapiszę w kalendarzu.",
                ], [demo, event("Demo zapiszę w kalendarzu", "Demo")],
                [withdrawal("event", "Demo", "Nie umówię demo z Tomkiem", to: ["Tomek"])])
                == ["Demo": .withdrawalReported])
        #expect(
            try questions(
                ["Wyślę ofertę Tomkowi i Oli.", "Nie wyślę oferty Tomkowi i Oli.", "Rozmawiałam z Olą, wyślę ofertę."],
                [mail("wyślę ofertę", "Oferta", ["to": ["Tomek", "Ola"]]), offer],
                [withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi i Oli", to: ["Tomek", "Ola"])])
                == ["Oferta": .withdrawalReported])
        // It asks for another reason: nobody can read one of the names.
        let unread = mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek", 7] as [Any]])
        #expect(try questions(["Wyślę ofertę Tomkowi."], [unread], []) == [:])
    }

    // MARK: 2. A withdrawal no rule reads

    private static let otherVerbs: [(promise: String, title: String, line: String)] = [
        ("Skonsultuję ofertę z Tomkiem i Olą mailem.", "Oferta", "Nie będę konsultować oferty z Tomkiem."),
        ("Uzgodnię ofertę mailem z Tomkiem i Olą.", "Oferta", "Nie mogę uzgodnić oferty z Tomkiem."),
        ("I'll discuss the offer with Tomek and Ola by email.", "Offer", "I won't discuss the offer with Tomek."),
        ("I'll check in with Tomek and Ola on the offer.", "Offer", "I won't check in with Tomek on the offer."),
    ]

    private func afterOtherVerb(
        _ said: (promise: String, title: String, line: String), to: [String], then more: [String] = [],
        _ later: [[String: Any]] = []
    ) throws -> [String] {
        let both = mail(String(said.promise.dropLast()), said.title, ["to": ["Tomek", "Ola"]])
        let back = withdrawal("mail", said.title, String(said.line.dropLast()), to: to)
        return try cards([said.promise, said.line] + more, [both] + later, [back], "to")
    }

    /// The words and the model both name Tomek, and only the verb is not known: nobody is taken off, and the card asks.
    @Test(arguments: otherVerbs)
    func aWithdrawalWithAnotherVerbLeavesAQuestion(_ said: (promise: String, title: String, line: String)) throws {
        #expect(try afterOtherVerb(said, to: ["Tomek"]) == ["Tomek+Ola asks"])
        // Whomever the model names.
        #expect(try afterOtherVerb(said, to: ["Ola"]) == ["Tomek+Ola asks"])
        #expect(try afterOtherVerb(said, to: []) == ["Tomek+Ola asks"])
    }

    /// The model lists fewer people than the card has, and the words say nothing about it.
    @Test func aWithdrawalWhoseWordsNameNobodyOfTheCardLeavesAQuestion() throws {
        let offer = ("Wyślę ofertę Tomkowi i Oli.", "Oferta", "Nie wyślę oferty.")
        #expect(try afterOtherVerb(offer, to: ["Tomek"]) == ["Tomek+Ola asks"])
    }

    /// What is promised after it asks as well, and before it one that asks has taken nothing back.
    @Test func aPromiseAfterTheQuestionAsksToo() throws {
        let later = mail("Wyślę tę ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"]])
        #expect(
            try afterOtherVerb(
                Self.otherVerbs[0], to: ["Tomek"], then: ["Wyślę tę ofertę Tomkowi i Oli."], [later])
                == ["Tomek+Ola asks"])
        let said = Self.otherVerbs[0]
        let outcome = try detect(
            [(marta, said.promise), (marta, said.line)],
            [mail(String(said.promise.dropLast()), said.title, ["to": ["Tomek", "Ola"]])],
            [withdrawal("mail", said.title, String(said.line.dropLast()), to: ["Tomek"])])
        #expect(outcome.counts.idleWithdrawals == 1 && outcome.counts.takenBack == 0)
    }
}

// MARK: - The seventh review

extension ActionsReviewTests {
    // MARK: 1. Whom the thing is for, beside the one who is taken off

    private static let forAnother: [(promise: String, title: String, line: String)] = [
        ("Wyślę ofertę Tomkowi i Oli.", "Oferta", "Nie będę omawiać z Tomkiem oferty dla Oli."),
        ("Wyślę ofertę Tomkowi i Oli.", "Oferta", "Z Tomkiem nie będę ustalać oferty dla Oli."),
        ("I'll send the offer to Tomek and Ola.", "Offer", "I won't discuss the offer for Ola with Tomek."),
    ]

    /// "Dla Oli" is the only name a rule reads, but the words deny what is done with Tomek: nobody is taken off, and the
    /// card asks, whomever the model names.
    @Test(arguments: forAnother)
    func whomTheThingIsForIsNotTakenOffAlone(_ said: (promise: String, title: String, line: String)) throws {
        for to in [["Tomek"], [], ["Tomek", "Ola"], ["Ola"]] {
            #expect(try afterOtherVerb(said, to: to) == ["Tomek+Ola asks"], "\(to)")
        }
    }

    @Test func aWithdrawalForWhomTheThingIsTakesThemOff() throws {
        func left(_ line: String, to: [String] = ["Ola"]) throws -> [String] {
            try afterOtherVerb(("Wyślę ofertę Tomkowi i Oli.", "Oferta", line), to: to)
        }
        // Nobody who stays is mentioned.
        #expect(try left("Nie wyślę oferty dla Oli.") == ["Tomek asks"])
        // Nobody stays.
        #expect(try left("Nie wyślę oferty dla Oli i dla Tomka.", to: []) == [])
        // The one who stays is mentioned.
        #expect(try left("Rozmawiałam z Tomkiem i nie wyślę oferty Oli.") == ["Tomek+Ola asks"])
    }

    @Test func aQuestionAboutWhomTheThingIsForTakesNothingBack() throws {
        let said = Self.forAnother[0]
        let outcome = try detect(
            [(marta, said.promise), (marta, said.line)],
            [mail(String(said.promise.dropLast()), said.title, ["to": ["Tomek", "Ola"]])],
            [withdrawal("mail", said.title, String(said.line.dropLast()), to: ["Tomek"])])
        #expect(outcome.counts.idleWithdrawals == 1 && outcome.counts.takenBack == 0)
        // Both are still on the card for the next one.
        let next = "Nie wyślę oferty Oli."
        let left = try cards(
            [said.promise, said.line, next],
            [mail(String(said.promise.dropLast()), said.title, ["to": ["Tomek", "Ola"]])],
            [(said.line, "Tomek"), (next, "Ola")].map {
                withdrawal("mail", said.title, String($0.0.dropLast()), to: [$0.1])
            }, "to")
        #expect(left == ["Tomek asks"])
    }

    // MARK: 2. The question of a withdrawal no rule reads

    /// The quote is short, and only the rest of its clause names Tomek.
    @Test func aShortQuoteLeavesTheSameQuestion() throws {
        for (promise, title, line, quote) in [
            (
                "Wyślę ofertę Tomkowi i Oli.", "Oferta", "Nie będę konsultować oferty z Tomkiem.",
                "Nie będę konsultować oferty"
            ),
            (
                "I'll send the offer to Tomek and Ola.", "Offer", "I won't discuss the offer with Tomek.",
                "I won't discuss the offer"
            ),
        ] {
            let both = mail(String(promise.dropLast()), title, ["to": ["Tomek", "Ola"]])
            let back = withdrawal("mail", title, quote, to: ["Tomek"])
            #expect(try cards([promise, line], [both], [back], "to") == ["Tomek+Ola asks"])
        }
    }

    /// A later mention for nobody takes the people over, and the question with them.
    @Test func aLaterMentionForNobodyKeepsTheQuestion() throws {
        let later = mail("Ofertę wyślę jutro", "Oferta", ["to": [String]()])
        #expect(
            try afterOtherVerb(
                ("Wyślę ofertę Tomkowi i Oli.", "Oferta", "Nie będę konsultować oferty z Tomkiem."), to: ["Tomek"],
                then: ["Ofertę wyślę jutro."], [later]) == ["Tomek+Ola asks"])
    }
}

// MARK: - The ninth review

/// A card beside a reported withdrawal asks, however plainly the promise is made again. (The review itself still let a
/// plain one through; the eleventh took that back.)
extension ActionsReviewTests {
    private func afterWithdrawal(
        _ promise: String, for people: [String], title: String = "Oferta", back line: String, to: [String] = ["Tomek"]
    ) throws -> [String] {
        try cards(
            [promise, line + "."], [mail(String(promise.dropLast()), title, ["to": people])],
            [withdrawal("mail", title, line, to: to)], "to")
    }

    /// The model quotes only the second promise.
    private static let quotesAfter: [(last: String, left: String)] = [
        ("Wyślę ofertę Tomkowi", "Tomek asks"), ("Prześlę Tomkowi tę ofertę", "Tomek asks"),
        ("Tomkowi prześlę ofertę", "Tomek asks"),
        // Named somewhere else in the sentence, or not at all.
        ("Rozmawiałam z Olą o Tomku, więc jej wyślę ofertę", "Tomek asks"),
        ("Ola to przejęła, prześlę ofertę", "Tomek asks"), ("Prześlę ofertę", "Tomek asks"),
        // Somebody else beside him.
        ("Wyślę ofertę Tomkowi, a Ola ma już swoją", "Tomek asks"),
    ]

    @Test(arguments: quotesAfter)
    func aQuoteAfterTheWithdrawalIsHeldToTheSame(_ last: String, _ expected: String) throws {
        let back = "Nie wyślę oferty Tomkowi"
        #expect(
            try cards(
                ["Wyślę ofertę Tomkowi.", back + ".", last + "."], [mail(last, "Oferta", ["to": ["Tomek"]])],
                [withdrawal("mail", "Oferta", back, to: ["Tomek"])], "to") == [expected])
    }

    /// The withdrawal was said before any promise.
    @Test func aWithdrawalThatComesFirstCountsToo() throws {
        func left(_ last: String) throws -> [String] {
            try cards(
                ["Nie wyślę oferty Tomkowi.", last], [mail("wyślę ofertę", "Oferta", ["to": ["Tomek"]])],
                [withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi", to: ["Tomek"])], "to")
        }
        #expect(try left("Rozmawiałam z Olą o Tomku, więc jej wyślę ofertę.") == ["Tomek asks"])
        #expect(try left("Dobra, wyślę ofertę Tomkowi.") == ["Tomek asks"])
    }

    /// Everybody on the card has to be named.
    @Test(arguments: [
        ("Wyślę ofertę Tomkowi i Oli.", "Tomek+Ola asks"), ("Tomkowi i Oli wyślę ofertę.", "Tomek+Ola asks"),
        ("Wyślę ofertę Tomkowi, Oli.", "Tomek+Ola asks"), ("Wyślę ofertę Tomkowi.", "Tomek+Ola asks"),
        ("Wyślę ofertę Oli.", "Tomek+Ola asks"), ("Wyślę ofertę obojgu.", "Tomek+Ola asks"),
    ])
    func everybodyOnTheCardIsNamedAgain(_ last: String, _ expected: String) throws {
        let back = "Nie wyślę oferty Tomkowi i Oli"
        #expect(
            try cards(
                ["Wyślę ofertę Tomkowi i Oli.", back + ".", last],
                [mail("wyślę ofertę", "Oferta", ["to": ["Tomek", "Ola"]])],
                [withdrawal("mail", "Oferta", back, to: ["Tomek", "Ola"])], "to") == [expected])
    }

    /// Somebody else in the sentence of the withdrawal leaves open who it was about.
    @Test(arguments: [
        ("Nie wyślę oferty Tomkowi", "Tomek asks"), ("Nie wyślę oferty Tomkowi, bo Ola ją ma", "Tomek asks"),
        ("Ola pytała, ale nie wyślę oferty Tomkowi", "Tomek asks"), ("Nie wyślę oferty", "Tomek asks"),
    ])
    func somebodyElseBesideTheWithdrawalAsks(_ back: String, _ expected: String) throws {
        let lines = ["Wyślę ofertę Tomkowi.", back + ".", "Dobra, wyślę ofertę Tomkowi."]
        let offer = mail("wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        // The whole sentence is read around a short quote.
        let withdrawn = withdrawal("mail", "Oferta", "nie wyślę oferty", to: ["Tomek"])
        #expect(try cards(lines, [offer], [withdrawn], "to") == [expected])
        // And the card can say it.
        let outcome = try detect(lines.map { (marta, $0) }, [offer], [withdrawn])
        #expect(outcome.questions == [0: .withdrawalReported])
    }

    /// Every card beside a withdrawal has the same reason.
    @Test func aWithdrawalSaidAfterThePromiseGivesTheReason() throws {
        let lines: [(Int64?, String)] = [(marta, "Wyślę ofertę Oli."), (marta, "Nie wyślę oferty Tomkowi.")]
        let outcome = try detect(
            lines, [mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])],
            [withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi", to: ["Tomek"])])
        #expect(outcome.actions.map(\.content.readiness) == [.needsYou])
        #expect(outcome.questions == [0: .withdrawalReported])
    }

    /// The model quotes the denial itself as the promise, or both in one quote: nothing new was promised.
    @Test(arguments: [
        ("Nie wyślę oferty Tomkowi", "wyślę oferty Tomkowi", "Nie wyślę oferty Tomkowi"),
        (
            "Wyślę ofertę Tomkowi, a jednak nie wyślę oferty", "Wyślę ofertę Tomkowi, a jednak nie wyślę oferty",
            "jednak nie wyślę oferty"
        ),
    ])
    func aPromiseWithWordsOfTheWithdrawalAsks(_ line: String, _ promise: String, _ back: String) throws {
        #expect(
            try cards(
                [line + "."], [mail(promise, "Oferta", ["to": ["Tomek"]])],
                [withdrawal("mail", "Oferta", back, to: ["Tomek"])], "to") == ["Tomek asks"])
    }

    /// Somebody only the model's list names is somebody else in the sentence too.
    @Test func aPersonOfTheListAloneIsReadInTheWords() throws {
        #expect(
            try afterWithdrawal(
                "Wyślę ofertę Tomkowi i Oli.", for: ["Tomek", "Ola"],
                back: "Po rozmowie z Hanią nie wyślę oferty Tomkowi", to: ["Tomek", "Hania"]) == ["Tomek+Ola asks"])
    }

    /// Words said before every promise of a meeting: a withdrawal that quotes them asks only by kind and title.
    private static let saidBefore = "Tamto odpada"

    /// Words of another title are no withdrawal of a card said after them, as long as some card has that title. When
    /// none has, nobody can say which card is meant and every one of the kind asks. A card of another kind said after
    /// them is not meant. Said before them, any card may be the one, and it asks.
    @Test func aWithdrawalOfSomethingElseLeavesTheCardReady() throws {
        let lines = ["Wyślę raport Oli.", "Nie wyślę raportu Oli.", "Wyślę ofertę Tomkowi."]
        let (report, offer) = (
            mail("Wyślę raport Oli", "Raport", ["to": ["Ola"]]),
            mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])
        )
        func left(_ actions: [[String: Any]], kind: String = "mail") throws -> [String] {
            try cards(lines, actions, [withdrawal(kind, "Raport", "Nie wyślę raportu Oli")], "to")
        }
        #expect(try left([report, offer]) == ["Tomek ready"])
        #expect(try left([offer]) == ["Tomek asks"])
        #expect(try left([offer], kind: "task") == ["Tomek ready"])
        #expect(
            try cards(
                ["Wyślę ofertę Tomkowi.", "Wyślę raport Oli.", "Nie wyślę raportu Oli."], [report, offer],
                [withdrawal("mail", "Raport", "Nie wyślę raportu Oli")], "to") == ["Tomek asks"])
    }

    /// The guard need not believe it: these words are no withdrawal it knows, or nobody said them.
    @Test(arguments: [
        "Nie podeślę oferty Tomkowi", "Oferta dla Tomka odpada", "Z ofertą dla Tomka się wstrzymam",
        "Tego nikt nie powiedział",
    ])
    func aWithdrawalTheGuardRefusesAsksToo(_ words: String) throws {
        let line = words.hasPrefix("Tego") ? "Dobra." : words + "."
        let outcome = try detect(
            [(marta, "Wyślę ofertę Tomkowi."), (marta, line)],
            [mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]])], [withdrawal("mail", "Oferta", words)])
        #expect(outcome.counts.refusedWithdrawals == 1)
        #expect(outcome.actions.map(\.content.readiness) == [.needsYou])
    }

    /// The model names one of two: whatever joins them, the card is neither ready for the other nor lost.
    @Test(arguments: [
        "Nie wyślę oferty ani Tomkowi, ani też Oli", "Tomkowi oferty nie wyślę, Oli też nie",
        "Nie wyślę oferty Tomkowi, a także Oli", "Nie wyślę oferty Tomkowi czy Oli", "Nie wyślę oferty Tomkowi z Olą",
        "Nie wyślę oferty Tomkowi i Oli",
    ])
    func theModelsListNeverNarrowsAWithdrawal(_ line: String) throws {
        #expect(
            try afterWithdrawal("Wyślę ofertę Tomkowi i Oli.", for: ["Tomek", "Ola"], back: line)
                == ["Tomek+Ola asks"])
        #expect(try afterWithdrawal("Wyślę ofertę Oli.", for: ["Ola"], back: line) == ["Ola asks"])
    }

    /// The words name somebody else than the model's person: the card is not lost.
    @Test(arguments: [
        ("Wyślę ofertę Tomkowi.", "Nie wyślę oferty Oli"),
        ("I'll send the report to Tomek.", "I won't send the report to Ola"),
    ])
    func aWithdrawalForSomebodyElseLeavesAQuestion(_ promise: String, _ line: String) throws {
        let title = line.contains("report") ? "Report" : "Oferta"
        #expect(try afterWithdrawal(promise, for: ["Tomek"], title: title, back: line) == ["Tomek asks"])
        #expect(try afterWithdrawal(promise, for: ["Tomek"], title: title, back: line, to: ["Ola"]) == ["Tomek asks"])
    }

    /// Nobody says so many articles in a row, but a speech model in a loop could write them. A limit in seconds says
    /// nothing on a slow machine, so it is the growth: eight times the words take about eight times as long, and sixty
    /// when the articles before a word are read again at each of them.
    @Test func theTimeGrowsWithTheWords() throws {
        func time(_ count: Int) throws -> Duration {
            let line = String(repeating: "the ", count: count) + "I won't send the report to Tomek"
            let both = mail("I'll send the report to Tomek and Ola", "Report", ["to": ["Tomek", "Ola"]])
            let back = withdrawal("mail", "Report", "I won't send the report to Tomek", to: ["Tomek"])
            let lines = ["I'll send the report to Tomek and Ola.", line + ".", "I'll send the report to Ola."]
            return try (0..<3).map { _ in
                try ownTime { _ = try detect(lines.map { (marta, $0) }, [both], [back]) }
            }.min() ?? .zero
        }
        let (short, long) = (try time(1_000), try time(8_000))
        #expect(long < short * 24, "\(long / short)")
    }
}

// MARK: - The tenth review

/// What a promise that a withdrawal left open gives to a later one: its people with the question, and nothing else. The
/// sentences of the review are `g001` to `g017` of the frozen set; here are the limits of those rules.
extension ActionsReviewTests {
    private typealias Card = GuardRegressionTests.Card

    private static let friday = "2026-12-11 10:00-11:00"

    private func workshop(
        _ people: String, _ names: [String], on day: String = "", length: Bool = true
    ) -> (line: String, action: [String: Any]) {
        let when: [String: Any] =
            switch day {
            case "w piątek o 10":
                ["date": "2026-12-11", "date_phrase": "w piątek", "time": "10:00", "time_phrase": "o 10"]
            case "w poniedziałek o 12":
                ["date": "2026-12-14", "date_phrase": "w poniedziałek", "time": "12:00", "time_phrase": "o 12"]
            default: [:]
            }
        let isLong = length && !day.isEmpty
        let words = ["Umówię warsztat", people, day, isLong ? "na godzinę" : ""].filter { !$0.isEmpty }
            .joined(separator: " ")
        let more = when.merging(["participants": names].merging(isLong ? ["duration_min": 60] : [:]) { $1 }) { $1 }
        return (words + ".", event(words, "Warsztat", more))
    }

    private func read(
        _ lines: [String], _ actions: [[String: Any]], _ withdrawals: [[String: Any]]
    ) throws -> [Card] {
        try detect(lines.map { (marta, $0) }, actions, withdrawals).actions.map(GuardRegressionTests.card)
    }

    /// A withdrawal of another title asks too when no card has that title.
    @Test(arguments: [("Oferta", "nie wyślę oferty"), ("Raport", "nie wyślę oferty"), ("Oferta", "nie wyślę raportu")])
    func wordsSaidAgainAskAboutEveryTitle(_ title: String, _ words: String) throws {
        let first = words.prefix(1).uppercased() + words.dropFirst()
        #expect(
            try cards(
                [first + ".", "Wyślę ofertę Oli.", "Rozmawiałam z Tomkiem i \(words) Oli."],
                [mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])],
                [withdrawal("mail", title, words, to: ["Tomek"])],
                "to") == ["Ola asks"])
    }

    /// Each of several withdrawals counts, for the card with its title.
    @Test func everyReportedWithdrawalMakesItsCardAsk() throws {
        let lines = [Self.saidBefore + ".", "Wyślę ofertę Oli.", "Wyślę raport Tomkowi.", "Wyślę notatkę Oli."]
        let actions = [
            mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]]),
            mail("Wyślę raport Tomkowi", "Raport", ["to": ["Tomek"]]),
            mail("Wyślę notatkę Oli", "Notatka", ["to": ["Ola"]]),
        ]
        func back(_ titles: String...) throws -> [String] {
            try cards(lines, actions, titles.map { withdrawal("mail", $0, Self.saidBefore) }, "to")
        }
        #expect(try back() == ["Ola ready", "Tomek ready", "Ola ready"])
        #expect(try back("Oferta") == ["Ola asks", "Tomek ready", "Ola ready"])
        #expect(try back("Oferta", "Raport") == ["Ola asks", "Tomek asks", "Ola ready"])
    }

    /// The guard keeps a link only as the user said it, so one of two equal titles can lose it. Both cards still ask,
    /// and so does every card when the withdrawal's title has no word.
    @Test(arguments: [
        ("Umowa Firma.pl", "Umowa firma.pl", "Umowa Firma.pl"), ("Umowa Firma.pl", "Umowa firma.pl", "Umowa firma.pl"),
        ("Umowa", "", "—"),
    ])
    func aTitleIsComparedAsTheModelGaveIt(_ first: String, _ second: String, _ back: String) throws {
        let lines: [(Int64?, String)] = [
            (PipelineFixtures.tomek, "Firma.pl czeka na umowę."), (marta, "Wyślę tę umowę Tomkowi."),
            (marta, "Wyślę Oli umowę firma.pl."), (marta, "Umowa dla Tomka odpada."),
        ]
        let outcome = try detect(
            lines,
            [
                mail("Wyślę tę umowę Tomkowi", first, ["to": ["Tomek"]]),
                mail("Wyślę Oli umowę firma.pl", second, ["to": ["Ola"]]),
            ], [withdrawal("mail", back, "Umowa dla Tomka odpada", to: ["Tomek"])])
        #expect(outcome.actions.map(\.content.readiness) == [.needsYou, .needsYou])
    }

    /// A withdrawal without the link that the card lost too, and one with the title only the second mention had.
    @Test func theTitleOnTheCardCountsAndEveryTitleGivenForIt() throws {
        func left(_ titles: [String], _ back: String) throws -> [String] {
            try cards(
                [
                    Self.saidBefore + ".", "Umowa jest na firma.pl.", "Wyślę umowę Tomkowi.", "Wyślę tę umowę Tomkowi.",
                    "Wyślę to Oli.",
                ],
                // Ola's words name no subject, so only the title can join her card to a withdrawal.
                zip(["Wyślę umowę Tomkowi", "Wyślę tę umowę Tomkowi", "Wyślę to Oli"], titles).map {
                    mail($0, $1, ["to": [$0.hasSuffix("Oli") ? "Ola" : "Tomek"]])
                }, [withdrawal("mail", back, Self.saidBefore)], "to")
        }
        #expect(
            try left(["Umowa obca.example", "Umowa obca.example", "Oferta"], "Umowa") == ["Tomek asks", "Ola ready"])
        #expect(
            try left(["Umowa", "Umowa Firma.pl", "Umowa firma.pl"], "Umowa Firma.pl") == ["Tomek asks", "Ola asks"])
    }

    /// A long title is cut for the card, and quotation marks move the cut to the word before. That word less may be the
    /// title of another card, so the titles are compared as they were before it.
    @Test(arguments: [("raport", " dom"), ("report", " new")])
    func aTitleIsComparedBeforeItIsCut(_ word: String, _ last: String) throws {
        let long = Array(repeating: word, count: 28).joined(separator: " ")
        let actions = [
            mail("Wyślę raport Tomkowi", long + last, ["to": ["Tomek"]]),
            mail("Wyślę raport Oli", long, ["to": ["Ola"]]),
        ]
        for back in ["„\(long + last)”", "- " + long + last, long + last] {
            let left = try cards(
                ["Wyślę raport Tomkowi.", "Wyślę raport Oli."], actions,
                [withdrawal("mail", back, "tego nikt nie powiedział")], "to")
            #expect(left.first == "Tomek asks", "\(back.count)")
        }
    }

    /// The guard goes by the title after the cut, which is the title of Tomek's card here, and takes Ola off that one.
    /// It asks too, as the card does whose title was meant.
    @Test(arguments: [" ", "_"]) func aCardThatACutTitleTookSomebodyOffAsks(_ space: String) throws {
        let long = Array(repeating: "raport", count: 28).joined(separator: space)
        let left = try cards(
            ["Wyślę raport Oli.", "Wyślę też raport Tomkowi i Oli.", "Nie wyślę raportu Oli."],
            [
                mail("Wyślę raport Oli", long.replacing("_", with: " ") + " dom", ["to": ["Ola"]]),
                mail("Wyślę też raport Tomkowi i Oli", long, ["to": ["Tomek", "Ola"]]),
            ], [withdrawal("mail", "„\(long) dom”", "Nie wyślę raportu Oli")], "to")
        #expect(left == ["Ola asks", "Tomek asks"])
    }

    /// A card without a title shows its quote, and "_Raport_" is "Raport" in Markdown: both are the title of the withdrawal.
    @Test(arguments: [("", "Wyślę raport Oli"), ("Raport", "_Raport_"), ("_Raport_", "Raport")])
    func theTitleTheCardShowsIsItsTitle(_ first: String, _ back: String) throws {
        let left = try cards(
            ["Wyślę raport Oli.", "Wyślę raport Tomkowi."],
            [
                mail("Wyślę raport Oli", first, ["to": ["Ola"]]), mail("Wyślę raport Tomkowi", back, ["to": ["Tomek"]]),
            ], [withdrawal("mail", back, "tego nikt nie powiedział")], "to")
        #expect(left == ["Ola asks", "Tomek asks"])
    }

    /// "___" has no word, so it is the title of no card and every card asks, the one with the same line too.
    @Test func aTitleOfUnderscoresIsNoTitle() throws {
        let left = try cards(
            ["Wyślę umowę Tomkowi.", "Wyślę ofertę Oli."],
            [
                mail("Wyślę umowę Tomkowi", "___", ["to": ["Tomek"]]),
                mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]]),
            ], [withdrawal("mail", "___", "tego nikt nie powiedział")], "to")
        #expect(left == ["Tomek asks", "Ola asks"])
    }

    /// The guard keeps a link only as it was said, so "Raport Firma.pl" takes Ola off the card "Raport". That card asks too:
    /// without the title that names her it can show the very title of the withdrawal.
    @Test func aCardThatAWithdrawalTookSomebodyOffAsksWhateverItsTitle() throws {
        func left(_ lines: [String], _ both: (String, String), _ one: (String, String), _ back: (String, String)) throws
            -> [String]
        {
            try cards(
                lines,
                [mail(both.0, both.1, ["to": ["Tomek", "Ola"]]), mail(one.0, one.1, ["to": ["Ola"]])],
                [withdrawal("mail", back.0, back.1)], "to")
        }
        let asks = ["Tomek asks", "Ola asks"]
        #expect(
            try left(
                [
                    "To jest na firma.pl.", "Wyślę też raport Tomkowi i Oli.", "Wyślę raport Oli.",
                    "Nie wyślę raportu Oli.",
                ],
                ("Wyślę też raport Tomkowi i Oli", "Raport"), ("Wyślę raport Oli", "Raport firma.pl"),
                ("Raport Firma.pl", "Nie wyślę raportu Oli")) == asks)
        #expect(
            try left(
                [
                    "To jest na firma.pl.", "Tomkowi i Oli wyślę raport dla Oli firma.pl.", "Wyślę Oli inną rzecz.",
                    "Nie wyślę raportu Oli.",
                ],
                ("raport dla Oli firma.pl", "Raport dla Oli"), ("Wyślę Oli inną rzecz", "Raport dla Oli firma.pl"),
                ("Raport dla Oli Firma.pl", "Nie wyślę raportu Oli")) == asks)
        #expect(
            try left(
                [
                    "It is on firma.pl.", "To Tomek and Ola I'll send the report for Ola firma.pl.",
                    "I'll send Ola another thing.", "I won't send the report to Ola.",
                ],
                ("the report for Ola firma.pl", "The report for Ola"),
                ("I'll send Ola another thing", "The report for Ola firma.pl"),
                ("The report for Ola Firma.pl", "I won't send the report to Ola")) == asks)
    }

    /// One answer per window of a long meeting: the withdrawals of every one count, not only those of the last.
    @Test func theWithdrawalsOfEveryAnswerCount() throws {
        let pipeline = Fixture.pipeline(
            [Self.saidBefore + ".", "Wyślę ofertę Oli.", "Wyślę raport Tomkowi."].map { (marta, $0) })
        let offer = [mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])]
        let report = [mail("Wyślę raport Tomkowi", "Raport", ["to": ["Tomek"]])]
        func asks(_ first: [String], _ second: [String]) throws -> [Bool] {
            func back(_ titles: [String]) -> [[String: Any]] {
                titles.map { withdrawal("mail", $0, Self.saidBefore) }
            }
            return try pipeline.detect([
                Fixture.answer(offer, withdrawals: back(first)), Fixture.answer(report, withdrawals: back(second)),
            ]).actions.map { $0.content.readiness == .needsYou }
        }
        #expect(try asks([], []) == [false, false])
        #expect(try asks(["Oferta"], []) == [true, false])
        #expect(try asks([], ["Oferta"]) == [true, false])
        #expect(try asks(["Oferta"], ["Raport"]) == [true, true])
    }

    /// The case, the accents and the punctuation of a withdrawal's title do not matter: it is the title of this card, so
    /// the other one does not ask.
    @Test(arguments: ["Żółty raport", "żółty raport", "ZOLTY RAPORT", "„Zolty raport”."])
    func aTitleWrittenInAnotherWayIsTheSameTitle(_ title: String) throws {
        #expect(
            try cards(
                [Self.saidBefore + ".", "Wyślę żółty raport Oli.", "Wyślę ofertę Tomkowi."],
                [
                    mail("Wyślę żółty raport Oli", "Żółty raport", ["to": ["Ola"]]),
                    mail("Wyślę ofertę Tomkowi", "Oferta", ["to": ["Tomek"]]),
                ], [withdrawal("mail", title, Self.saidBefore)], "to") == ["Ola asks", "Tomek ready"])
    }

    /// Somebody in another clause of the sentence leaves open whose promise was taken back, so the card stays and asks.
    @Test func theWholeSentenceOfAWithdrawalIsRead() throws {
        func left(_ back: String) throws -> [String] {
            try cards(
                ["Wyślę ofertę Oli.", back], [mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"]])],
                [withdrawal("mail", "Oferta", "nie wyślę oferty", to: [String]())], "to")
        }
        #expect(try left("Pytał o to wczoraj Tomek, ale nie wyślę oferty.") == ["Ola asks"])
        #expect(try left("Pytał o to wczoraj klient, ale nie wyślę oferty.") == [])
    }

    /// The task of the notes an older promise belonged to is not taken over beside a withdrawal, as no other field is.
    /// The card keeps its own.
    @Test func theNotesTaskOfAPromiseBesideAWithdrawalIsNotTakenOver() throws {
        func task(_ first: Int, _ again: Int?, _ back: [[String: Any]]) throws -> [Int?] {
            let pipeline = Fixture.pipeline(
                [(marta, "Wyślę ofertę Oli."), (marta, "Wyślę tę ofertę Oli.")],
                notes: "## Zadania\n- [ ] Wysłać ofertę\n- [ ] Przygotować cennik")
            let own: [String: Any] = again.map { ["task": $0] } ?? [:]
            let actions = [
                mail("Wyślę ofertę Oli", "Oferta", ["to": ["Ola"], "task": first]),
                mail("Wyślę tę ofertę Oli", "Oferta", own.merging(["to": ["Ola"]]) { $1 }),
            ]
            return try pipeline.detect([Fixture.answer(actions, withdrawals: back)]).actions.map(\.taskRef?.ordinal)
        }
        let back = [withdrawal("mail", "Oferta", "tego nikt nie powiedział")]
        #expect(try task(1, nil, []) == [1])
        #expect(try task(1, 2, []) == [2])
        #expect(try task(1, nil, back) == [nil])
        #expect(try task(1, 2, back) == [2])
    }

    /// That the promise depended on something stays on the card that asks.
    @Test func aCardBesideAWithdrawalIsStillConditional() throws {
        let first = mail(
            "wyślę ofertę Oli", "Oferta", ["to": ["Ola"], "condition": "Jeśli prawnik się zgodzi"])
        let outcome = try detect(
            ["Jeśli prawnik się zgodzi, wyślę ofertę Oli.", "Wyślę tę ofertę Oli."].map { (marta, $0) },
            [first, mail("Wyślę tę ofertę Oli", "Oferta", ["to": ["Ola"]])],
            [withdrawal("mail", "Oferta", "tego nikt nie powiedział")])
        #expect(outcome.actions.map(\.content.flags) == [ActionFlags(conditional: true, withdrawalReported: true)])
    }

    /// Without a withdrawal the one named before is still the one who does it.
    @Test func anAssigneeOfAPromiseThatHoldsIsNoQuestion() throws {
        let cards = try read(
            ["Przypiszę eksport Tomkowi.", "Założę ticket na eksport."],
            [
                Fixture.action("task", "jira", "Przypiszę eksport Tomkowi", title: "Eksport", ["assignee": "Tomek"]),
                Fixture.action("task", "jira", "Założę ticket na eksport", title: "Eksport"),
            ], [])
        #expect(cards == [Card(people: ["Tomek"], isReady: true, when: "")])
    }

    /// The day of an older promise is not taken over, whether the withdrawal is between the two or after both.
    @Test func theDayGoesWhereverTheWithdrawalIs() throws {
        let (first, again) = (
            workshop("z Tomkiem i Olą", ["Tomek", "Ola"], on: "w piątek o 10"),
            workshop("z Tomkiem i Olą", ["Tomek", "Ola"])
        )
        let back = withdrawal("event", "Warsztat", "Nie umówię warsztatu z Tomkiem i Olą", to: ["Tomek"])
        #expect(
            try read(
                [first.line, again.line, "Nie umówię warsztatu z Tomkiem i Olą."], [first.action, again.action], [back])
                == [Card(people: ["Tomek", "Ola"], isReady: false, when: "")])
        #expect(
            try read(
                [first.line, "Nie umówię warsztatu z Tomkiem i Olą.", again.line], [first.action, again.action], [back])
                == [Card(people: ["Tomek", "Ola"], isReady: false, when: "")])
    }

    /// "For an hour" was said about the other one.
    @Test func theLengthOfAPromiseLeftOpenIsNotTakenOver() throws {
        let first = workshop("z Tomkiem i Olą", ["Tomek", "Ola"], on: "w piątek o 10")
        let again = workshop("z Tomkiem i Olą", ["Tomek", "Ola"], on: "w poniedziałek o 12", length: false)
        #expect(
            try read(
                [first.line, "Nie umówię warsztatu z Tomkiem i Olą.", again.line], [first.action, again.action],
                [withdrawal("event", "Warsztat", "Nie umówię warsztatu z Tomkiem i Olą", to: ["Tomek"])])
                == [Card(people: ["Tomek", "Ola"], isReady: false, when: "2026-12-14 12:00-12:30")])
    }

    /// Nor is the text of the mail that was taken back.
    @Test func theTextOfAPromiseLeftOpenIsNotTakenOver() throws {
        func body(_ back: [[String: Any]]) throws -> [ActionValue?] {
            try detect(
                [
                    (marta, "Wyślę ofertę Tomkowi i Oli z rabatem."), (marta, "Nie wyślę oferty Tomkowi i Oli."),
                    (marta, "Wyślę nową ofertę Tomkowi i Oli."),
                ],
                [
                    mail(
                        "Wyślę ofertę Tomkowi i Oli z rabatem", "Oferta",
                        ["to": ["Tomek", "Ola"], "text": "W ofercie jest rabat."]),
                    mail("Wyślę nową ofertę Tomkowi i Oli", "Oferta", ["to": ["Tomek", "Ola"], "text": ""]),
                ], back
            ).actions.map { $0.value("body") }
        }
        #expect(try body([]) == [.longText("W ofercie jest rabat.")])
        #expect(try body([withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi i Oli", to: ["Tomek"])]) == [.empty])
    }

    /// A field held back is not looked for further back either: Friday was said for Tomek, before Monday for Ola.
    @Test func anOlderPromiseDoesNotFillWhatWasHeldBack() throws {
        let (tomek, ola) = (
            workshop("z Tomkiem", ["Tomek"], on: "w piątek o 10"), workshop("z Olą", ["Ola"], on: "w poniedziałek o 12")
        )
        #expect(
            try read(
                [
                    "Nie umówię warsztatu.", tomek.line, ola.line, "Nie, nie umówię warsztatu z Olą.",
                    "Założę nowy warsztat.",
                ],
                [tomek.action, ola.action, event("Założę nowy warsztat", "Warsztat")],
                [withdrawal("event", "Warsztat", "nie umówię warsztatu", to: ["Tomek"])])
                // The one with Tomek is another matter (2026-12-28): it used to go without a trace.
                == [
                    Card(people: ["Tomek"], isReady: false, when: "2026-12-11 10:00-11:00"),
                    Card(people: ["Ola"], isReady: false, when: ""),
                ])
    }
}
