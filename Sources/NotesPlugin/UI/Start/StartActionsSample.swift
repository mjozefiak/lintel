#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// DEBUG only: invented actions for Start (`--qa-setting plugins.notes.qaStartActions=waiting|done|failed`,
/// `docs/qa.md`). It only reads: every change is refused, so nothing can be approved or sent from it. The design
/// gallery draws Start over it too. The people and companies do not exist.
struct NotesQAStartActions: ActionSource {
    enum Mode: String, Sendable {
        /// Seven actions of two meetings wait.
        case waiting
        /// Nothing waits.
        case done
        /// The actions cannot be read.
        case failed
    }

    struct Failure: Error {}

    let mode: Mode
    let items: [ActionItem]
    /// Where the meeting's detection stands; a meeting has its Actions tab only once one ran (the design gallery).
    var detection: ActionDetectionStatus = .none
    /// The offer of a meeting nobody searched, and why it was not searched by itself.
    var first: ActionFirstSearch?
    var wait: ActionSearchWait?
    let pluginID = NoteCollection.meetingPlugin
    let detectorName = "This Mac"

    /// - Parameter meetings: the two meetings the actions came from, the newer one first; by default the fixture
    ///   meetings of `--qa-notes`, so a click opens a note there.
    @MainActor
    init(
        mode: Mode, now: Date,
        meetings: (NoteKey, NoteKey) = (NotesQAFixtures.summaryID, NotesQAFixtures.meetingID)
    ) {
        self.mode = mode
        items = mode == .done ? [] : Self.sample(now: now, newer: meetings.0, older: meetings.1)
    }

    /// The design gallery's own cards, which wait unless they are done.
    init(items: [ActionItem]) {
        mode = .waiting
        self.items = items
    }

    static func appName(_ connector: ConnectorID) -> String? {
        switch connector.rawValue {
        case "google": "Gmail"
        case "jira": "Jira"
        case "mcp.linear": "Linear"
        case "reminders": "Reminders"
        case "calendar.mac": "Calendar"
        default: nil
        }
    }

    // MARK: Reading

    func actions(for note: NoteKey) async throws -> [ActionItem] {
        guard mode != .failed else { throw Failure() }
        return items.filter { $0.noteKey == note }
    }

    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] {
        guard mode != .failed else { throw Failure() }
        let start = after.flatMap { key in items.firstIndex { $0.key == key }.map { $0 + 1 } } ?? 0
        return Array(items.dropFirst(start).prefix(limit))
    }

    func waitingCount() async -> Int {
        mode == .waiting ? items.filter(StartActions.waits).count : 0
    }

    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { detection }
    func firstSearch(for note: NoteKey) async -> ActionFirstSearch? { first }
    func findFirstActions(for note: NoteKey, with assistant: ActionAssistant?) async throws { throw Failure() }
    func searchWait(for note: NoteKey) async -> ActionSearchWait? { wait }

    // MARK: Nothing changes

    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        throw Failure()
    }
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem { throw Failure() }
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem { throw Failure() }
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        throw Failure()
    }
    func undo(_ key: ActionKey) async throws { throw Failure() }
    func dismiss(_ key: ActionKey) async throws { throw Failure() }
    func restore(_ key: ActionKey) async throws { throw Failure() }
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        throw Failure()
    }
    func copyText(_ key: ActionKey) async throws { throw Failure() }
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        throw Failure()
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem { throw Failure() }
    func markSeen(_ note: NoteKey) async {}
    func retryDetection(for note: NoteKey) async throws { throw Failure() }

    // MARK: The invented cards

    @MainActor
    private static func sample(now: Date, newer: NoteKey, older: NoteKey) -> [ActionItem] {
        func text(_ english: String, _ polish: String) -> String {
            GalleryRenderer.processLanguage == "pl" ? polish : english
        }
        func field(_ id: String, _ english: String, _ polish: String, _ type: ActionFieldType, _ value: ActionValue)
            -> ActionField
        {
            ActionField(
                id: ActionFieldID(rawValue: id), label: .verbatim(text(english, polish)), type: type, value: value)
        }
        func item(
            _ id: String, _ note: NoteKey, _ kind: ActionKind, _ connector: String, _ title: String,
            _ fields: [ActionField], state: ActionState = .ready
        ) -> ActionItem {
            ActionItem(
                key: ActionKey(pluginID: NoteCollection.meetingPlugin, id: id), noteKey: note, kind: kind,
                connectorID: ConnectorID(rawValue: connector), title: title,
                quote: ActionQuote(text: title), speaker: ActionSpeaker(name: text("You", "Ty"), role: .`self`),
                fields: fields, layout: .native(kind), viaLine: "", revision: "1", state: state, createdAt: now)
        }
        func choice(_ title: String) -> ActionValue { .choice(ActionChoice(id: title, title: title)) }
        func mail(_ id: String, _ note: NoteKey, _ title: String, to: String, state: ActionState = .ready)
            -> ActionItem
        {
            var mail = item(
                id, note, .mail, "google", title,
                [field("to", "To", "Do", .people, .people([ActionPerson(name: to)]))], state: state)
            // The Gmail account could send it, so Start has "Review…" and no draft button.
            mail.accountChoices = [
                ActionAccount(
                    id: "sample", connectorID: ConnectorID(rawValue: "google"), appName: "Gmail",
                    address: "me@example.com")
            ]
            return mail
        }
        let tomorrow = now.addingTimeInterval(86_400)
        return [
            mail(
                "price-list", newer, text("Email Sigrid the price list", "Mail do Sigrid z cennikiem"),
                to: "Sigrid Berg"),
            item(
                "schedule", newer, .task, "jira",
                text("Ticket: new delivery schedule", "Zgłoszenie: nowy harmonogram dostaw"),
                [
                    field("project", "Project", "Projekt", .choice, choice("OPS · Delivery")),
                    field("assignee", "Assignee", "Przypisane do", .choice, choice("Marek Lis")),
                ], state: .needsYou),
            item(
                "recruiter", newer, .task, "reminders",
                text("Reminder: call the recruiter", "Przypomnienie: zadzwonić do rekrutera"),
                [field("list", "List", "Lista", .choice, choice(text("Work", "Praca")))]),
            item(
                "review", older, .event, "calendar.mac",
                text("Book the release review", "Zarezerwować przegląd wydania"),
                [
                    field(
                        "when", "When", "Kiedy", .timeRange,
                        .timeRange(ActionTimeRange(start: tomorrow, end: tomorrow.addingTimeInterval(1_800))))
                ]),
            item(
                "export", older, .task, "mcp.linear",
                text("Invoice export follow-up", "Eksport faktur: dalsze kroki"),
                [field("team", "Team", "Zespół", .choice, choice("Harbor"))], state: .notConnected),
            mail(
                "demo", older, text("Send the demo build to QA", "Wysłać wersję demo do testów"), to: "Ola Nowak",
                state: .failed(.offline)),
            item(
                "checklist", older, .task, "mcp.linear",
                text("Update the release checklist", "Zaktualizować listę przed wydaniem"),
                [field("team", "Team", "Zespół", .choice, choice("Harbor"))]),
        ]
    }
}
#endif
