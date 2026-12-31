#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// What a card asks after the speakers of its meeting changed (LIN-144): a text still has the old name, or a speaker
/// was merged or removed. Each item carries the questions and fields the meetings plugin gives such a card
/// (`MeetingActionMapping`), and its context comes from `ActionsModel.context(of:)`, so the sentences and the buttons
/// are the product's.
extension ActionsGallery {
    struct NameQuestionCard {
        var id: String
        var summary: String
        var make: @MainActor @Sendable () -> (ActionItem, ActionCardContext)
    }

    static var nameQuestionCards: [NameQuestionCard] {
        [
            NameQuestionCard(
                id: "old-name-mail", summary: "The message still greets the recipient by the old name.",
                make: { oldNameMail() }),
            NameQuestionCard(
                id: "old-name-speaker", summary: "The description still says Speaker 2, who has a name now.",
                make: { oldNameSpeaker() }),
            NameQuestionCard(
                id: "person-gone-mail",
                summary: "The recipient's speaker was merged or removed: the person and the address are asked.",
                make: { personGoneMail() }),
            NameQuestionCard(
                id: "person-gone-task",
                summary: "The person's speaker was merged or removed; a ticket needs no address.",
                make: { personGoneTask() }),
            NameQuestionCard(
                id: "both", summary: "The old name in the message and a recipient whose speaker is gone.",
                make: { oldNameAndPersonGone() }),
        ]
    }

    static var cardNames: GalleryScene {
        GalleryScene(
            id: "actions.card.names", title: "Actions: names after the speakers changed",
            states: nameQuestionCards.map { card($0.id, $0.summary, $0.make) } + [
                GalleryState(
                    id: "narrow", summary: "Both questions in the narrow preview.", presentation: .window(width: 330)
                ) {
                    let (item, context) = oldNameAndPersonGone()
                    return AnyView(ActionCardGalleryHost(item: item, context: context))
                }
            ])
    }

    // MARK: - The invented people

    /// The speaker who was called Anna Berg, with an address picked for the new name.
    private static let renamed = ActionPerson(name: "Ola Sund", address: "ola.sund@example.com")
    /// A card keeps the name of a speaker who is gone and nothing of their address.
    private static let gone = ActionPerson(name: "Jonas Vik")
    /// The account of the other scenes, at `example.com`.
    private static let account = ActionAccount(
        id: "google:names", connectorID: ConnectorID(rawValue: "google"), appName: "Google",
        address: "anna.nowak@example.com")

    // MARK: - Mail

    private static func oldNameMail() -> (ActionItem, ActionCardContext) {
        mail(to: [renamed], questions: [oldName(ActionsFixtures.text("Anna", "Anno"), in: "body")])
    }

    private static func personGoneMail() -> (ActionItem, ActionCardContext) {
        mail(to: [gone], questions: personGone(in: "to") + [missingAddress()])
    }

    private static func oldNameAndPersonGone() -> (ActionItem, ActionCardContext) {
        mail(
            to: [renamed, gone],
            questions: personGone(in: "to") + [
                missingAddress(), oldName(ActionsFixtures.text("Anna", "Anno"), in: "body"),
            ])
    }

    private static func mail(to: [ActionPerson], questions: [ActionQuestion]) -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        // The greeting keeps the name the card was made with, also where that person is the one now gone.
        let greeted = to.contains(renamed) ? text("Hi Anna,", "Cześć Anno,") : text("Hi Jonas,", "Cześć Jonas,")
        let rest = text(
            "Thanks for today. We start on 12 January and the price stays as quoted.\n\nBest regards",
            "dziękuję za dzisiejszą rozmowę. Startujemy 12 stycznia, cena zostaje jak w ofercie.\n\nPozdrawiam")
        var item = ActionsFixtures.item(
            "names-mail", kind: .mail, connector: "google",
            title: text("Email the recap of the call", "Mail z podsumowaniem rozmowy"),
            quote: text("I’ll send you a short recap today.", "Wyślę Ci dziś krótkie podsumowanie."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field("to", "To", "Do", .people, .people(to), required: true),
                ActionsFixtures.field(
                    "subject", "Subject", "Temat", .text,
                    .text(text("Recap: we start on 12 January", "Podsumowanie: startujemy 12 stycznia")),
                    required: true),
                ActionsFixtures.field(
                    "body", "Message", "Treść", .longText, .longText("\(greeted)\n\n\(rest)"), required: true),
            ],
            via: ActionsFixtures.connectorVia("google"), state: .needsYou)
        item.questions = questions
        var context = asked(item, app: "Gmail")
        context.account = account
        context.hasMailAccount = true
        context.lastSend = .approve
        return (item, context)
    }

    // MARK: - Ticket

    private static func oldNameSpeaker() -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        return ticket(
            person: ActionPerson(name: "Marek Lis"),
            description: text(
                "Speaker 2 writes up the service levels before Ingrid Halvorsen signs.",
                "Mówca 2 spisze poziomy usług, zanim Ingrid Halvorsen podpisze."),
            questions: [oldName(text("Speaker 2", "Mówca 2"), in: "description")])
    }

    private static func personGoneTask() -> (ActionItem, ActionCardContext) {
        ticket(
            person: gone,
            description: ActionsFixtures.text(
                "Nordlys Energy needs the service levels in writing before Ingrid Halvorsen signs.",
                "Nordlys Energy potrzebuje poziomów usług na piśmie, zanim Ingrid Halvorsen podpisze."),
            questions: personGone(in: "assignee"))
    }

    /// A Jira card as the connector draws it: the picked project read-only, and the person as a line of the
    /// description.
    private static func ticket(
        person: ActionPerson, description: String, questions: [ActionQuestion]
    ) -> (ActionItem, ActionCardContext) {
        let text = ActionsFixtures.text
        var item = ActionsFixtures.item(
            "names-ticket", kind: .task, connector: "jira",
            title: text("Ticket: write up the service levels", "Zgłoszenie: spisać poziomy usług"),
            quote: text("I’ll write up the service levels by Wednesday.", "Spiszę poziomy usług do środy."),
            speaker: ActionSpeaker(name: person.name, role: .other),
            fields: ActionsFixtures.jiraFields(
                title: text(
                    "Write up the service levels for Nordlys Energy", "Spisać poziomy usług dla Nordlys Energy"),
                people: [person.name], due: .date(.day(year: 2026, month: 12, day: 2)), description: description),
            via: ActionsFixtures.connectorVia("jira"), state: .needsYou)
        item.questions = questions
        return (item, asked(item, app: "Jira"))
    }

    // MARK: - What the plugin asks

    private static func oldName(_ name: String, in field: String) -> ActionQuestion {
        ActionQuestion(kind: .outdatedName, field: ActionFieldID(rawValue: field), names: [name])
    }

    private static func personGone(in field: String) -> [ActionQuestion] {
        [ActionQuestion(kind: .unconfirmedPerson, field: ActionFieldID(rawValue: field), names: [gone.name])]
    }

    private static func missingAddress() -> ActionQuestion {
        ActionQuestion(kind: .missingAddress, field: ActionFieldID(rawValue: "to"), names: [gone.name])
    }

    private static func asked(_ item: ActionItem, app: String) -> ActionCardContext {
        var context = ActionsModel().context(of: item)
        context.appName = app
        context.now = ActionsFixtures.now
        context.format = ActionsFixtures.format
        return context
    }
}
#endif
