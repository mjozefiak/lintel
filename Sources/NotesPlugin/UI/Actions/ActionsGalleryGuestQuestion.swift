#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// A newly found event with nobody on it asks who it is with (LIN-124). The items carry the question the meetings
/// plugin gives such a card (`MeetingActionMapping`), and the context comes from `ActionsModel.context(of:)`, so the
/// sentence and the answer are the product's.
extension ActionsGallery {
    struct GuestQuestionCard {
        var id: String
        var summary: String
        var make: @MainActor @Sendable () -> (ActionItem, ActionCardContext)
    }

    static var guestQuestionCards: [GuestQuestionCard] {
        [
            GuestQuestionCard(
                id: "asks", summary: "Nobody is on the event: who is it with, or No Guests.",
                make: { guestQuestion() }),
            GuestQuestionCard(
                id: "asks-and-day", summary: "Two questions, each under its field: the day, then the guests.",
                make: { guestQuestion(asksDay: true) }),
            GuestQuestionCard(
                id: "asks-left-out", summary: "Somebody was heard and left out: named before the question.",
                make: { guestQuestion(leftOut: ["Kasia"]) }),
            GuestQuestionCard(
                id: "answered", summary: "No Guests was clicked: a chip that takes it back, and the card is ready.",
                make: { guestQuestion(answered: true) }),
        ]
    }

    static var cardGuestQuestion: GalleryScene {
        GalleryScene(
            id: "actions.card.guests-whom", title: "Actions: an event with nobody on it",
            states: guestQuestionCards.map { card($0.id, $0.summary, $0.make) } + [
                narrowGuestQuestion("narrow", "The question in the narrow preview.") { guestQuestion() },
                narrowGuestQuestion("narrow-answered", "The answer in the narrow preview.") {
                    guestQuestion(answered: true)
                },
                tab("collapsed", "In the list the event says Who with? where the guests stand.") {
                    let items = [guestQuestion(asksDay: true).0, ActionsFixtures.mail()]
                    var contexts = ActionsFixtures.nordlysContexts(items)
                    contexts[items[0].key] = guestQuestion(asksDay: true).1
                    return ActionsTabContent(status: .ready(count: items.count), items: items, contexts: contexts)
                },
            ])
    }

    private static func narrowGuestQuestion(
        _ id: String, _ summary: String, _ make: @escaping @MainActor @Sendable () -> (ActionItem, ActionCardContext)
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 330)) {
            let (item, context) = make()
            return AnyView(ActionCardGalleryHost(item: item, context: context))
        }
    }

    private static func guestQuestion(
        asksDay: Bool = false, leftOut: [String] = [], answered: Bool = false
    ) -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        var item = ActionsFixtures.item(
            "guests-whom", kind: .event, connector: "calendar.mac",
            title: text("Go through the forecast", "Przejście przez prognozę"),
            quote: text(
                "Let’s go through the forecast on Friday at nine.",
                "Przejdźmy w piątek o dziewiątej przez prognozę."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field(
                    "title", "Title", "Tytuł", .text,
                    .text(text("Forecast review", "Przegląd prognozy")), required: true),
                ActionsFixtures.field(
                    "when", "When", "Kiedy", .timeRange,
                    ActionsFixtures.range(ActionsFixtures.date(2026, 11, 27), 9, 10), required: true),
                ActionsFixtures.field("guests", "Guests", "Goście", .people, .people([])),
                ActionsFixtures.field(
                    "calendar", "Calendar", "Kalendarz", .choice,
                    ActionsFixtures.choice(text("Calendar on this Mac", "Kalendarz na tym Macu"))),
            ],
            via: ActionsFixtures.connectorVia("calendar.mac"))
        var questions: [ActionQuestion] = []
        if !answered {
            questions.append(
                ActionQuestion(kind: .emptyGuestList, field: ActionFieldID(rawValue: "guests"), leftOut: leftOut))
        }
        if asksDay {
            questions.append(ActionQuestion(kind: .unconfirmedDate, field: ActionFieldID(rawValue: "when")))
        }
        item.questions = questions
        item.hasNoGuestsAnswer = answered
        item.state = questions.isEmpty ? .ready : .needsYou
        var context = ActionsModel().context(of: item)
        context.appName = "Calendar"
        context.hasCalendarAccount = false
        context.now = ActionsFixtures.now
        context.format = ActionsFixtures.format
        return (item, context)
    }
}
#endif
