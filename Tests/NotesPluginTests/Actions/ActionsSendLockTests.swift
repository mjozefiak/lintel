import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// Nothing is sent or opened as a draft while a change of the card waits to be saved, or after one failed: the source
/// would send the card as it stored it, not as the screen shows it (LIN-59).
@MainActor
@Suite("Notes: an unsaved change of an action card", .timeLimit(.minutes(1)))
struct ActionsSendLockTests {
    private let mail = ActionCards.key("mail")
    private let event = ActionCards.key("event")
    private let subject = ActionFieldID(rawValue: "subject")

    private func opened() async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func buttons(_ rig: ActionsRig, _ key: ActionKey) -> [ActionButton.ID: Bool] {
        let content = rig.model.content
        guard let item = content.items.first(where: { $0.key == key }) else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: content.presentation(of: item).buttons.map { ($0.id, $0.isEnabled) })
    }

    private func value(_ rig: ActionsRig, _ key: ActionKey, _ field: ActionFieldID) -> ActionValue? {
        rig.model.items.first { $0.key == key }?.fields.first { $0.id == field }?.value
    }

    private func sends(_ rig: ActionsRig) -> [ScriptedActionSource.Call] {
        rig.source.calls.filter {
            switch $0 {
            case .approve, .openAsDraft: true
            default: false
            }
        }
    }

    @Test("a changed field and Command-Return at once send nothing; once saved, a click sends the new text once")
    func waitingChangeLocks() async {
        let (rig, task) = await opened()
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.saveGate = gate

        let save = rig.model.change(mail, .field(subject, .text("New subject")))
        await rig.model.approveOpenCard()?.value
        let handlers = rig.model.cardHandlers(mail)
        handlers.approve()
        handlers.openAsDraft()
        handlers.tryAgain()
        await gate.held.wait(atLeast: 1)
        #expect(sends(rig).isEmpty)
        #expect(buttons(rig, mail)[.openAsDraft] == false)
        #expect(value(rig, mail, subject) == .text("New subject"))
        // The other card waits for nothing.
        #expect(buttons(rig, event)[.approve] == true)

        gate.release()
        await save?.value
        #expect(buttons(rig, mail)[.openAsDraft] == true)
        let revision = rig.source.item(mail)?.revision ?? ""
        await rig.model.approveOpenCard()?.value
        #expect(sends(rig) == [.openAsDraft(mail, revision: revision, account: nil)])
        #expect(revision != "1")
        task.cancel()
    }

    @Test("a save that failed keeps the typed text, says so and keeps that card locked, not the other one")
    func failedSaveLocks() async {
        let (rig, task) = await opened()
        rig.source.failingEdits = [subject]

        await rig.model.change(mail, .field(subject, .text("Typed")))?.value
        #expect(value(rig, mail, subject) == .text("Typed"))
        #expect(rig.model.content.contexts[mail]?.saveFailure == ActionStrings.saveFailed)
        #expect(buttons(rig, mail)[.openAsDraft] == false)
        await rig.model.approveOpenCard()?.value
        rig.model.cardHandlers(mail).openAsDraft()
        #expect(sends(rig).isEmpty)
        #expect(rig.model.content.contexts[event]?.saveFailure == nil)
        #expect(buttons(rig, event)[.approve] == true)

        rig.source.failingEdits = []
        await rig.model.change(mail, .field(subject, .text("Typed again")))?.value
        #expect(rig.model.content.contexts[mail]?.saveFailure == nil)
        #expect(buttons(rig, mail)[.openAsDraft] == true)
        task.cancel()
    }

    @Test("a failed change goes again with the next one, so no click sends the old value of it")
    func failedChangeIsRetried() async {
        let (rig, task) = await opened()
        let recipients = ActionFieldID(rawValue: "to")
        rig.source.failingEdits = [subject]
        await rig.model.change(mail, .field(subject, .text("Kept")))?.value

        rig.source.failingEdits = []
        await rig.model.change(
            mail, .field(recipients, .people([ActionPerson(name: "Bo", address: "bo@example.com")])))?
            .value
        #expect(rig.source.item(mail)?.fields.first { $0.id == subject }?.value == .text("Kept"))
        #expect(rig.model.content.contexts[mail]?.saveFailure == nil)
        task.cancel()
    }

    @Test("of the changes of one field made while it is saved, the last one is sent")
    func laterChangeWins() async {
        let (rig, task) = await opened()
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.saveGate = gate

        let save = rig.model.change(mail, .field(subject, .text("a")))
        await gate.held.wait(atLeast: 1)
        rig.model.change(mail, .field(subject, .text("ab")))
        rig.model.change(mail, .field(subject, .text("abc")))
        #expect(value(rig, mail, subject) == .text("abc"))
        gate.release()
        await save?.value

        #expect(
            rig.source.calls == [.edit(mail, subject, .text("a")), .edit(mail, subject, .text("abc"))])
        #expect(value(rig, mail, subject) == .text("abc"))
        task.cancel()
    }

    @Test("text that cannot be read stays with the card and locks it")
    func unreadableText() async {
        let (rig, task) = await opened()
        rig.model.cardHandlers(mail).unreadable(subject, "12,,5")
        #expect(rig.model.content.contexts[mail]?.typedText == [subject: "12,,5"])
        rig.model.toggle(event)
        rig.model.toggle(mail)
        #expect(buttons(rig, mail)[.openAsDraft] == false)
        await rig.model.approveOpenCard()?.value
        rig.model.cardHandlers(mail).openAsDraft()
        #expect(sends(rig).isEmpty)

        rig.model.cardHandlers(mail).unreadable(subject, nil)
        #expect(buttons(rig, mail)[.openAsDraft] == true)
        task.cancel()
    }

    @Test("a double click approves once")
    func doubleClick() async {
        let (rig, task) = await opened()
        rig.model.toggle(event)
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.approveGate = gate

        let handlers = rig.model.cardHandlers(event)
        let first = rig.model.approveOpenCard()
        handlers.approve()
        await gate.held.wait(atLeast: 1)
        #expect(buttons(rig, event)[.approve] == false)
        gate.release()
        await first?.value
        #expect(sends(rig) == [.approve(event, revision: "1", account: nil)])
        task.cancel()
    }

    @Test("a click names the revision the card showed, also when it changed in another window meanwhile")
    func staleRevision() async {
        let (rig, task) = await opened()
        rig.model.toggle(event)
        let shown = rig.model.cardHandlers(event)
        rig.source.changeElsewhere(event) { $0.title = "Changed" }
        await waitUntil { rig.model.items.first { $0.key == event }?.title == "Changed" }

        shown.approve()
        await waitUntil { rig.model.content.contexts[event]?.awaitsSave == false }
        #expect(sends(rig) == [.approve(event, revision: "1", account: nil)])
        #expect(rig.source.item(event)?.state == .ready)
        task.cancel()
    }

    @Test(
        "a text typed into Add recipient without Return: the click adds it and sends nothing, the next one sends both")
    func typedRecipient() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        let mail = ActionCards.key("mail")
        let to = ActionFieldID(rawValue: "to")

        rig.model.cardHandlers(mail).typeEntry(to, "bo@example.com")
        // The text outlives the card being closed.
        rig.model.toggle(mail)
        rig.model.toggle(mail)
        #expect(rig.model.content.contexts[mail]?.pendingEntries == [to: "bo@example.com"])

        #expect(rig.model.approveOpenCard() == nil)
        await waitUntil { rig.model.content.contexts[mail]?.awaitsSave == false }
        let both = ActionValue.people([
            ActionPerson(name: "Ada", address: "ada@example.com"),
            ActionPerson(name: "bo@example.com", address: "bo@example.com"),
        ])
        #expect(rig.source.calls == [.edit(mail, to, both)])
        #expect(rig.model.content.contexts[mail]?.pendingEntries.isEmpty == true)

        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls == [.edit(mail, to, both), .openAsDraft(mail, revision: "2", account: nil)])
        task.cancel()
    }

    @Test("a text that is no address stays in the box, the card says why, and nothing is sent")
    func typedName() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        let mail = ActionCards.key("mail")
        let to = ActionFieldID(rawValue: "to")

        rig.model.cardHandlers(mail).typeEntry(to, "bo")
        #expect(rig.model.approveOpenCard() == nil)
        #expect(rig.model.approveOpenCard() == nil)
        #expect(rig.model.content.contexts[mail]?.entryProblems == [to: ActionStrings.fieldNotAnAddress("bo")])
        #expect(rig.model.content.contexts[mail]?.pendingEntries == [to: "bo"])
        #expect(rig.source.calls.isEmpty)

        rig.model.cardHandlers(mail).typeEntry(to, "")
        #expect(rig.model.content.contexts[mail]?.entryProblems.isEmpty == true)
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls == [.openAsDraft(mail, revision: "1", account: nil)])
        task.cancel()
    }

    @Test("a draft that did not open stays said after the list is read again, until the next click")
    func draftDidNotOpen() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        let mail = ActionCards.key("mail")

        rig.source.draftAnswer = .failed(.serverError)
        await rig.model.approveOpenCard()?.value
        await rig.model.reload()
        #expect(rig.model.content.contexts[mail]?.draftFailure == ActionStrings.draftFailed)

        rig.source.draftAnswer = nil
        await rig.model.approveOpenCard()?.value
        #expect(rig.model.content.contexts[mail]?.draftFailure == nil)
        let done = try #require(rig.model.items.first)
        #expect(rig.model.content.presentation(of: done).status.text == ActionStrings.statusDraft)
        #expect(ActionStrings.statusDraft != ActionStrings.statusSent)
        task.cancel()
    }

    @Test("a person without an address: the card says so, and an address typed in their box becomes theirs")
    func addressForPerson() async throws {
        let rig = ActionsRig()
        var item = ActionCards.mail()
        item.fields[0].value = .people([ActionPerson(name: "Tomek")])
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        let mail = ActionCards.key("mail")
        let to = ActionFieldID(rawValue: "to")
        func note() throws -> String? {
            let item = try #require(rig.model.items.first)
            return rig.model.content.presentation(of: item).addressNote(item.fields[0])
        }
        #expect(try note() == ActionStrings.noAddress("Tomek"))
        // Ready as it is: the draft opens without that address.
        #expect(rig.model.content.contexts[mail]?.invalidFields.isEmpty == true)

        let slot = ActionPersonSlot(index: 0, person: ActionPerson(name: "Tomek"))
        rig.model.cardHandlers(mail).typeAddress(to, slot, "tomek@example.com")
        await rig.model.addAddress(of: slot, in: to, on: mail)?.value
        #expect(
            rig.source.calls == [.edit(mail, to, .people([ActionPerson(name: "Tomek", address: "tomek@example.com")]))])
        #expect(try note() == nil)
        task.cancel()
    }
}
