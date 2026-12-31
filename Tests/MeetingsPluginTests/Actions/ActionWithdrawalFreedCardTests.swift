import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card the second question frees is never poorer than the card of the same answer without its withdrawals
/// (LIN-54). No name or sentence is real.
@Suite(.ownThread) struct ActionWithdrawalFreedCardTests {
    private typealias Numbers = RandomMeeting.Numbers
    private typealias Check = ActionWithdrawalCheck

    // MARK: Every field of `ActionMerger.fill`

    private static func mention(_ kind: ActionKind, line: Int, _ random: inout Numbers) -> ActionGuard.Guarded {
        let ola = ActionPerson(name: "Ola", speakerID: "3")
        let tomek = ActionPerson(name: "Tomek", speakerID: "2")
        let marta = ActionPerson(name: "Marta", speakerID: "1")
        var proposal = ActionGuard.Proposal(kind: kind, quote: "zrobię to \(line)", speaker: "Marta", title: "Farba")
        proposal.givenTitle = "farba"
        proposal.target = ConnectorID(rawValue: "jira")
        var refused: Set<ActionGuard.Field> = []
        func some(_ random: inout Numbers) -> Bool { random.isTrue(35) }
        func no(_ random: inout Numbers) -> Bool { random.isTrue(12) }
        if some(&random) {
            proposal.description = random.one(of: ["Opis A", "Opis B"])
        } else if no(&random) {
            refused.insert(.description)
        }
        if some(&random) {
            proposal.date = ActionDay(year: 2026, month: 12, day: random.one(of: [11, 14]))
            proposal.datePhrase = "w piątek"
            proposal.isDateSuggested = random.isTrue(20)
            proposal.isDateFromWeeks = random.isTrue(20)
            proposal.isDateFromAnotherSentence = [.event, .task].contains(kind) && random.isTrue(20)
        } else if no(&random) {
            refused.insert(.date)
            proposal.datePhrase = random.isTrue(50) ? "kiedyś" : nil
            if random.isTrue(50) { proposal.unreadable.insert(.date) }
            if [.event, .task].contains(kind) {
                proposal.isDateUnconfirmed = true
                if random.isTrue(60) { proposal.unconfirmedDate = ActionDay(year: 2026, month: 12, day: 18) }
                proposal.isDayHeldBack = random.isTrue(30)
            }
        } else if no(&random) {
            proposal.datePhrase = "kiedyś"
        }
        if some(&random) {
            proposal.time = random.one(of: ["10:00", "14:30"])
            proposal.timePhrase = "o dziesiątej"
        } else if no(&random) {
            refused.insert(.time)
            if random.isTrue(50) { proposal.timePhrase = "rano" }
        }
        if some(&random) {
            proposal.durationMinutes = random.one(of: [45, 60])
        } else if no(&random) {
            refused.insert(.duration)
        }
        if some(&random) {
            proposal.links = ["https://example.com/\(random.one(of: [1, 2]))"]
        } else if no(&random) {
            refused.insert(.links)
        }
        var isConditional = false
        if some(&random) {
            proposal.condition = random.one(of: ["jeśli zdążę", "jak będzie czas", "zrobię to"])
            isConditional = true
        } else if no(&random) {
            refused.insert(.condition)
            isConditional = true
        }
        if some(&random) { proposal.task = random.one(of: [1, 2]) }
        if no(&random) { proposal.unreadable.insert(.title) }
        if some(&random) { proposal.attachment = ActionAttachment(name: random.one(of: [nil, "oferta.pdf"])) }
        var isNamed = false
        var isNobodys = false
        var asksWho = false
        switch kind {
        case .task:
            switch random.one(of: [0, 1, 2, 3, 4]) {
            case 0:
                proposal.assignee = random.one(of: [ola, tomek])
                isNamed = true
            case 1:
                proposal.unreadable.insert(.assignee)
                isNobodys = true
            case 2:
                proposal.unreadable.insert(.assignee)
                refused.insert(.assignee)
                asksWho = true
            default: proposal.assignee = marta
            }
        case .event:
            if some(&random) {
                proposal.participants = random.one(of: [[ola], [tomek], [ola, tomek]])
            } else if no(&random) {
                refused.insert(.participants)
                proposal.unreadable.insert(.participants)
                proposal.hasUnconfirmedPerson = true
            }
        default:
            if some(&random) {
                proposal.to = random.one(of: [[ola], [ola], [ola, tomek]])
            } else if no(&random) {
                refused.insert(.to)
                proposal.unreadable.insert(.to)
                proposal.hasUnconfirmedPerson = true
            }
        }
        return ActionGuard.Guarded(
            proposal: proposal, speaker: ActionSpeaker(name: "Marta", role: .`self`), utterance: line, position: 0,
            length: 3, places: [line], ownerID: "1", refused: refused, isAssigneeNamed: isNamed,
            isConditional: isConditional, hadContact: random.isTrue(10), givenTitle: "farba", asksWhoDoesIt: asksWho,
            isNobodysYet: isNobodys)
    }

    /// A joined card that left nothing out is, without the question, the card of the same mentions without a
    /// withdrawal, field by field.
    @Test func everyFieldOfFill() {
        var random = Numbers(seed: 3373)
        var wrong = 0
        var whole = 0
        var short = 0
        var suggested = 0
        for _ in 0..<6000 {
            let kind = random.one(of: [ActionKind.mail, .message, .event, .task])
            var mentions: [ActionGuard.Guarded] = []
            for line in 1...random.one(of: [2, 2, 3, 4]) { mentions.append(Self.mention(kind, line: line, &random)) }
            let plain = ActionMerger.outcome(of: mentions, withdrawing: [])
            let open = ActionMerger.outcome(of: mentions, withdrawing: [], traces: [.init(reach: .init())])
            let isShort = plain.facts.contains { $0.leftSomethingOut }
            #expect(!isShort)
            guard plain.actions.count == open.actions.count else { continue }
            for (place, facts) in open.facts.enumerated() {
                var freed = open.actions[place]
                let kept = open.actions[place].proposal
                if kept.isDayHeldBack && kept.unconfirmedDate != nil { wrong += 1 }
                // A suggested day stays on a whole card, so the comparison below covers it too.
                if kept.unconfirmedDate != nil, !facts.leftSomethingOut { suggested += 1 }
                // A card that another of its title may be the same as keeps its question: the second one is not asked.
                freed.proposal.question = freed.isUnsettled ? .withdrawalReported : nil
                freed.asksBesides = freed.isUnsettled && plain.actions[place].asksBesides
                if facts.openedPeople { freed.proposal.unreadable.remove(ActionGuard.peopleField(of: kind)) }
                if facts.leftSomethingOut {
                    short += 1
                } else {
                    whole += 1
                    if freed != plain.actions[place] { wrong += 1 }
                }
            }
        }
        #expect(wrong == 0)
        // 28 of this seed's whole cards carry a suggested day.
        #expect(whole > 500 && short > 500 && suggested > 20)
    }

    // MARK: The whole way, field by field

    private struct Case: Sendable {
        var name: String
        var kind: String
        var first: String
        var again: String
        var more: @Sendable () -> [String: Any]
    }

    private static let paint = ("Zamówię farbę do magazynu", "farbę do magazynu zamówię ja")
    private static let friday: @Sendable () -> [String: Any] = {
        ["date": "2026-12-11", "date_phrase": "w piątek", "time": "10:00", "time_phrase": "o 10:00"]
    }

    private static let cases: [Case] = [
        Case(name: "day", kind: "task", first: paint.0 + " w piątek", again: paint.1) {
            ["due": "2026-12-11", "date_phrase": "w piątek"]
        },
        Case(name: "text", kind: "task", first: paint.0, again: paint.1) { ["text": "Biała farba do magazynu"] },
        Case(name: "notes task", kind: "task", first: paint.0, again: paint.1) { ["task": 1] },
        Case(name: "condition", kind: "task", first: paint.0 + " jeśli będzie budżet", again: paint.1) {
            ["condition": "jeśli będzie budżet"]
        },
        Case(
            name: "day and hour", kind: "event", first: "Umówię odbiór farby w piątek o 10:00",
            again: "odbiór farby umówię ja", more: friday),
        Case(
            name: "length", kind: "event", first: "Umówię odbiór farby w piątek o 10:00 na godzinę",
            again: "odbiór farby umówię w piątek o 10:00"
        ) { friday().merging(["duration_min": 60]) { $1 } },
        Case(
            name: "refused length", kind: "event", first: "Umówię odbiór farby w piątek o 10:00",
            again: "odbiór farby umówię w piątek o 10:00"
        ) { friday().merging(["duration_min": 95]) { $1 } },
        Case(name: "suggested day", kind: "task", first: paint.0, again: paint.1) {
            ["due": "2026-12-18", "date_phrase": "do osiemnastego"]
        },
        Case(name: "nothing", kind: "task", first: paint.0, again: paint.1) { [:] },
    ]

    @Test func aFreedCardIsNeverPoorer() throws {
        let marta = PipelineFixtures.marta as Int64?
        var freed = 0
        for one in Self.cases {
            let lines: [(Int64?, String)] = [
                (marta, "Wyślę Tomkowi ofertę na regały."), (marta, one.first + "."),
                (PipelineFixtures.tomek, "Super."), (marta, "Tak, " + one.again + "."),
                (marta, "Oferty na regały jednak nie wysyłam."),
            ]
            let base: [String: Any] = one.kind == "task" ? ["assignee": "Marta"] : [:]
            // The repeated meeting keeps its day and hour, so that the two are one event.
            let again = one.name.contains("length") ? base.merging(Self.friday()) { $1 } : base
            let target = one.kind == "task" ? "jira" : "google"
            let actions = [
                PipelineFixtures.action(one.kind, target, one.first, title: "Farba", base.merging(one.more()) { $1 }),
                PipelineFixtures.action(one.kind, target, one.again, title: "Farba", again),
            ]
            let withdrawal = PipelineFixtures.withdrawal(
                "mail", "Oferta na regały", "Oferty na regały jednak nie wysyłam"
            ).merging(["promise": ["Wyślę Tomkowi ofertę na regały"]]) { $1 }
            let pipeline = PipelineFixtures.pipeline(lines, notes: "## Zadania\n\n- [ ] Zamówić farbę\n")
            let plain = try pipeline.detect([PipelineFixtures.answer(actions)])
            let before = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: [withdrawal])])
            var after = before
            if let second = before.second {
                let cards = second.meeting.cards.indices.map { "\"K\($0 + 1)\": \"other\"" }.joined(separator: ", ")
                let text = "{\"promise\": [{\"line\": 1, \"words\": \"ofertę na regały\"}], \"cards\": {\(cards)}}"
                after.takeOffQuestion(of: Check.cleared(second.meeting, answers: [0: [.init(text: text)]]))
            }
            try #require(after.actions.count == 1 && plain.actions.count == 1)
            let asks = after.actions[0].content.flags.withdrawalReported
            if !asks { freed += 1 }
            #expect(asks || after.actions[0] == plain.actions[0], "\(one.name)")
        }
        #expect(freed > 0)
    }
}
