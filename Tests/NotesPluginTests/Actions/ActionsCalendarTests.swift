import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// An event for the calendar of this Mac (LIN-59): it invites nobody, and macOS says whether it may be added.
@MainActor
@Suite("Notes: an event for this Mac's calendar", .timeLimit(.minutes(1)))
struct ActionsCalendarTests {
    private let key = ActionCards.key("event")
    private let guests = ActionFieldID(rawValue: "guests")

    private let ada = ActionPerson(name: "Ada", address: "ada@example.com")
    private let bo = ActionPerson(name: "Bo")
    private let cy = ActionPerson(name: "Cy")

    private func event(state: ActionState = .ready, guests people: [ActionPerson] = []) -> ActionItem {
        var item = ActionCards.event()
        item.connectorID = ConnectorID(rawValue: "calendar.mac")
        if !people.isEmpty {
            item.fields.append(
                ActionField(id: guests, label: .verbatim("Guests"), type: .people, value: .people(people)))
        }
        item.state = state
        return item
    }

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>, ActionCardPresentation) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task, rig.model.content.presentation(of: item))
    }

    @Test("it promises no invitation: with guests a draft of one, without them nobody")
    func noInvitations() async {
        let (_, task, alone) = await shown(event())
        #expect(alone.viaText == ActionStrings.viaCalendarMac)
        task.cancel()
        let (_, other, invited) = await shown(event(guests: [ada]))
        #expect(invited.viaText == ActionStrings.viaIcsNoAccount)
        #expect(invited.buttons.first?.title == ActionStrings.buttonAddAndDraft)
        other.cancel()
    }

    @Test("nobody with an address is a plain add; with some, the card says before the click who gets none")
    func whoGetsAnInvitation() async throws {
        for (people, title, note) in [
            ([bo, cy], ActionStrings.buttonAddToCalendar, nil),
            ([ada, bo, cy], ActionStrings.buttonAddAndDraft, ActionStrings.noInvitation("Bo, Cy")),
            ([ada], ActionStrings.buttonAddAndDraft, nil),
        ] {
            let item = event(guests: people)
            let (_, task, card) = await shown(item)
            #expect(card.buttons.first?.title == title, "\(people)")
            #expect(card.buttons.first?.isEnabled == true)
            let via = title == ActionStrings.buttonAddAndDraft
            // With guests and no address among them it says that no one is told, not that nobody else is invited.
            #expect(card.viaText == (via ? ActionStrings.viaIcsNoAccount : ActionStrings.viaNoOneInvited))
            let field = try #require(item.fields.first { $0.id == guests })
            // Said once, with the names above the button, not under the field as well.
            #expect(card.guestsNote == note, "\(people)")
            #expect(card.addressNote(field) == nil, "\(people)")
            task.cancel()
        }
    }

    @Test("an address typed after the offer goes to that guest, and other text stays in the box")
    func addressForOneGuest() async throws {
        let (rig, task, _) = await shown(event(guests: [bo, cy]))
        let handlers = rig.model.cardHandlers(key)
        func context() throws -> ActionCardContext {
            rig.model.content.presentation(of: try #require(rig.model.items.first)).context
        }

        let slot = ActionPersonSlot(index: 1, person: cy)
        handlers.aimEntry(guests, slot)
        #expect(try context().entryTargets[guests] == slot)
        handlers.typeAddress(guests, slot, "Cyryl")
        handlers.addAddress(guests, slot)
        #expect(try context().addressProblems[guests]?[slot] == ActionStrings.fieldNotAnAddress("Cyryl"))
        #expect(try context().entryTargets[guests] == slot)

        handlers.typeAddress(guests, slot, "someone@example.com")
        await rig.model.addAddress(of: slot, in: guests, on: key)?.value
        let addressed = ActionPerson(name: "Cy", address: "someone@example.com")
        #expect(rig.source.calls == [.edit(key, guests, .people([bo, addressed]))])
        #expect(try context().entryTargets[guests] == nil)
        task.cancel()
    }

    @Test("an add that macOS refused is said as access turned off")
    func refusedAtApprove() async {
        let (_, task, card) = await shown(event(state: .failed(.forbidden)))
        #expect(card.status.text == ActionStrings.statusNeedsAccess)
        #expect(card.notices.contains { $0.title == ActionStrings.calendarDeniedTitle })
        #expect(card.buttons.first?.id == .openSystemSettings)
        task.cancel()
    }

    @Test("no default calendar is said as that, also on a card that has the calendar field")
    func noDefaultCalendar() async {
        var item = event(state: .failed(.needsField(ActionFieldID(rawValue: "calendar"))))
        item.fields.append(
            ActionField(
                id: ActionFieldID(rawValue: "calendar"), label: .verbatim("Calendar"), type: .choice,
                value: .choice(ActionChoice(id: "calendar.mac", title: "Calendar"))))
        let (_, task, card) = await shown(item)
        #expect(card.notices.contains { $0.text == ActionStrings.errorNoCalendarText })
        #expect(card.needsDefaultCalendar)
        task.cancel()
    }
}
