import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The `showActions` route (LIN-59): the Actions tab of the action's meeting, with its card open.
@MainActor
@Suite("Notes: the route to an action", .hangGuard(after: .seconds(60)), .timeLimit(.minutes(5)))
struct NotesActionRouteTests {
    private let other = NoteKey(pluginID: "meetings", id: "a")
    private let second = NoteKey(pluginID: "meetings", id: "two")

    /// The list holds one note only, so the actions' own notes are not on it.
    private func model(_ source: ScriptedActionSource) -> NotesWorkspaceModel {
        let meetings = ScriptedNoteSource(
            "meetings", items: [Fixtures.summary("meetings", "a", secondsAgo: 10, title: "Pricing sync")])
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([meetings])), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), now: { Fixtures.epoch }, calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US"), pageSize: 100)
        environment.actionSources = { [source] }
        return NotesWorkspaceModel(environment: environment)
    }

    private func source() -> ScriptedActionSource {
        let source = ScriptedActionSource()
        source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        source.put([ActionCards.event("later", note: second)], for: second)
        return source
    }

    @Test("the note is selected and stays so, its tab is Actions and the named card is open")
    func opens() async {
        let model = model(source())
        await model.refresh()
        #expect(model.handle(.showActions(ActionCards.key("event"))))
        await model.routeTask?.value
        #expect(model.explorer.selection == .live(ActionCards.note))

        let follow = Task { await model.actions.follow(ActionCards.note) }
        await waitUntil { model.actions.openKey == ActionCards.key("event") }
        #expect(model.actions.isTabSelected)
        await model.refresh()
        #expect(model.explorer.selection == .live(ActionCards.note))
        follow.cancel()
    }

    @Test("no key, and a card that is not there, open the inbox and leave the list's selection")
    func noCardOpensTheInbox() async {
        let model = model(source())
        await model.refresh()
        let selection = model.explorer.selection

        #expect(model.handle(.showActions(nil)))
        #expect(model.explorer.showsInbox)

        for key in [ActionCards.key("gone"), ActionKey(pluginID: "crm", id: "1")] {
            model.explorer.showsInbox = false
            #expect(model.handle(.showActions(key)))
            await model.routeTask?.value
            #expect(model.explorer.showsInbox)
        }
        #expect(model.explorer.selection == selection)
    }

    @Test("with actions switched off there is no inbox to open, and a card that is there still opens")
    func actionsOff() async {
        let source = source()
        source.looks = false
        let model = model(source)
        await model.refresh()
        #expect(!model.handle(.showActions(nil)))
        #expect(!model.handle(.showActions(ActionKey(pluginID: "crm", id: "1"))))
        #expect(model.handle(.showActions(ActionCards.key("gone"))))
        await model.routeTask?.value
        #expect(!model.explorer.showsInbox)

        #expect(model.handle(.showActions(ActionCards.key("mail"))))
        await model.routeTask?.value
        #expect(model.explorer.selection == .live(ActionCards.note))
    }

    @Test("a card opened from the inbox leaves it")
    func cardLeavesTheInbox() async {
        let model = model(source())
        await model.refresh()
        model.showInbox()
        #expect(model.handle(.showActions(ActionCards.key("mail"))))
        await model.routeTask?.value
        #expect(!model.explorer.showsInbox)
    }

    @Test("a note picked, or a second route, while the note is looked for: the older route switches nothing")
    func newerMoveWins() async {
        let source = source()
        let model = model(source)
        await model.refresh()
        let gate = Gate()
        source.inboxGate = gate

        gate.hold(next: 1)
        #expect(model.handle(.showActions(ActionCards.key("mail"))))
        let first = model.routeTask
        await gate.held.wait(atLeast: 1)
        model.select(row: .live(other))
        model.select(row: .live(second))
        gate.release()
        await first?.value
        #expect(model.explorer.selection == .live(second))

        gate.hold(next: 1)
        #expect(model.handle(.showActions(ActionCards.key("mail"))))
        let older = model.routeTask
        await gate.held.wait(atLeast: 2)
        #expect(model.handle(.showActions(ActionCards.key("later"))))
        await model.routeTask?.value
        gate.release()
        await older?.value
        #expect(model.explorer.selection == .live(second))
    }

    @Test("a change not stored yet is saved and still there after a route to another meeting and back")
    func unsavedChangeStays() async {
        let source = source()
        let model = model(source)
        await model.refresh()
        let follow = Task { await model.actions.follow(ActionCards.note) }
        await waitUntil { model.actions.loadedNote == ActionCards.note }
        await model.actions.selectTab(true)?.value
        let mail = ActionCards.key("mail")
        let subject = ActionFieldID(rawValue: "subject")
        let gate = Gate()
        gate.hold(next: 1)
        source.saveGate = gate
        let saver = model.actions.change(mail, .field(subject, .text("New subject")))
        await gate.held.wait(atLeast: 1)

        #expect(model.handle(.showActions(ActionCards.key("later"))))
        await model.routeTask?.value
        follow.cancel()
        let away = Task { await model.actions.follow(second) }
        await waitUntil { model.actions.openKey == ActionCards.key("later") }
        gate.release()
        await saver?.value
        #expect(source.item(mail)?.fields.last?.value == .text("New subject"))
        away.cancel()
    }
}
