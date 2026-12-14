import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The parts around the guard: what the adapter says about a value, the length of an event, the Tasks lines and the
/// segments behind an utterance.
@Suite struct ActionsAdapterTests {
    private func parsed(_ kind: ActionKind, _ change: (inout ActionsParser.Proposal) -> Void) -> ActionsParser.Proposal
    {
        var proposal = ActionsParser.Proposal(
            kind: kind, target: ConnectorID(rawValue: "jira"), quote: "q", speaker: "Marta", title: "T", text: nil,
            to: [], participants: [], assignee: nil, date: nil, due: nil, time: nil, durationMinutes: nil,
            datePhrase: nil, timePhrase: nil, peoplePhrase: nil, condition: nil, task: nil)
        change(&proposal)
        return proposal
    }

    private let adapter = ActionsAdapter(
        userLabel: "Marta", otherLabels: ["Tomek", "Ola"], tasks: ["Oferta", " ", "Logo"])

    @Test func aDayThatCannotBeReadIsMarkedAndNotDropped() {
        func adapted(_ kind: ActionKind, _ text: String?) -> ActionGuard.Proposal {
            adapter.proposal(from: parsed(kind) { if kind == .event { $0.date = text } else { $0.due = text } })
        }
        for kind in [ActionKind.mail, .event, .task] {
            #expect(adapted(kind, "2026-12-11").date == ActionDay(year: 2026, month: 12, day: 11))
            #expect(adapted(kind, "2026-12-11").unreadable == [])
            #expect(adapted(kind, nil).unreadable == [])
            for text in ["2026-11-31", "2026-12-11 Monday", "w piątek", "11.12.2026", "0000-01-01", "2026-12-1"] {
                #expect(adapted(kind, text).date == nil, "\(text)")
                #expect(adapted(kind, text).unreadable == [.date], "\(text)")
            }
        }
        // A message has no day.
        #expect(adapted(.message, "2026-11-31").unreadable == [])
        // What the parser marked goes on.
        #expect(adapter.proposal(from: parsed(.event) { $0.unreadable = [.time] }).unreadable == [.time])
    }

    @Test func everythingElseTravels() {
        let event = adapter.proposal(
            from: parsed(.event) {
                ($0.text, $0.participants, $0.time, $0.timePhrase) = ("opis", ["Ola"], "14:00", "o drugiej")
                ($0.durationMinutes, $0.condition, $0.promisedBy, $0.datePhrase) = (30, "jeśli", "Ola", "jutro")
            })
        #expect(event.target?.rawValue == "jira" && event.promisedBy == "Ola" && event.durationMinutes == 30)
        #expect(event.description == "opis" && event.participants.map(\.name) == ["Ola"])
        #expect(event.time == "14:00" && event.timePhrase == "o drugiej" && event.datePhrase == "jutro")
        #expect(event.condition == "jeśli" && event.title == "T" && event.quote == "q" && event.speaker == "Marta")
    }

    /// Only a number the prompt showed: the blank line 2 was not, and neither was anything after the last.
    @Test func aTaskNumberIsOneThatWasSent() {
        let numbers = [1, 2, 3, 4, 20].map { number in
            adapter.proposal(from: parsed(.task) { $0.task = number }).task
        }
        #expect(numbers == [1, nil, 3, nil, nil])
        let many = ActionsAdapter(userLabel: "", otherLabels: [], tasks: Array(repeating: "x", count: 30))
        #expect(many.proposal(from: parsed(.task) { $0.task = 20 }).task == 20)
        #expect(many.proposal(from: parsed(.task) { $0.task = 21 }).task == nil)
    }

    @Test func theUserIsNoRecipientAndNoGuest() {
        func adapted(_ names: [String]) -> ActionGuard.Proposal {
            adapter.proposal(from: parsed(.mail) { ($0.to, $0.participants) = (names, names) })
        }
        #expect(adapted(["Ja", "Tomek", "marta", "me", "the user"]).to.map(\.name) == ["Tomek"])
        #expect(adapted(["Ja", "Tomek"]).unreadable == [])
        // Given, and nobody is left: an older recipient does not come back.
        #expect(adapted(["Marta"]).to.isEmpty && adapted(["Marta"]).unreadable == [.to])
        #expect(adapted([]).unreadable == [])
        // Somebody who shares a part of the user's name is another person.
        #expect(adapted(["Marta Nowak"]).to.map(\.name) == ["Marta Nowak"])
        let event = adapter.proposal(from: parsed(.event) { $0.participants = ["Marta", "ja", "Ola"] })
        #expect(event.participants.map(\.name) == ["Ola"])
        #expect(adapter.proposal(from: parsed(.event) { $0.participants = ["Marta"] }).unreadable == [])
        // Another speaker has that very label.
        let shared = ActionsAdapter(userLabel: "Marta", otherLabels: ["Marta", "Mi"], tasks: [])
        #expect(shared.proposal(from: parsed(.mail) { $0.to = ["Marta", "Mi"] }).to.map(\.name) == ["Marta", "Mi"])
    }

    @Test func iAsTheAssigneeIsWhoeverSpeaks() {
        func assignee(_ name: String?) -> String? {
            adapter.proposal(from: parsed(.task) { $0.assignee = name }).assignee?.name
        }
        for name in ["Ja", "ja", "mnie", "me", "Myself", "the user", nil] { #expect(assignee(name) == nil) }
        #expect(assignee("Marta") == "Marta")
        #expect(assignee("Ola") == "Ola")
    }

    // MARK: Length of an event

    @Test(arguments: [
        ("na 30 minut", [30]), ("trzydzieści minut", [30]), ("czterdzieści pięć minut", [45]), ("godzinę", [60]),
        ("Godzina wystarczy", [60]), ("dwie godziny", [120]), ("półtorej godziny", [90]), ("pół godziny", [30]),
        ("godzinę i 15 minut", [75]), ("dwie godziny i dwadzieścia minut", [140]), ("godzinę i pół", [90]),
        ("for an hour", [60]), ("half an hour", [30]), ("an hour and a half", [90]), ("two hours", [120]),
        ("forty five minutes", [45]), ("one hour thirty minutes", [90]),
        ("o godzinie 15", []), ("godzina 15", []), ("od godziny 15", []), ("od godziny do godziny", []),
        ("parę minut", []), ("60", []), ("0 minut", []), ("3000 minut", []), ("", []),
        // The number before is the hour of the day.
        ("o 10, godzina wystarczy", [60]), ("o 10 na godzinę", [60]), ("o 10 30 minut", [30]),
        ("dwie i pół godziny", [150]), ("two and a half hours", [150]), ("a 2 hour call", [120]),
        ("na godzinę dziesiątą", []), ("na godzinę 15", []), ("rush hour", []), ("three quarters of an hour", []),
        // A point in time or a rhythm, and the same words as a length.
        ("za godzinę", []), ("za jakieś pół godziny", []), ("godzinę temu", []), ("godzinę i 15 minut temu", []),
        ("co godzinę", []), ("co dwie godziny", []), ("in an hour", []), ("in about 30 minutes", []),
        ("in less than an hour", []), ("an hour ago", []), ("every hour", []), ("every two hours", []),
        ("przesuńmy to o godzinę", []), ("30 minut przed demo", []), ("an hour after lunch", []),
        ("co najmniej godzinę", [60]), ("na godzinę po obiedzie", [60]), ("for an hour after lunch", [60]),
        ("za godzinę, na 30 minut", [30]),
    ])
    func aLengthIsReadFromItsWords(_ text: String, _ expected: [Int]) {
        #expect(ActionDuration.said(in: ActionText.tokens(text)) == Set(expected), "\(text)")
    }

    // MARK: Tasks lines

    @Test func theTasksAreTheChecklistItemsAsPlainText() {
        let notes = """
            ### Dalsze kroki

            - [ ] Wysłać \\*ofertę\\* — osoba\\: **Anna**, termin\\: piątek
                - [x] Ticket \\#12 w www\\.firma
            - zwykły punkt
            - [ ]
            * [X] Trzecie
            [ ] nie lista
            """
        let lines = ActionTaskLines.lines(in: notes)
        #expect(
            lines == ["Wysłać *ofertę* — osoba: Anna, termin: piątek", "Ticket #12 w www.firma", "Trzecie"])
        #expect(ActionTaskLines.lines(in: nil).isEmpty)
        let ticked = ActionTaskLines.lines(in: notes.replacing("- [ ] W", with: "- [x] W"))
        #expect(ActionTaskLines.reference(to: 1, in: ticked) == ActionTaskLines.reference(to: 1, in: lines))
        #expect(ActionTaskLines.reference(to: 2, in: lines)?.ordinal == 2)
        #expect(ActionTaskLines.hash(of: lines[0]) != ActionTaskLines.hash(of: lines[1]))
        for number in [0, -1, 4] { #expect(ActionTaskLines.reference(to: number, in: lines) == nil) }
    }

    // MARK: Segments

    /// The utterances the notes read are the same as before, each with the segments it was joined from.
    @Test func anUtteranceKnowsItsSegments() {
        let document = PipelineFixtures.document(
            [(1, "Pierwsze zdanie"), (1, "mm"), (1, "dalej."), (2, "Inny głos."), (nil, "Ktoś jeszcze.")],
            gapMs: 1_000)
        let sourced = NotesUtterance.sourced(from: document)
        #expect(sourced.map(\.utterance) == NotesUtterance.make(from: document))
        #expect(sourced.map(\.utterance.text) == ["Pierwsze zdanie dalej.", "Inny głos.", "Ktoś jeszcze."])
        #expect(sourced.map { $0.parts.map(\.segmentID) } == [[101, 103], [104], [105]])
        #expect(sourced.map { $0.parts.map(\.speakerID) } == [[1, 1], [2], [nil]])
        #expect(sourced[0].parts.map(\.channel) == [.mic, .mic])
        #expect(sourced[0].parts.map(\.text).joined(separator: " ") == sourced[0].utterance.text)
    }
}
