#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// Toasts, the inbox, the card under a task and the marks in the notes.
extension ActionsGallery {
    static var surfaceScenes: [GalleryScene] { [toast, inbox, hover, notesTab] }

    // MARK: - Toasts

    private static func toast(
        _ id: String, _ summary: String, symbol: String = "clock", canUndo: Bool = true,
        _ text: @escaping @MainActor @Sendable () -> String
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 440)) {
            AnyView(
                ActionToast(content: ActionToastContent(symbol: symbol, text: text(), canUndo: canUndo))
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(LintelBrand.windowBackground))
        }
    }

    private static var toast: GalleryScene {
        GalleryScene(
            id: "actions.toast", title: "Actions: toasts",
            states: [
                toast("sending", "After Send: the countdown with Undo.") { ActionStrings.holdSending(8) },
                toast("creating-jira", "A ticket waiting.") { ActionStrings.holdJira(5) },
                toast("creating-linear", "An issue waiting.") { ActionStrings.holdLinear(5) },
                toast("running", "A server's tool waiting ten seconds.") {
                    ActionStrings.holdRunning(app: ActionAppName(name: "Zapier").within, seconds: 9)
                },
                toast("enabling", "A suggestion that is turned on first.") { ActionStrings.holdEnabling(9) },
                toast("created-jira", "Created.", symbol: "checkmark.circle", canUndo: false) {
                    ActionStrings.toastCreatedJira
                },
                toast("adding-to-calendar", "An event without guests waiting six seconds.") {
                    ActionStrings.holdCalendar(6)
                },
                toast(
                    "added-to-calendar", "An event without guests, added: no Undo.", symbol: "checkmark.circle",
                    canUndo: false
                ) {
                    ActionStrings.toastAddedToCalendar
                },
                toast(
                    "added-reminders", "A reminder added at once: six seconds to remove it.", symbol: "checkmark.circle"
                ) {
                    ActionStrings.toastAddedReminders
                },
                toast("dismissed", "Dismissed, with Undo.", symbol: "minus.circle") { ActionStrings.toastDismissed },
            ])
    }

    // MARK: - Inbox

    private enum InboxCase { case ready, offline, errors, empty }

    private static func inboxContent(_ scenario: InboxCase, keptDays: Int? = 7) -> ActionsInboxContent {
        guard scenario != .empty else { return ActionsInboxContent(keptDays: keptDays) }
        var mail = ActionsFixtures.mail()
        var jira = ActionsFixtures.jira()
        if scenario == .offline { mail = ActionsFixtures.failed(mail, .offline) }
        if scenario == .errors {
            jira = ActionsFixtures.failed(
                ActionsFixtures.jira(component: .empty), .needsField(ActionFieldID(rawValue: "component")))
        }
        let call = [mail, ActionsFixtures.eventGuests(), jira, ActionsFixtures.guardMail()]
        let weekly = NoteKey(pluginID: "meetings", id: "weekly")
        let forecast = ActionsFixtures.eventMine(
            state: ActionsFixtures.receipt(
                "Added to your default calendar", "Dodano do domyślnego kalendarza",
                link: ("Open in Calendar", "Otwórz w Kalendarzu")),
            note: weekly)
        let export = ActionsFixtures.linear(state: .dismissed, note: weekly)
        let selected =
            switch scenario {
            case .errors: jira.key
            default: mail.key
            }
        return ActionsInboxContent(
            groups: [
                ActionsInboxContent.Group(
                    id: ActionsFixtures.nordlys,
                    title: ActionsFixtures.text(
                        "Client call: Nordlys Energy · Today, 11:30",
                        "Rozmowa z klientem: Nordlys Energy · dzisiaj, 11:30"),
                    items: call),
                ActionsInboxContent.Group(
                    id: weekly,
                    title: ActionsFixtures.text(
                        "Weekly sales sync · Monday, 9:00", "Cotygodniowy sync sprzedaży · poniedziałek, 9:00"),
                    items: [forecast, export]),
            ],
            contexts: ActionsFixtures.nordlysContexts(call + [forecast, export]), selected: selected,
            keptDays: keptDays)
    }

    private static func inboxState(
        _ id: String, _ summary: String, includesLarge: Bool = true,
        _ content: @escaping @MainActor @Sendable () -> ActionsInboxContent
    ) -> GalleryState {
        GalleryState(
            id: id, summary: summary, presentation: .window(width: 900, height: 760),
            includesLargeInSheet: includesLarge
        ) {
            AnyView(inboxView(content()))
        }
    }

    /// As the window draws it: the list and the card scroll. Squeezed into the picture's height they ran over each
    /// other at a large text size.
    static func inboxView(_ content: ActionsInboxContent) -> ActionsInboxView {
        ActionsInboxView(content: content, scrolls: true)
    }

    private static var inbox: GalleryScene {
        GalleryScene(
            id: "actions.inbox", title: "Actions: the inbox",
            states: [
                inboxState("ready", "Every meeting's actions in one list, the picked one on the right.") {
                    inboxContent(.ready)
                },
                inboxState("offline", "No connection on the picked email.") { inboxContent(.offline) },
                inboxState("errors", "A ticket the app sent back: the required field is marked.") {
                    inboxContent(.errors)
                },
                inboxState("empty", "Nothing to review.") { inboxContent(.empty) },
                inboxState("kept-one-day", "The footer when items stay one day.", includesLarge: false) {
                    inboxContent(.ready, keptDays: 1)
                },
                inboxState("kept-forever", "The footer when items stay.", includesLarge: false) {
                    inboxContent(.ready, keptDays: nil)
                },
            ])
    }

    // MARK: - Under a task

    private static func popover(
        _ id: String, _ summary: String,
        _ make: @escaping @MainActor @Sendable () -> (ActionItem, ActionCardContext)
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 420)) {
            let (item, context) = make()
            return AnyView(
                TaskActionPopover(presentation: ActionCardPresentation(item, context))
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(LintelBrand.windowBackground))
        }
    }

    private static var hover: GalleryScene {
        GalleryScene(
            id: "actions.hover", title: "Actions: the card under a task",
            states: [
                popover("mail", "An email: recipient, subject and a line of the text.") {
                    (ActionsFixtures.mail(), ActionsFixtures.mailContext())
                },
                popover("event", "An event: when and who.") {
                    (ActionsFixtures.eventGuests(), ActionsFixtures.eventContext())
                },
                popover("jira", "A ticket: project, assignee and due date.") {
                    (ActionsFixtures.jira(), ActionsFixtures.jiraContext())
                },
                popover("guard", "Somebody else asked: said in one line.") {
                    (ActionsFixtures.guardMail(), ActionsFixtures.mailContext())
                },
                popover("unsure", "Lintel is not sure who said it.") {
                    (ActionsFixtures.unsure(), ActionsFixtures.jiraContext())
                },
                popover("done", "Already sent.") {
                    (ActionsFixtures.mail(state: ActionsFixtures.sentMail), ActionsFixtures.mailContext())
                },
            ])
    }

    // MARK: - Marks in the notes

    private static func notes(_ id: String, _ summary: String, done: Bool) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: tabWidth, height: 560)) {
            let items = done ? ActionsFixtures.doneItems() : ActionsFixtures.nordlysItems()
            let contexts = ActionsFixtures.nordlysContexts(items)
            // The fixture's tasks are numbered the way the items' `taskRef` is.
            let tasks = ActionsGalleryNoteSource.nordlys().taskTexts
            let accessory = NoteTaskAccessory { text in
                guard let ordinal = tasks.firstIndex(of: text).map({ $0 + 1 }),
                    let item = items.first(where: { $0.taskRef?.ordinal == ordinal })
                else { return nil }
                let context = contexts[item.key] ?? ActionCardContext(appName: "")
                return AnyView(TaskActionMark(presentation: ActionCardPresentation(item, context)))
            }
            let actions = NotePreviewActions(isSelected: false, taskAccessory: accessory) { AnyView(EmptyView()) }
            return AnyView(ActionsPreviewGalleryHost(model: ActionsPreviewGalleryHost.model(), actions: actions))
        }
    }

    private static var notesTab: GalleryScene {
        GalleryScene(
            id: "actions.notes-tab", title: "Actions: marks in the notes",
            states: [
                notes("ready", "A mark after each task with an action; amber waits for you.", done: false),
                notes("done", "After the actions are done: a check.", done: true),
            ])
    }
}
#endif
