#if DEBUG
import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The line under a closed card's title says who a Linear issue is about, as Jira's does (LIN-144). Linear exists
/// only with the trial connections (`ConnectorModelTests` keeps it out of the registry without them).
@MainActor
@Suite("Notes: the person on a closed Linear card (LIN-144)")
struct ActionLinearSublineTests {
    private static let person = ActionPerson(name: "Marek Lis", speakerID: "2")

    private func field(_ id: String, _ value: ActionValue, suggested: Bool = false) -> ActionField {
        ActionField(
            id: ActionFieldID(rawValue: id), label: .verbatim(id), type: .text, value: value, isSuggested: suggested)
    }

    /// Every field any of the kinds reads, so a line that began to show the person would.
    private func subline(
        _ connector: String, kind: ActionKind = .task, assignee: ActionValue, suggested: Bool = false,
        questions: [ActionQuestion] = []
    ) -> String {
        var item = ActionCards.issue()
        item.kind = kind
        item.connectorID = ConnectorID(rawValue: connector)
        item.questions = questions
        item.fields = [
            field("team", .text("Platforma")), field("project", .text("WEB")), field("list", .text("Praca")),
            field("to", .people([ActionPerson(name: "Ola Nowak", address: "ola@example.com")])),
            field("assignee", assignee, suggested: suggested),
        ]
        return ActionCardPresentation(item, ActionsFixtures.context("App")).subline(open: false)
    }

    @Test("a Linear card names the team and the person", arguments: ["linear", "mcp.linear"])
    func named(connector: String) {
        #expect(subline(connector, assignee: .people([Self.person])) == "App · Platforma · Marek Lis")
    }

    @Test("a person Lintel only suggests, or nobody, leaves the line as it was", arguments: ["linear", "mcp.linear"])
    func unknown(connector: String) {
        #expect(subline(connector, assignee: .people([Self.person]), suggested: true) == "App · Platforma")
        #expect(subline(connector, assignee: .people([])) == "App · Platforma")
        #expect(subline(connector, assignee: .empty) == "App · Platforma")
    }

    @Test("a person the card asks about is not named as if they were known", arguments: ["linear", "mcp.linear"])
    func askedAbout(connector: String) {
        let assignee = ActionFieldID(rawValue: "assignee")
        let asked = [
            ActionQuestion(kind: .unconfirmedPerson, field: assignee, names: ["Marek Lis"]),
            ActionQuestion(kind: .owner, field: assignee),
            // Who said it is open, so whose task it is too.
            ActionQuestion(kind: .owner),
        ]
        for question in asked {
            #expect(
                subline(connector, assignee: .people([Self.person]), questions: [question]) == "App · Platforma",
                "\(question.kind.rawValue) \(question.field?.rawValue ?? "-")")
        }
        let other = ActionQuestion(kind: .uncheckedNumber, field: ActionFieldID(rawValue: "description"))
        let line = subline(connector, assignee: .people([Self.person]), questions: [other])
        #expect(line == "App · Platforma · Marek Lis")
    }

    @Test("a mail, an event, a Jira, a Reminders and another tracker's line are as before")
    func theOthers() {
        let someone = ActionValue.people([Self.person])
        for connector in ["mail.draft", "calendar.mac"] {
            let kind: ActionKind = connector == "mail.draft" ? .mail : .event
            #expect(
                subline(connector, kind: kind, assignee: someone)
                    == subline(connector, kind: kind, assignee: .empty))
        }
        #expect(subline("mail.draft", kind: .mail, assignee: someone) == "to: Ola Nowak · ola@example.com")
        #expect(subline("jira", assignee: someone) == "App · WEB · Marek Lis")
        #expect(subline("reminders.mac", assignee: someone) == "App · Praca")
        #expect(subline("google.tasks", assignee: someone) == "App · Platforma")
    }
}
#endif
