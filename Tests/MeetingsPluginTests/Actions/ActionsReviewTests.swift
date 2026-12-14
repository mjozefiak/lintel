import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The findings of the review of PR #418, each with its own sentences and with the ordinary case beside it that must
/// not change. The meeting is the one of `PipelineFixtures`: Wednesday 2026-12-09, Marta is the user.
@Suite struct ActionsReviewTests {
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
    /// range and refuses a day or a start alone, so only a start with an end is ready.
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
        #expect(start.content.fields[1].type == .dateTime)
        #expect(day.content.fields[1].type == .date)
        #expect(nothing.value("when") == .empty)
        for (card, isReady) in [(range, true), (start, false), (day, false), (nothing, false)] {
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
        #expect(try left("Oli oferty jednak nie wyślę", ["Tomek", "Ola"]) == [])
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
            (marta, "Umówię demo z Tomkiem w piątek o 10 na godzinę."), (marta, "Albo umówię demo z Olą na 30 minut."),
        ]
        func demo(_ later: [String: Any]) throws -> DetectedAction {
            let first = event(
                "Umówię demo z Tomkiem w piątek o 10 na godzinę", "Demo",
                ["participants": ["Tomek"], "duration_min": 60].merging(Self.fridayAtTen as [String: Any]) { $1 })
            return try #require(
                try detect(events, [first, event("umówię demo z Olą na 30 minut", "Demo", later)]).actions.first)
        }
        #expect(try demo(["participants": "Ola"]).names("guests") == ["Ola"])
        #expect(try demo(["participants": ["name": "Ola"]]).names("guests") == [])
        #expect(try demo([:]).names("guests") == ["Tomek"])
        #expect(try demo([:]).content.fields[1].type == .timeRange)
        #expect(try demo(["duration_min": 30]).content.fields[1].type == .timeRange)
        for length in ["30", 0.5, [30]] as [Any] {
            #expect(try demo(["duration_min": length]).content.fields[1].type == .dateTime, "\(length)")
        }

        let tickets: [(Int64?, String)] = [
            (marta, "Przypiszę eksport Tomkowi."), (marta, "Albo przypiszę eksport Oli."),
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
        #expect(try assignee("Ola") == ["Ola"])
        #expect(try assignee(["Ola"]) != ["Tomek"])
        #expect(try assignee(NSNull()) == ["Tomek"])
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
        #expect(outcome.actions.map { $0.names("to") } == [["Tomek"]])
        #expect(counts.unreadActions == 1 && counts.cutActions == 0 && counts.withoutCard == 0)
        #expect(counts.report.droppedQuote == 1 && counts.report.droppedTitleNumber == 1)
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
        #expect(try lists(["Tomek", "Ola"], ["Tomek"]) == [["Tomek", "Ola"]])
        #expect(try lists(["Ola"], ["Tomek", "Ola"]) == [["Tomek", "Ola"]])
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
