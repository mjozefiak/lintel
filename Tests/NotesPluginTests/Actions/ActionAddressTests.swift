import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// Whose a typed address is (LIN-59). A wrong pair sends an invitation or a mail to somebody else.
@MainActor
@Suite("Notes: whose a typed address is", .hangGuard(after: .seconds(60)), .timeLimit(.minutes(5)))
struct ActionAddressTests {
    struct Case: Sendable, CustomTestStringConvertible {
        /// A name, with `*` when the person has an address already.
        var names: [String]
        var address: String
        var takes: Int?

        var testDescription: String { "\(address) of \(names)" }

        var people: [ActionPerson] {
            names.map { name in
                name.hasSuffix("*")
                    ? ActionPerson(name: String(name.dropLast()), address: "x@example.com") : ActionPerson(name: name)
            }
        }
    }

    /// The only person of a list, who has no address: whether they take it, on an event and on a mail.
    struct Alone: Sendable, CustomTestStringConvertible {
        var name: String
        var local: String
        var event: Bool
        var mail: Bool

        var testDescription: String { "\(local)@ beside \(name)" }
    }

    @Test(
        "with several people whole words decide; a tie or no match leaves the address on its own",
        arguments: [
            Case(names: ["Ola", "Mikołaj"], address: "mikolaj@example.com", takes: 1),
            Case(names: ["Jan", "Janina"], address: "janina@example.com", takes: 1),
            Case(names: ["Jan Kowalski", "Jan Nowak"], address: "jan.nowak@example.com", takes: 1),
            Case(names: ["Ola", "Ada*"], address: "nikola@example.com", takes: nil),
            Case(names: ["Ola", "Ola"], address: "ola@example.com", takes: nil),
            Case(names: ["Tomek", "Ada"], address: "tomek@example.com", takes: 0),
            Case(names: ["Łukasz Żak", "Ada"], address: "lukasz_zak7@example.com", takes: 0),
            // The best match has an address already, so it is somebody new.
            Case(names: ["Ada Nowak*", "Jan"], address: "ada@example.com", takes: nil),
            Case(names: ["Tomek*"], address: "tomek@example.com", takes: nil),
            // Another surname than the only Jan's: it may be somebody else.
            Case(names: ["Jan Kowalski", "Ada"], address: "jan.nowak@example.com", takes: nil),
            Case(names: ["Jan Kowalski", "Ada"], address: "j.kowalski@example.com", takes: 0),
            Case(names: ["Jan Kowalski", "Ada"], address: "kowalski@example.com", takes: 0),
            Case(names: ["Jan Kowalski", "Ada"], address: "jan@example.com", takes: 0),
        ], [ActionKind.event, .mail])
    func whose(_ example: Case, _ kind: ActionKind) {
        #expect(ActionsModel.unaddressed(in: example.people, matching: example.address, of: kind) == example.takes)
    }

    @Test(
        "the only person takes a guest's address that says their name, and a mail's unless it says another",
        arguments: [
            // Their name, whole, whatever the case and the marks.
            Alone(name: "Anna", local: "anna", event: true, mail: true),
            Alone(name: "Bo", local: "bo", event: true, mail: true),
            Alone(name: "Anna", local: "ANNA.K83", event: true, mail: true),
            Alone(name: "Łukasz Żak", local: "zak", event: true, mail: true),
            Alone(name: "Zoë Müller", local: "zoe.muller", event: true, mail: true),
            Alone(name: "Anna Kowalska", local: "anna", event: true, mail: true),
            Alone(name: "Anna Kowalska", local: "anna.k", event: true, mail: true),
            Alone(name: "Anna Kowalska", local: "kowalska", event: true, mail: true),
            Alone(name: "Anna Kowalska", local: "a.kowalska", event: true, mail: true),
            Alone(name: "John Smith", local: "john_smith", event: true, mail: true),
            // An initial with the surname, on either side of it.
            Alone(name: "Anna Kowalska", local: "akowalska", event: true, mail: true),
            Alone(name: "Anna Kowalska", local: "kowalskaa", event: true, mail: true),
            Alone(name: "John Smith", local: "jsmith", event: true, mail: true),
            Alone(name: "Anna Nowak-Kowalska", local: "akowalska.biuro", event: true, mail: true),
            // A beginning in common is no name: it may be Marek's colleague Maria.
            Alone(name: "Marek", local: "maria", event: false, mail: true),
            Alone(name: "Jan", local: "janina", event: false, mail: true),
            Alone(name: "Marek", local: "maria.lis", event: false, mail: false),
            Alone(name: "Tomek", local: "tomasz", event: false, mail: true),
            Alone(name: "Katherine Jones", local: "kat", event: false, mail: true),
            // Nothing of the name, but nothing that surely says another person: a mail asked for this address.
            Alone(name: "Tomek", local: "t.k", event: false, mail: true),
            Alone(name: "Anna", local: "ania", event: false, mail: true),
            Alone(name: "Anna Kowalska", local: "ak", event: false, mail: true),
            Alone(name: "Anna Kowalska", local: "a.k.83", event: false, mail: true),
            Alone(name: "Anna", local: "office", event: false, mail: true),
            Alone(name: "Katarzyna", local: "kasia", event: false, mail: true),
            Alone(name: "William Brown", local: "billy", event: false, mail: true),
            Alone(name: "Anna", local: "jan.x", event: false, mail: true),
            Alone(name: "Anna", local: "jan.li", event: false, mail: true),
            // One letter of a name says nothing.
            Alone(name: "Anna K.", local: "tomek.k", event: false, mail: true),
            // Another person, said with two words.
            Alone(name: "Anna", local: "jan.nowak", event: false, mail: false),
            Alone(name: "Anna Kowalska", local: "jan_nowak", event: false, mail: false),
            Alone(name: "Anna Kowalska", local: "maria.zielinska", event: false, mail: false),
            Alone(name: "John Smith", local: "peter.parker", event: false, mail: false),
            Alone(name: "Tomek", local: "piotr-wisniewski", event: false, mail: false),
            // Their first name with another surname than theirs is somebody else.
            Alone(name: "Jan Kowalski", local: "jan.nowak", event: false, mail: false),
            Alone(name: "Tomek Lis", local: "tomek.baker", event: false, mail: false),
            Alone(name: "Jan Kowalski", local: "jan.kowalski.biuro", event: true, mail: true),
            // Without a surname on the card there is none to disagree with.
            Alone(name: "Anna", local: "anna.nowak", event: true, mail: true),
        ])
    func theOnlyPerson(_ example: Alone) {
        let people = [ActionPerson(name: example.name)]
        let address = example.local + "@example.com"
        #expect((ActionsModel.unaddressed(in: people, matching: address, of: .event) == 0) == example.event)
        #expect((ActionsModel.unaddressed(in: people, matching: address, of: .mail) == 0) == example.mail)
    }

    @Test("a list of another kind takes an address as a guest list does")
    func otherKinds() {
        let tomek = [ActionPerson(name: "Tomek")]
        for kind in [ActionKind.message, .task, .tool] {
            #expect(ActionsModel.unaddressed(in: tomek, matching: "t.k@example.com", of: kind) == nil)
            #expect(ActionsModel.unaddressed(in: tomek, matching: "tomek@example.com", of: kind) == 0)
        }
    }

    // MARK: The whole way through the model

    private let guests = ActionFieldID(rawValue: "guests")
    private let to = ActionFieldID(rawValue: "to")
    private let anna = ActionPerson(name: "Anna")
    private let typed = "jan.nowak@example.com"
    private var jan: ActionPerson { ActionPerson(name: typed, address: typed) }

    private func card(_ kind: ActionKind, people: [ActionPerson], connector: String? = nil) -> ActionItem {
        var item = kind == .event ? ActionCards.event() : ActionCards.mail()
        if let connector { item.connectorID = ConnectorID(rawValue: connector) }
        let field = ActionField(
            id: kind == .event ? guests : to, label: .verbatim("People"), type: .people, value: .people(people))
        item.fields.removeAll { $0.id == field.id }
        item.fields.append(field)
        return item
    }

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func add(_ text: String, to field: ActionFieldID, of item: ActionItem, in rig: ActionsRig) async {
        rig.model.cardHandlers(item.key).typeEntry(field, text)
        await rig.model.addEntry(field, on: item.key)?.value
    }

    /// The box by one person.
    private func add(
        _ text: String, by slot: ActionPersonSlot, to field: ActionFieldID, of item: ActionItem, in rig: ActionsRig
    ) async {
        let handlers = rig.model.cardHandlers(item.key)
        handlers.aimEntry(field, slot)
        handlers.typeAddress(field, slot, text)
        await rig.model.addAddress(of: slot, in: field, on: item.key)?.value
    }

    @Test("an address of somebody else is a second guest, and the first keeps the box for their own")
    func anotherGuest() async throws {
        let item = card(.event, people: [anna])
        let (rig, task) = await shown(item)
        await add(typed, to: guests, of: item, in: rig)
        #expect(rig.source.calls == [.edit(item.key, guests, .people([anna, jan]))])
        let drawn = rig.model.content.presentation(of: try #require(rig.model.items.first))
        // The invitation goes to the one address; who gets none is said, and their "add address" is offered.
        #expect(drawn.guestsNote == ActionStrings.noInvitation("Anna"))
        #expect(!drawn.context.hasCalendarAccount)
        #expect(drawn.context.entryTargets[guests] == nil)

        await add("anna.k@example.com", by: ActionPersonSlot(index: 0, person: anna), to: guests, of: item, in: rig)
        let addressed = ActionPerson(name: "Anna", address: "anna.k@example.com")
        #expect(rig.source.calls.last == .edit(item.key, guests, .people([addressed, jan])))
        task.cancel()
    }

    @Test("an address of somebody else stands beside the recipient of a mail", arguments: ["google", "mail.draft"])
    func anotherRecipient(_ connector: String) async {
        let item = card(.mail, people: [anna], connector: connector)
        let (rig, task) = await shown(item)
        await add(typed, to: to, of: item, in: rig)
        #expect(rig.source.calls == [.edit(item.key, to, .people([anna, jan]))])
        task.cancel()
    }

    @Test("an address in Add Recipient is another recipient, also one that says nobody else (question 148 B)")
    func theRecipientsOwn() async {
        let item = card(.mail, people: [anna], connector: "google")
        let (rig, task) = await shown(item)
        await add("a.k@example.com", to: to, of: item, in: rig)
        let second = ActionPerson(name: "a.k@example.com", address: "a.k@example.com")
        #expect(rig.source.calls == [.edit(item.key, to, .people([anna, second]))])
        task.cancel()
    }

    @Test(
        "an address asked for at a person is theirs, whatever it says",
        arguments: [ActionKind.event, .mail], [false, true])
    func aimed(_ kind: ActionKind, _ hasMore: Bool) async {
        let bo = ActionPerson(name: "Jan Nowak")
        let people = hasMore ? [anna, bo] : [anna]
        let field = kind == .event ? guests : to
        let item = card(kind, people: people)
        let (rig, task) = await shown(item)
        await add(typed, by: ActionPersonSlot(index: 0, person: anna), to: field, of: item, in: rig)
        let addressed = ActionPerson(name: "Anna", address: typed)
        #expect(rig.source.calls == [.edit(item.key, field, .people([addressed] + people.dropFirst()))])
        task.cancel()
    }
}
