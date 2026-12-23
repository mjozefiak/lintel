#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// The card scenes after the email one.
extension ActionsGallery {
    static var cardScenes: [GalleryScene] {
        [
            cardEventMine, cardEventGuests, cardJira, cardLinear, cardOtherSpeaker, cardUnsure, cardNotConnected,
            cardExpired, cardError, cardSchemaNative, cardDynamic, cardZapierSuggestion, cardWebhook, cardReminders,
            cardNeedsYou,
        ]
    }

    private static func scene(_ id: String, _ title: String, _ states: [GalleryState]) -> GalleryScene {
        GalleryScene(id: id, title: title, states: states)
    }

    private static func holding(_ seconds: TimeInterval) -> ActionState {
        .holding(until: ActionsFixtures.date(2026, 11, 24, 11, 52).addingTimeInterval(seconds))
    }

    // MARK: - Calendar

    private static var cardEventMine: GalleryScene {
        scene(
            "actions.card.event-mine", "Actions: your own calendar event",
            [
                card("ready", "A block in your own calendar: nobody is invited.") {
                    (ActionsFixtures.eventMine(), ActionsFixtures.context("Calendar"))
                },
                card("suggested-length", "Nobody said how long: 30 minutes, marked as Lintel's suggestion.") {
                    var item = ActionsFixtures.eventMine()
                    if let index = item.fields.firstIndex(where: { $0.id.rawValue == "when" }) {
                        item.fields[index].value = .timeRange(
                            ActionTimeRange(
                                start: ActionsFixtures.date(2026, 11, 27, 10),
                                end: ActionsFixtures.date(2026, 11, 27, 10, 30)))
                        item.fields[index].hint = ActionsFixtures.resource(
                            "Nobody said how long. Lintel suggests 30 minutes. Change it if you like.",
                            "Nikt nie powiedział, jak długo. Lintel podpowiada 30 minut. Zmień, jeśli trzeba.")
                    }
                    var context = ActionsFixtures.context("Calendar")
                    context.suggestedFields = [ActionFieldID(rawValue: "when")]
                    return (item, context)
                },
                card("holding", "Approved: six seconds to take it back before it is added.") {
                    (ActionsFixtures.eventMine(state: holding(6)), ActionsFixtures.context("Calendar"))
                },
                card("done", "Added: the line and the link.") {
                    (
                        ActionsFixtures.eventMine(
                            state: ActionsFixtures.receipt(
                                "Added to Calendar on this Mac", "Dodano do Kalendarza na tym Macu",
                                link: ("Open in Calendar", "Otwórz w Kalendarzu"))),
                        ActionsFixtures.context("Calendar")
                    )
                },
            ])
    }

    private static var cardEventGuests: GalleryScene {
        scene(
            "actions.card.event-guests", "Actions: event with guests",
            [
                card("ready", "An event with two guests from your Google account.") {
                    (ActionsFixtures.eventGuests(), ActionsFixtures.eventContext())
                },
                card("holding", "Approved: ten seconds before the invitations go out.") {
                    (ActionsFixtures.eventGuests(state: holding(8)), ActionsFixtures.eventContext())
                },
                card("no-account", "No account for invitations: it opens as a mail draft with the event attached.") {
                    var context = ActionsFixtures.context("Calendar")
                    context.hasCalendarAccount = false
                    return (ActionsFixtures.eventGuests(), context)
                },
                card("done", "Created, invitations sent.") {
                    (
                        ActionsFixtures.eventGuests(
                            state: ActionsFixtures.receipt(
                                "Added to Work · 2 invitations sent",
                                "Dodano do kalendarza Praca · wysłano zaproszenia: 2",
                                link: ("Open in Calendar", "Otwórz w Kalendarzu"))),
                        ActionsFixtures.eventContext()
                    )
                },
            ])
    }

    // MARK: - Tickets

    private static var cardJira: GalleryScene {
        scene(
            "actions.card.jira", "Actions: Jira ticket",
            [
                card("ready", "A ticket with its project, type, assignee and due date.") {
                    (ActionsFixtures.jira(), ActionsFixtures.jiraContext())
                },
                card("holding", "Approved: six seconds to take it back.") {
                    (ActionsFixtures.jira(state: holding(5)), ActionsFixtures.jiraContext())
                },
                card("running", "Being created.") {
                    (ActionsFixtures.jira(state: .running), ActionsFixtures.jiraContext())
                },
                card("done", "Created, with its key and link.") {
                    (
                        ActionsFixtures.jira(
                            state: ActionsFixtures.receipt(
                                "Created SALES-142", "Założono SALES-142",
                                link: ("Open in Jira", "Otwórz w Jirze"))),
                        ActionsFixtures.jiraContext()
                    )
                },
                card("dismissed", "Dismissed, with Restore.") {
                    (ActionsFixtures.jira(state: .dismissed), ActionsFixtures.jiraContext())
                },
            ])
    }

    private static var cardLinear: GalleryScene {
        scene(
            "actions.card.linear", "Actions: Linear issue",
            [
                card("ready", "An issue with team and priority.") {
                    (ActionsFixtures.linear(), ActionsFixtures.context("Linear"))
                },
                card("holding", "Approved: six seconds to take it back.") {
                    (ActionsFixtures.linear(state: holding(5)), ActionsFixtures.context("Linear"))
                },
                card("done", "Created, with its key and link.") {
                    (
                        ActionsFixtures.linear(
                            state: ActionsFixtures.receipt(
                                "Created CRM-88", "Założono CRM-88",
                                link: ("Open in Linear", "Otwórz w Linear"))),
                        ActionsFixtures.context("Linear")
                    )
                },
            ])
    }

    // MARK: - Who

    private static var cardOtherSpeaker: GalleryScene {
        scene(
            "actions.card.other-speaker", "Actions: asked by somebody else",
            [
                card("needs-you", "Somebody else asked: the address from their words is not filled in.") {
                    (ActionsFixtures.guardMail(), ActionsFixtures.mailContext())
                },
                card("missing-address", "Approve with the recipient empty: the field says what is missing.") {
                    var context = ActionsFixtures.mailContext()
                    context.invalidFields = [ActionFieldID(rawValue: "to")]
                    return (ActionsFixtures.guardMail(), context)
                },
            ])
    }

    private static var cardUnsure: GalleryScene {
        scene(
            "actions.card.unsure", "Actions: who will do it",
            [
                card("asked", "Two people could have taken the task: the card asks.") {
                    (ActionsFixtures.unsure(), ActionsFixtures.jiraContext())
                },
                card("unanswered", "Approve before the answer: the question is marked.") {
                    var context = ActionsFixtures.jiraContext()
                    context.needsOwnerAnswer = true
                    return (ActionsFixtures.unsure(), context)
                },
                card("answered", "Answered: the assignee follows the answer.") {
                    (ActionsFixtures.unsure(chosen: ActionsFixtures.marekCandidate.id), ActionsFixtures.jiraContext())
                },
            ])
    }

    private static var cardNeedsYou: GalleryScene {
        scene(
            "actions.card.needs-you", "Actions: which person, a file, an assumed speaker",
            [
                card("which", "Two people carry that name: which one?") {
                    var context = ActionsFixtures.mailContext()
                    context.recipientChoice = ActionRecipientChoice(
                        name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids)
                    return (ActionsFixtures.routePlan(), context)
                },
                card("which-chosen", "Chosen: the card is ready.") {
                    var context = ActionsFixtures.mailContext()
                    context.recipientChoice = ActionRecipientChoice(
                        name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids,
                        chosen: ActionsFixtures.sigrids[0])
                    return (ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0]), context)
                },
                card("file", "A file was promised: only a draft, the file is added by hand.") {
                    var context = ActionsFixtures.mailContext()
                    context.missingFile = ActionsFixtures.text("the route plan", "plan tras")
                    return (
                        ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0], attachment: true), context
                    )
                },
                card("assumed-speaker", "One microphone, two voices: confirm before approving.") {
                    var context = ActionsFixtures.jiraContext()
                    context.speakerReview = .assumed(assignee: "Anna Nowak")
                    return (ActionsFixtures.assumedSpeaker(confirmed: false), context)
                },
                card("confirmed-speaker", "Confirmed: the card is ready.") {
                    var context = ActionsFixtures.jiraContext()
                    context.speakerReview = .confirmed
                    return (ActionsFixtures.assumedSpeaker(confirmed: true), context)
                },
            ])
    }

    // MARK: - Connection and errors

    private static var cardNotConnected: GalleryScene {
        scene(
            "actions.card.not-connected", "Actions: app not connected",
            [
                card("jira", "Jira is not connected: Connect, or copy the text.") {
                    (
                        ActionsFixtures.failed(ActionsFixtures.jira(), .notConnected),
                        ActionsFixtures.jiraContext()
                    )
                }
            ])
    }

    private static var cardExpired: GalleryScene {
        scene(
            "actions.card.expired", "Actions: sign-in expired",
            [
                card("mail", "The sign-in ended: sign in again, the draft is kept.") {
                    (
                        ActionsFixtures.failed(ActionsFixtures.mail(), .signInExpired),
                        ActionsFixtures.mailContext()
                    )
                }
            ])
    }

    private static func failure(
        _ id: String, _ summary: String, _ failure: ActionFailure, component: Bool = false
    ) -> GalleryState {
        card(id, summary, includesLarge: false) {
            let value: ActionValue? = component ? .empty : nil
            return (
                ActionsFixtures.failed(ActionsFixtures.jira(component: value), failure),
                ActionsFixtures.jiraContext()
            )
        }
    }

    private static var cardError: GalleryScene {
        scene(
            "actions.card.error", "Actions: every error",
            [
                card("offline", "No connection: the email is kept.") {
                    (ActionsFixtures.failed(ActionsFixtures.mail(), .offline), ActionsFixtures.mailContext())
                },
                failure("offline-ticket", "No connection on a ticket.", .offline),
                failure(
                    "needs-field", "The app requires a field: it is marked red.",
                    .needsField(ActionFieldID(rawValue: "component")), component: true),
                failure("rate-limited", "Too many requests.", .rateLimited),
                failure("timeout", "No answer and nothing was sent.", .timeout),
                failure("forbidden", "No permission.", .forbidden),
                failure("not-found", "The project is gone.", .notFound),
                failure("rejected", "The app rejected the request.", .rejected),
                failure("server-error", "The app failed.", .serverError),
                failure("schema-changed", "The app changed its form.", .schemaChanged),
                failure(
                    "unsupported-field", "A required field Lintel cannot fill.",
                    .unsupportedField("Story points")),
                failure("unsupported", "The app cannot do this.", .unsupported),
                failure("unknown-outcome", "Sent, but no answer: check before trying again.", .unknownOutcome),
            ])
    }

    // MARK: - Forms from a schema

    private static var cardSchemaNative: GalleryScene {
        scene(
            "actions.card.schema-native", "Actions: the app changed its form",
            [
                card("linear", "The Linear card redrawn as a standard form with the new required field.") {
                    var item = ActionsFixtures.linear(
                        layout: .dynamic(toolTitle: "save_issue", replacesNative: true), cycle: true)
                    if let index = item.fields.firstIndex(where: { $0.id.rawValue == "cycle" }) {
                        item.fields[index].isRequired = true
                    }
                    item.state = .needsYou
                    return (item, ActionsFixtures.context("Linear"))
                }
            ])
    }

    private static var cardDynamic: GalleryScene {
        scene(
            "actions.card.dynamic", "Actions: a form from a tool's schema",
            [
                card("all-types", "Every field type; a required number nobody said is empty.") {
                    (ActionsFixtures.sheetLead(), ActionsFixtures.context("Zapier"))
                },
                card("holding", "Approved: ten seconds before the tool runs.", includesLarge: false) {
                    (ActionsFixtures.sheetLead(deal: 48_000, state: holding(8)), ActionsFixtures.context("Zapier"))
                },
                card("long", "Many fields: the empty optional ones are folded away.") {
                    (ActionsFixtures.trello(), ActionsFixtures.context("Make"))
                },
                card("long-open", "The folded fields open, with two Lintel cannot fill.", includesLarge: false) {
                    var context = ActionsFixtures.context("Make")
                    context.showsAllFields = true
                    return (ActionsFixtures.trello(), context)
                },
                card("vendor-ai", "A field the vendor's assistant reads carries a warning.") {
                    (ActionsFixtures.zapierDraft(), ActionsFixtures.context("Zapier"))
                },
            ])
    }

    private static var cardZapierSuggestion: GalleryScene {
        func state(
            _ id: String, _ summary: String, notYetEnabled: Bool,
            _ value: @escaping @MainActor @Sendable () -> ActionState
        ) -> GalleryState {
            card(id, summary, includesLarge: false) {
                (
                    ActionsFixtures.suggestion(notYetEnabled: notYetEnabled, state: value()),
                    ActionsFixtures.context("Zapier")
                )
            }
        }
        return scene(
            "actions.card.zapier-suggestion", "Actions: a Zapier suggestion",
            [
                state("not-on", "Not on in Zapier yet: approving turns it on and runs it.", notYetEnabled: true) {
                    .ready
                },
                state("on", "Already on.", notYetEnabled: false) { .ready },
                state("holding", "Ten seconds; Undo turns nothing on.", notYetEnabled: true) {
                    holding(8)
                },
                card("done", "Done through Zapier.", includesLarge: false) {
                    (
                        ActionsFixtures.suggestion(
                            notYetEnabled: false,
                            state: ActionsFixtures.receipt(
                                "Done in Notion through Zapier", "Zrobione w Notion przez Zapiera",
                                link: ("Open in Zapier", "Otwórz w Zapierze"))),
                        ActionsFixtures.context("Zapier")
                    )
                },
            ])
    }

    private static var cardWebhook: GalleryScene {
        func context(_ count: Int, destination: String? = nil) -> ActionCardContext {
            var context = ActionsFixtures.jiraContext()
            context.automations = Array(ActionsFixtures.automations.prefix(count))
            context.automationDestination = destination
            return context
        }
        return scene(
            "actions.card.webhook", "Actions: send to an automation",
            [
                card("one", "One webhook: its own button.") { (ActionsFixtures.jira(), context(1)) },
                card("several", "Several webhooks: a menu of names.") { (ActionsFixtures.jira(), context(3)) },
                card("holding", "Approved for a webhook: ten seconds.") {
                    (ActionsFixtures.jira(state: holding(8)), context(1, destination: "Sales Zap"))
                },
                card("done", "Sent to the automation.") {
                    (
                        ActionsFixtures.jira(
                            state: ActionsFixtures.receipt(
                                "Sent to Sales Zap at 11:52", "Wysłano do: Sales Zap o 11:52")),
                        context(1, destination: "Sales Zap")
                    )
                },
            ])
    }

    private static var cardReminders: GalleryScene {
        scene(
            "actions.card.reminders", "Actions: Reminders",
            [
                card("ready", "A reminder with a day, in your list.") {
                    (ActionsFixtures.reminder(), ActionsFixtures.remindersContext())
                },
                card("no-day", "Nobody said when: no day.") {
                    (ActionsFixtures.reminder(dated: false), ActionsFixtures.remindersContext())
                },
                card("access-denied", "macOS refused access to Reminders.") {
                    var context = ActionsFixtures.remindersContext()
                    context.accessDenied = true
                    return (ActionsFixtures.reminder(), context)
                },
                card("done", "Added.") {
                    (
                        ActionsFixtures.reminder(
                            state: ActionsFixtures.receipt(
                                "Added to Reminders", "Dodano do Przypomnień",
                                link: ("Open in Reminders", "Otwórz w Przypomnieniach"))),
                        ActionsFixtures.remindersContext()
                    )
                },
            ])
    }
}
#endif
