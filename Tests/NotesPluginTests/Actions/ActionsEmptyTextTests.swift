import Foundation
import LintelKit
import Synchronization
import Testing

@testable import NotesPlugin

/// The connected apps as the empty tab sees them: the targets the model is given, which the user can change.
private final class AppTargets: ActionConnectors, Sendable {
    private let state = Mutex((targets: [ActionTarget](), watchers: [AsyncStream<Void>.Continuation]()))
    private let none = NoConnectors()

    static let mailAndCalendar = [
        ActionTarget(connectorID: ConnectorID(rawValue: "mail.draft"), appName: "Mail", content: .native(.mail)),
        ActionTarget(connectorID: ConnectorID(rawValue: "calendar.mac"), appName: "Calendar", content: .native(.event)),
    ]
    static let withTracker =
        mailAndCalendar + [
            ActionTarget(connectorID: ConnectorID(rawValue: "linear"), appName: "Linear", content: .native(.task))
        ]

    init(_ targets: [ActionTarget]) { state.withLock { $0.targets = targets } }

    func connect(_ targets: [ActionTarget]) {
        let watchers = state.withLock {
            $0.targets = targets
            return $0.watchers
        }
        for watcher in watchers { watcher.yield() }
    }

    func targets() async -> [ActionTarget] { state.withLock { $0.targets } }
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        state.withLock { $0.watchers.append(continuation) }
        return stream
    }

    func preferredMailAccount() async -> ActionAccount? { nil }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        await none.execute(draft, context: context)
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary { await none.status(of: connector) }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution { await none.openDraft(draft) }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        await none.sendToAutomation(draft, context: context, automation: automation)
    }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        await none.prepareSuggestion(proposal)
    }
}

/// What the Actions tab says when a meeting has no actions (LIN-124): of tickets only with an app for them, and
/// "Your tasks are in Notes." only when this meeting's notes have tasks.
@MainActor
@Suite("Notes: what the empty Actions tab says", .timeLimit(.minutes(1)))
struct ActionsEmptyTextTests {
    nonisolated private static let plain = "Lintel heard no email to send and no meeting to book."
    nonisolated private static let tracker =
        "Lintel didn’t hear an email to send, a meeting to set up or a ticket to create."
    nonisolated private static let inNotes = "Your tasks are in Notes."

    @Test(
        "each of the four sentences",
        arguments: [
            (false, false, plain), (false, true, "\(plain) \(inNotes)"),
            (true, false, tracker), (true, true, "\(tracker) \(inNotes)"),
        ])
    func sentences(takesTasks: Bool, hasNoteTasks: Bool, text: String) {
        let content = ActionsTabContent(status: .empty, takesTasks: takesTasks, hasNoteTasks: hasNoteTasks)
        #expect(content.emptyText == text)
    }

    @Test("the apps the model is given decide about tickets, and connecting one changes the sentence")
    func appsDecide() async {
        let apps = AppTargets(AppTargets.mailAndCalendar)
        let rig = ActionsRig(connectors: apps)
        rig.source.put([], for: ActionCards.note, status: .empty)
        let task = await rig.follow(ActionCards.note)
        #expect(rig.model.content(noteHasTasks: false).emptyText == Self.plain)
        #expect(rig.model.content(noteHasTasks: true).emptyText == "\(Self.plain) \(Self.inNotes)")

        apps.connect(AppTargets.withTracker)
        await waitUntil { rig.model.content(noteHasTasks: false).takesTasks }
        #expect(rig.model.content(noteHasTasks: false).emptyText == Self.tracker)

        apps.connect(AppTargets.mailAndCalendar)
        await waitUntil { !rig.model.content(noteHasTasks: false).takesTasks }
        #expect(rig.model.content(noteHasTasks: false).emptyText == Self.plain)
        task.cancel()
    }

    private func document(_ layers: [NoteLayer]) -> NoteDocumentModel {
        let document = NoteDocumentModel(id: .live(ActionCards.note))
        document.apply(
            NoteContent(
                summary: Fixtures.summary("meetings", "one", secondsAgo: 1), layers: layers, speakers: [], details: []))
        return document
    }

    private func notes(_ markdown: String) -> NoteLayer {
        NoteLayer(id: "notes", author: .agent, markdown: markdown, version: "1")
    }

    private let transcript = NoteLayer(id: "transcript", author: .stt, markdown: "- [ ] said aloud", version: "1")

    @Test("notes that are not written yet have no tasks, whatever the transcript looks like")
    func noNotesYet() {
        #expect(!document([]).hasNoteTasks)
        #expect(!document([transcript]).hasNoteTasks)
        #expect(!NoteDocumentModel(id: .live(ActionCards.note)).hasNoteTasks)
    }

    @Test("a note that was removed has no tasks")
    func removed() {
        let document = document([notes("- [ ] Send the plan")])
        #expect(document.hasNoteTasks)
        document.apply(nil)
        #expect(!document.hasNoteTasks)
    }

    @Test("notes the user deleted the tasks from have none", arguments: ["Ship it.", "", "- Send the plan", "[ ] no"])
    func tasksDeleted(markdown: String) {
        #expect(!document([notes(markdown)]).hasNoteTasks)
    }

    @Test(
        "an open or a done task counts, also nested and while the transcript is on screen",
        arguments: ["## Tasks\n\n- [ ] Send the plan", "- [x] Send the plan", "- Plan\n  - [ ] Send it"])
    func tasks(markdown: String) {
        let document = document([notes(markdown), transcript])
        #expect(document.hasNoteTasks)
        document.selectLayer("transcript")
        #expect(document.hasNoteTasks)
    }

    @Test("while the notes are edited, the editor's text says whether there are tasks")
    func edited() {
        let document = document([notes("- [ ] Send the plan")])
        document.setEditorText("Nothing to do.")
        #expect(!document.hasNoteTasks)
        document.setEditorText("- [ ] Another")
        #expect(document.hasNoteTasks)
    }
}
