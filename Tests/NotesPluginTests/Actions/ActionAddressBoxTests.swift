import Foundation
import LintelKit
import LintelUI
import Testing

@testable import NotesPlugin

/// The box by one person of a mail's "To" or an event's guests, which takes their address (question 148 B).
@MainActor @Suite("The box by a person's address")
struct ActionAddressBoxTests {
    private let to = ActionFieldID(rawValue: "to")
    private let guests = ActionFieldID(rawValue: "guests")
    private let mail = ActionCards.key("mail")

    private let anna = ActionPerson(name: "Anna")
    private let marek = ActionPerson(name: "Marek")
    private let kasia = ActionPerson(name: "Kasia", address: "kasia@example.com")

    private func mailCard(_ people: [ActionPerson]?) -> ActionItem {
        var item = ActionCards.mail()
        item.fields[0].value = people.map { .people($0) } ?? .empty
        return item
    }

    private func slot(_ index: Int, _ person: ActionPerson) -> ActionPersonSlot {
        ActionPersonSlot(index: index, person: person)
    }

    private func drawn(_ item: ActionItem) -> ActionCardPresentation {
        ActionCardPresentation(item, ActionCardContext(appName: "Mail"))
    }

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func context(_ rig: ActionsRig) -> ActionCardContext? { rig.model.content.contexts[mail] }

    private func box(_ rig: ActionsRig) -> ActionPersonSlot? {
        guard let item = rig.model.items.first else { return nil }
        return rig.model.content.presentation(of: item).addressBox(item.fields[0])
    }

    private func people(_ rig: ActionsRig) -> [ActionPerson] {
        guard case .people(let people) = rig.model.items.first?.fields.first?.value else { return [] }
        return people
    }

    /// Return in the box by `slot`.
    private func enter(_ text: String, by slot: ActionPersonSlot, in rig: ActionsRig) async {
        rig.model.cardHandlers(mail).typeAddress(to, slot, text)
        await rig.model.addAddress(of: slot, in: to, on: mail)?.value
    }

    // MARK: 1. Where the box stands

    @Test("the box stands by the first person without an address, and only on a mail's list and an event's guests")
    func whereItStands() {
        let item = mailCard([kasia, anna, marek])
        #expect(drawn(item).addressBox(item.fields[0]) == slot(1, anna))
        for people in [[kasia], []] {
            let item = mailCard(people)
            #expect(drawn(item).addressBox(item.fields[0]) == nil)
        }
        let empty = mailCard(nil)
        #expect(drawn(empty).addressBox(empty.fields[0]) == nil)

        var readOnly = mailCard([anna])
        readOnly.fields[0].isEditable = false
        #expect(drawn(readOnly).addressBox(readOnly.fields[0]) == nil)

        func field(_ id: String) -> ActionField {
            ActionField(id: ActionFieldID(rawValue: id), label: .verbatim(id), type: .people, value: .people([anna]))
        }
        var event = ActionCards.event()
        event.fields += [field("guests"), field("participants")]
        #expect(drawn(event).addressBox(field("guests")) == slot(0, anna))
        #expect(drawn(event).addressBox(field("participants")) == nil)
        #expect(drawn(ActionCards.issue()).addressBox(field("guests")) == nil)
    }

    // MARK: 2. Whose address it is

    @Test("an address goes to the person by the box, whatever its letters, and the box goes to the next one")
    func byThePlace() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        // It reads as Marek's; the box stands by Anna.
        await enter("marek@example.com", by: slot(0, anna), in: rig)
        #expect(people(rig) == [ActionPerson(name: "Anna", address: "marek@example.com"), marek])
        #expect(box(rig) == slot(1, marek))
        #expect(context(rig)?.addressEntries[to] == nil)

        await enter("anna@example.com", by: slot(1, marek), in: rig)
        #expect(people(rig).last == ActionPerson(name: "Marek", address: "anna@example.com"))
        #expect(box(rig) == nil)
    }

    @Test("of two people with one name the address goes to the one the box stood by")
    func oneName() async {
        let ola = ActionPerson(name: "Ola")
        let (rig, task) = await shown(mailCard([ola, ola]))
        defer { task.cancel() }
        #expect(box(rig) == slot(0, ola))
        rig.model.cardHandlers(mail).aimEntry(to, slot(1, ola))
        #expect(box(rig) == slot(1, ola))
        await enter("ola.b@example.com", by: slot(1, ola), in: rig)
        #expect(people(rig) == [ola, ActionPerson(name: "Ola", address: "ola.b@example.com")])
        #expect(box(rig) == slot(0, ola))
    }

    @Test("Return after the last of the list leaves the box with whoever still has none")
    func backToTheFirst() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        rig.model.cardHandlers(mail).aimEntry(to, slot(1, marek))
        await enter("marek@example.com", by: slot(1, marek), in: rig)
        #expect(box(rig) == slot(0, anna))
    }

    // MARK: 3. What was typed for one person

    @Test("what was started for one person does not go to another, and is back with the box")
    func itStaysWithThem() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.typeAddress(to, slot(0, anna), "anna@")
        handlers.aimEntry(to, slot(1, marek))
        #expect(box(rig) == slot(1, marek))
        #expect(context(rig)?.addressEntries[to]?[slot(1, marek)] == nil)
        #expect(context(rig)?.addressProblems[to]?[slot(1, marek)] == nil)

        handlers.aimEntry(to, slot(0, anna))
        #expect(context(rig)?.addressEntries[to] == [slot(0, anna): "anna@"])
        #expect(context(rig)?.addressProblems[to]?[slot(0, anna)] == ActionStrings.fieldNotAnAddress("anna@"))
        #expect(rig.source.calls.isEmpty)
    }

    // MARK: 4. Add Recipient and Add Guest

    @Test("Add Recipient adds somebody new and takes only an address, Add Guest a name too")
    func theAddBox() async {
        let (rig, task) = await shown(mailCard([anna]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.typeEntry(to, "Jan")
        await rig.model.addEntry(to, on: mail)?.value
        #expect(context(rig)?.entryProblems[to] == ActionStrings.fieldNotAnAddress("Jan"))
        handlers.typeEntry(to, "anna@example.com")
        await rig.model.addEntry(to, on: mail)?.value
        #expect(people(rig) == [anna, ActionPerson(name: "anna@example.com", address: "anna@example.com")])

        var event = ActionCards.event()
        event.fields.append(
            ActionField(id: guests, label: .verbatim("Guests"), type: .people, value: .people([anna])))
        let (second, other) = await shown(event)
        defer { other.cancel() }
        let key = event.key
        second.model.cardHandlers(key).typeEntry(guests, "Jan")
        await second.model.addEntry(guests, on: key)?.value
        second.model.cardHandlers(key).typeEntry(guests, "anna@example.com")
        await second.model.addEntry(guests, on: key)?.value
        let expected = [
            anna, ActionPerson(name: "Jan"), ActionPerson(name: "anna@example.com", address: "anna@example.com"),
        ]
        #expect(second.source.calls.last == .edit(key, guests, .people(expected)))
    }

    // MARK: 5. A known address, and the cross

    @Test("a known address is opened to be corrected; Escape keeps the old one")
    func corrected() async {
        let (rig, task) = await shown(mailCard([anna, kasia]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.aimEntry(to, slot(1, kasia))
        #expect(box(rig) == slot(1, kasia))
        handlers.typeAddress(to, slot(1, kasia), "kas")
        handlers.cancelAddress(to, slot(1, kasia))
        #expect(context(rig)?.addressEntries[to] == nil)
        #expect(box(rig) == slot(0, anna))
        #expect(rig.source.calls.isEmpty)

        handlers.aimEntry(to, slot(1, kasia))
        await enter("k.nowak@example.com", by: slot(1, kasia), in: rig)
        #expect(people(rig).last == ActionPerson(name: "Kasia", address: "k.nowak@example.com"))
    }

    @Test("Escape by the second person without an address leaves the box with them")
    func escapeStays() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.aimEntry(to, slot(1, marek))
        handlers.typeAddress(to, slot(1, marek), "mar")
        handlers.cancelAddress(to, slot(1, marek))
        #expect(context(rig)?.addressEntries[to] == nil)
        #expect(box(rig) == slot(1, marek))
    }

    /// A cleared address is gone; only somebody named by the address keeps it.
    @Test("an emptied box takes the address away, unless the address is all there is of them")
    func emptied() async {
        let typed = ActionPerson(name: "jan@example.com", address: "jan@example.com")
        let (rig, task) = await shown(mailCard([kasia, typed]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.aimEntry(to, slot(0, kasia))
        await enter("", by: slot(0, kasia), in: rig)
        #expect(people(rig) == [ActionPerson(name: "Kasia"), typed])

        handlers.aimEntry(to, slot(1, typed))
        await enter("", by: slot(1, typed), in: rig)
        #expect(people(rig).last == typed)

        await enter("jan.k@example.com", by: slot(1, typed), in: rig)
        #expect(people(rig).last == ActionPerson(name: "jan.k@example.com", address: "jan.k@example.com"))
    }

    @Test("the cross takes a person away with their address, and what was typed for another stays with them")
    func theCross() async {
        let (rig, task) = await shown(mailCard([kasia, marek]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.typeAddress(to, slot(1, marek), "mar")
        await rig.model.removePerson(at: 0, of: to, on: mail)?.value
        #expect(people(rig) == [marek])
        #expect(context(rig)?.addressEntries[to] == [slot(0, marek): "mar"])

        await rig.model.removePerson(at: 0, of: to, on: mail)?.value
        #expect(people(rig).isEmpty)
        #expect(context(rig)?.addressEntries[to] == nil)
    }

    // MARK: 11. The card's question

    @Test("a person picked under the card's question takes the list's boxes and what was typed in them")
    func picked() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        rig.model.cardHandlers(mail).typeAddress(to, slot(1, marek), "mar")
        let chosen = ActionSpeaker.Candidate(id: "7", name: "Jonas")
        await rig.model.pick(chosen, for: to, on: mail)?.value
        #expect(people(rig).map(\.name) == ["Jonas"])
        #expect(context(rig)?.addressEntries[to] == nil)
        #expect(context(rig)?.entryTargets[to] == nil)
        #expect(box(rig)?.index == 0)
    }

    // MARK: 6. A click sends no older version

    @Test("a bad address stays with its sentence, and the click sends nothing")
    func badAddress() async {
        let (rig, task) = await shown(mailCard([anna, marek]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.typeAddress(to, slot(1, marek), "marek@")
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls.isEmpty)
        #expect(context(rig)?.addressEntries[to] == [slot(1, marek): "marek@"])
        #expect(context(rig)?.addressProblems[to]?[slot(1, marek)] == ActionStrings.fieldNotAnAddress("marek@"))
        // It is on screen with why, not waiting behind the first person's box.
        #expect(box(rig) == slot(1, marek))
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls.isEmpty)
    }

    @Test("an address still in a person's box goes on the card at the click, and the next click opens the draft")
    func unfinished() async {
        let (rig, task) = await shown(mailCard([anna]))
        defer { task.cancel() }
        rig.model.cardHandlers(mail).typeAddress(to, slot(0, anna), "anna@example.com")
        await rig.model.approveOpenCard()?.value
        await waitUntil { context(rig)?.awaitsSave == false }
        let addressed = ActionPerson(name: "Anna", address: "anna@example.com")
        #expect(rig.source.calls == [.edit(mail, to, .people([addressed]))])
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls.count == 2)
    }

    @Test("an emptied box of a known address holds the click too")
    func emptiedHoldsTheClick() async {
        let (rig, task) = await shown(mailCard([kasia]))
        defer { task.cancel() }
        let handlers = rig.model.cardHandlers(mail)
        handlers.aimEntry(to, slot(0, kasia))
        handlers.typeAddress(to, slot(0, kasia), "")
        await rig.model.approveOpenCard()?.value
        await waitUntil { context(rig)?.awaitsSave == false }
        #expect(rig.source.calls == [.edit(mail, to, .people([ActionPerson(name: "Kasia")]))])
    }

    // MARK: 7, 9. Under the field, and the card's state

    @Test("under a mail's list: the draft takes the address too; a card that asks keeps its question")
    func theLineUnderTheField() {
        var item = mailCard([anna, marek])
        #expect(drawn(item).fieldNote(item.fields[0]) == ActionStrings.addressInDraft)
        // Start has no box and names who.
        #expect(drawn(item).addressNote(item.fields[0]) == ActionStrings.noAddress("Anna, Marek"))
        item.questions = [ActionQuestion(kind: .missingAddress, field: to)]
        #expect(drawn(item).fieldNote(item.fields[0]) == nil)
        #expect(drawn(item).addressBox(item.fields[0]) == slot(0, anna))
    }

    @Test("a mail without an address is ready as it was, with the same button")
    func theStateIsTheSame() {
        let known = drawn(mailCard([kasia]))
        let bare = drawn(mailCard([anna]))
        #expect(bare.status == known.status)
        #expect(bare.buttons == known.buttons)
        #expect(context(invalidOf: bare).isEmpty)
    }

    private func context(invalidOf presentation: ActionCardPresentation) -> Set<ActionFieldID> {
        presentation.context.invalidFields
    }

    // MARK: 8. The closed card

    @Test("a closed mail says whose address is missing")
    func closedMail() {
        func line(_ people: [ActionPerson]?) -> String { drawn(mailCard(people)).subline }
        #expect(line([anna]) == "To: Anna (no address)")
        #expect(line([anna, marek]) == "To: Anna and Marek (2 without an address)")
        #expect(line([kasia, marek]) == "To: Kasia and Marek (1 without an address)")
        #expect(line([kasia]) == "To: Kasia · kasia@example.com")
        let typed = ActionPerson(name: "jan@example.com", address: "jan@example.com")
        #expect(line([typed]) == "To: jan@example.com")
        #expect(line([kasia, typed]) == "To: Kasia and jan@example.com")
        #expect(line([]) == "To: —")
        #expect(line(nil) == "To: —")
    }

    @Test("Start's line and a closed event are as before")
    func theOtherLines() {
        let item = mailCard([anna, marek])
        let start = ActionCardPresentation(item, ActionCardContext(appName: "Mail"), isOfStart: true)
        #expect(start.subline == "To: Anna, Marek")
        func event(_ people: [ActionPerson]) -> String {
            var item = ActionCards.event()
            item.fields.append(
                ActionField(id: guests, label: .verbatim("Guests"), type: .people, value: .people(people)))
            return drawn(item).subline
        }
        #expect(event([anna]) == event([ActionPerson(name: "Anna", address: "anna@example.com")]))
    }
}
