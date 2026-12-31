#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The box by a person's address on a mail's "To" and an event's guests (question 148 B). Every person is invented.
extension ActionsGallery {
    static var cardAddress: GalleryScene {
        let to = ActionFieldID(rawValue: "to")
        return GalleryScene(
            id: "actions.card.address", title: "Actions: a person's email address",
            states: [
                card("missing", "A mail to somebody without an address: a dashed chip and the box beside it.") {
                    addressMail([ola])
                },
                card("typing", "An address being typed in the box.") {
                    var (item, context) = addressMail([ola])
                    context.addressEntries[to] = [ActionPersonSlot(index: 0, person: ola): "ola.sund@exam"]
                    return (item, context)
                },
                card("error", "What was typed is no address: it stays in the box, with why.") {
                    var (item, context) = addressMail([ola])
                    let slot = ActionPersonSlot(index: 0, person: ola)
                    context.addressEntries[to] = [slot: "ola.sund@"]
                    context.addressProblems[to] = [slot: ActionStrings.fieldNotAnAddress("ola.sund@")]
                    return (item, context)
                },
                card("known", "A known address: no box.") { addressMail([olaAddressed]) },
                card("corrected", "A known address opened to be corrected.") {
                    var (item, context) = addressMail([olaAddressed, marek])
                    context.entryTargets[to] = ActionPersonSlot(index: 0, person: olaAddressed)
                    return (item, context)
                },
                card("several", "Several people: the box stands by the first without an address.") {
                    addressMail([olaAddressed, marek, kasia, office])
                },
                card("long-name", "A name too long to share a line with the box: the box goes under it.") {
                    addressMail([olaAddressed, longName, kasia])
                },
                card("guests-none", "An event whose guests have no address.") { addressEvent([ola, marek]) },
                card("guests-one", "An event with one guest's address known.") {
                    addressEvent([olaAddressed, marek])
                },
                tab("closed", "Closed cards say whose address is missing; a closed event is as before.") {
                    let items = [
                        addressMail([ola], id: "a-one").0, addressMail([ola, marek], id: "a-two").0,
                        addressMail([olaAddressed, marek, kasia, office], id: "a-several").0,
                        addressMail([olaAddressed], id: "a-known").0, addressEvent([ola, marek]).0,
                    ]
                    var contexts: [ActionKey: ActionCardContext] = [:]
                    for item in items { contexts[item.key] = ActionsFixtures.mailContext() }
                    return ActionsTabContent(status: .ready(count: items.count), items: items, contexts: contexts)
                },
            ])
    }

    private static var ola: ActionPerson { ActionPerson(name: "Ola") }
    private static var olaAddressed: ActionPerson { ActionPerson(name: "Ola", address: "ola.sund@example.com") }
    private static var marek: ActionPerson { ActionPerson(name: "Marek") }
    private static var kasia: ActionPerson { ActionPerson(name: "Kasia") }
    private static var longName: ActionPerson { ActionPerson(name: "Aleksandra Wiśniewska-Kowalczyk") }
    private static var office: ActionPerson {
        ActionPerson(name: "office@example.com", address: "office@example.com")
    }

    private static func addressMail(
        _ people: [ActionPerson], id: String = "address-mail"
    ) -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        let item = ActionsFixtures.item(
            id, kind: .mail, connector: "mail.draft",
            title: text("Send the recap", "Wyślij podsumowanie"),
            quote: text("I will send the recap today.", "Dziś wyślę podsumowanie."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field("to", "To", "Do", .people, .people(people), required: true),
                ActionsFixtures.field(
                    "subject", "Subject", "Temat", .text, .text(text("Recap", "Podsumowanie")), required: true),
                ActionsFixtures.field(
                    "body", "Message", "Treść", .longText,
                    .longText(text("Here is what we agreed.", "Oto nasze ustalenia.")), required: true),
            ],
            via: ActionsFixtures.connectorVia("mail.draft"))
        var context = ActionsFixtures.context("Mail")
        context.now = ActionsFixtures.now
        context.format = ActionsFixtures.format
        return (item, context)
    }

    private static func addressEvent(_ guests: [ActionPerson]) -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        var item = ActionsFixtures.item(
            "address-event", kind: .event, connector: "calendar.mac",
            title: text("Forecast review", "Przegląd prognozy"),
            quote: text("Let’s meet on Friday at nine.", "Spotkajmy się w piątek o dziewiątej."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field(
                    "title", "Title", "Tytuł", .text,
                    .text(text("Forecast review", "Przegląd prognozy")), required: true),
                ActionsFixtures.field(
                    "when", "When", "Kiedy", .timeRange,
                    ActionsFixtures.range(ActionsFixtures.date(2026, 11, 27), 9, 10), required: true),
                ActionsFixtures.field("guests", "Guests", "Goście", .people, .people(guests)),
            ],
            via: ActionsFixtures.connectorVia("calendar.mac"))
        // The calendar of this Mac writes the guests' names into the description.
        let names = guests.map(\.name)
        let list = GuestsText.list(names)
        item.guestsInDescription = ActionGuestsInDescription(
            line: GuestsText.line(list, count: names.count), names: list, isEveryone: true)
        var context = ActionsFixtures.context("Calendar")
        context.hasCalendarAccount = false
        context.now = ActionsFixtures.now
        context.format = ActionsFixtures.format
        return (item, context)
    }
}
#endif
