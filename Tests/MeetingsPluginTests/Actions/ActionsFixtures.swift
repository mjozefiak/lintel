import Foundation
import LintelKit

@testable import MeetingsPlugin

/// Synthetic meeting data for the actions prompt and parser tests. No name, address or meeting is real.
enum ActionsFixtures {
    static let utc = TimeZone(identifier: "UTC") ?? .gmt
    /// 2026-11-24 02:40 UTC, a Tuesday.
    static let started = Date(timeIntervalSince1970: 1_795_488_000)
    static let secretToken = "sk-live-0123456789abcdef0123456789abcdef"

    static let utterances = [
        NotesUtterance(startMs: 5_000, speaker: "Ja", text: "Dobra, zaczynamy od oferty."),
        NotesUtterance(startMs: 12_000, speaker: "Marek", text: "Ja, wyślesz ofertę do klienta do piątku?"),
        NotesUtterance(startMs: 18_000, speaker: "Ja", text: "Tak, wyślę ofertę do piątku."),
        NotesUtterance(startMs: 26_000, speaker: "Ewa", text: "A ja założę ticket na eksport."),
    ]

    static func native(_ id: String, _ appName: String, _ kind: ActionKind) -> ActionTarget {
        ActionTarget(connectorID: ConnectorID(rawValue: id), appName: appName, content: .native(kind))
    }

    static func tool(_ id: String, _ appName: String, detail: String) -> ActionTarget {
        ActionTarget(
            connectorID: ConnectorID(rawValue: id), appName: appName,
            content: .tool(
                name: "create_issue", title: "Create issue", detail: detail,
                schema: ActionToolSchema(fields: [], fingerprint: "fingerprint")))
    }

    /// Every kind of target `connectors.targets()` can return: two kinds of one app, a task and a record of a CRM,
    /// a catalogue tool and the suggestions list. The prompt may offer only the four native kinds, and
    /// never the record (R2) or the tool (Phase 5).
    static let targets: [ActionPromptTarget] = [
        native("google", "Google", .mail),
        native("google", "Google", .event),
        native("jira", "Jira", .task),
        native("slack", "Slack", .message),
        native("hubspot", "HubSpot", .task),
        native("hubspot", "HubSpot", .record),
        tool("mcp.linear", "Linear", detail: "https://linear.example/acme?token=\(secretToken)"),
        ActionTarget(
            connectorID: ConnectorID(rawValue: "mcp.zapier.suggestions"), appName: "Zapier suggestions",
            content: .suggestions(apps: ["Notion"])),
    ].map(\.promptTarget)

    static func meeting(targets: [ActionPromptTarget] = targets) -> ActionsPrompt.Meeting {
        ActionsPrompt.Meeting(
            startedAt: started, timeZone: utc, speakerLabel: "Ja", language: .polish,
            tasks: ["Wysłać ofertę do klienta do piątku."], targets: targets, utterances: utterances)
    }

    /// A model answer with one valid action of every kind the prompt offers, and two withdrawals.
    static let validAnswer = """
        ```json
        {"actions": [
          {"type": "mail", "target": "google", "quote": "Tak, wyślę ofertę do piątku", "speaker": "Ja", "promised_by": "Ja",
           "title": "Oferta dla klienta", "text": "Wysyłam ofertę do piątku.", "to": ["Marek"],
           "due": "2026-11-27", "date_phrase": "do piątku", "time_phrase": null,
           "people_phrase": "Marek", "condition": null, "task": 1},
          {"type": "event", "target": "google", "quote": "Tak, wyślę ofertę do piątku", "speaker": "Ja", "promised_by": "Ja",
           "title": "Oferta", "text": "", "participants": ["Marek", "Ewa"], "date": "2026-11-27",
           "time": "10:00", "duration_min": 60, "date_phrase": "w piątek", "time_phrase": "o dziesiątej",
           "people_phrase": "Marek i Ewa", "condition": "jeśli budżet przejdzie", "task": null},
          {"type": "task", "target": "jira", "quote": "A ja założę ticket na eksport", "speaker": "Ewa", "promised_by": "Ewa",
           "title": "Eksport", "text": "Ticket na eksport.", "assignee": "Ewa", "due": null,
           "date_phrase": null, "time_phrase": null, "people_phrase": "Ewa", "condition": null, "task": 1},
          {"type": "message", "target": "slack", "quote": "Tak, wyślę ofertę do piątku", "speaker": "Ja", "promised_by": "Ja",
           "title": "", "text": "Oferta idzie do piątku.", "to": ["#sales"],
           "date_phrase": null, "time_phrase": null, "people_phrase": null, "condition": null, "task": null}
        ], "withdrawals": [
          {"quote": "A jednak nie wyślę ankiety", "type": "mail", "title": "Ankieta", "to": ["Ola"]},
          {"quote": "Skreślam ten ticket", "type": "task", "title": "Logo"}
        ]}
        ```
        """
}
