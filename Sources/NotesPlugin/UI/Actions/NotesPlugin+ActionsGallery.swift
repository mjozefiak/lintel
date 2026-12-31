#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of the post-meeting actions (spec `2026-12-09-post-meeting-actions`). Every scene
/// draws the REAL views over invented actions; nothing opens a store, the Keychain, a model, the network or a file,
/// and no button does anything.
@MainActor enum ActionsGallery {
    static var scenes: [GalleryScene] {
        [cardMail, tabReady, tabFinding, tabNone, tabDone, tabDetection, tabClaude] + cardScenes + surfaceScenes
            + [cardNarrow, cardNames, cardGuestQuestion, dismissRows, cardAddress]
    }

    private static let cardWidth: CGFloat = 600
    static let tabWidth: CGFloat = 600

    /// One state of a tab scene: the real preview of the client call with the Actions tab on.
    static func tab(
        _ id: String, _ summary: String, _ make: @escaping @MainActor @Sendable () -> ActionsTabContent
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: tabWidth)) {
            let content = make()
            let actions = NotePreviewActions(isSelected: true, scrolls: false) {
                AnyView(ActionsTabView(content: content))
            }
            return AnyView(ActionsPreviewGalleryHost(model: ActionsPreviewGalleryHost.model(), actions: actions))
        }
    }

    /// One state of a card scene: the card alone on the window's background.
    static func card(
        _ id: String, _ summary: String, includesLarge: Bool = false,
        _ make: @escaping @MainActor @Sendable () -> (ActionItem, ActionCardContext)
    ) -> GalleryState {
        GalleryState(
            id: id, summary: summary, presentation: .window(width: cardWidth), includesLargeInSheet: includesLarge
        ) {
            let (item, context) = make()
            return AnyView(ActionCardGalleryHost(item: item, context: context))
        }
    }

    // MARK: - Actions tab

    private static func ready(
        mailConnected: Bool = true, missing: ActionMissingTasks? = nil, open: ActionKey? = nil
    ) -> ActionsTabContent {
        let items = ActionsFixtures.nordlysItems()
        return ActionsTabContent(
            status: .ready(count: items.count), items: items,
            contexts: ActionsFixtures.nordlysContexts(items, mailConnected: mailConnected),
            openKey: missing == nil ? open ?? items.first?.key : nil, missingTasks: missing)
    }

    private static var tabReady: GalleryScene {
        GalleryScene(
            id: "actions.tab.ready", title: "Actions: the meeting's tab",
            states: [
                tab("acct", "Five actions, two need you; one card is open. Nothing is sent until a click.") {
                    ready()
                },
                tab("nomail", "The same without a mail account: the email card opens as a draft.") {
                    ready(mailConnected: false)
                },
                tab("missing", "The answer was cut off: some tasks may be missing, with Search Again.") {
                    ready(missing: .offered)
                },
                tab("missing-searching", "Searching again; the cards stay.") {
                    ready(missing: .searching)
                },
                tab("missing-nothing-more", "Searching again found nothing more.") {
                    ready(missing: .nothingMore)
                },
            ])
    }

    private static var tabFinding: GalleryScene {
        GalleryScene(
            id: "actions.tab.finding", title: "Actions: finding",
            states: [
                tab("finding", "Lintel reads the meeting: the ring, two sentences and where the rows will be.") {
                    ActionsTabContent(status: .finding)
                }
            ])
    }

    private static var tabNone: GalleryScene {
        GalleryScene(
            id: "actions.tab.none", title: "Actions: none found",
            states: [
                tab("none", "No app takes tasks and the notes have none: one sentence, about mail and meetings.") {
                    ActionsTabContent(status: .empty)
                },
                tab("none-tasks-in-notes", "No app takes tasks, the notes have some: they are in Notes.") {
                    ActionsTabContent(status: .empty, hasNoteTasks: true)
                },
                tab("none-tracker", "An app takes tasks, the notes have none: tickets too, nothing about Notes.") {
                    ActionsTabContent(status: .empty, takesTasks: true)
                },
                tab("none-tracker-tasks-in-notes", "An app takes tasks and the notes have some.") {
                    ActionsTabContent(status: .empty, takesTasks: true, hasNoteTasks: true)
                },
            ])
    }

    private static var tabDone: GalleryScene {
        GalleryScene(
            id: "actions.tab.done", title: "Actions: all done",
            states: [
                tab("done", "Every action is done or dismissed: the result lines with their links, and Restore.") {
                    let items = ActionsFixtures.doneItems()
                    return ActionsTabContent(
                        status: .ready(count: items.count), items: items,
                        contexts: ActionsFixtures.nordlysContexts(items))
                }
            ])
    }

    private static func writer(_ step: ActionWriterChoice.Step, weak: Bool = false) -> ActionsTabContent {
        ActionsTabContent(
            status: .needsWriter(asked: false),
            writer: ActionWriterChoice(
                downloadSize: weak ? nil : ActionsFixtures.text("22.1 GB", "22,1 GB"), step: step))
    }

    /// The tab of the running app on a Mac that can run the model: the model beside Claude.
    private static func model(_ state: ActionModelChoice.State) -> ActionsTabContent {
        ActionsTabContent(
            status: .needsWriter(asked: false),
            writer: ActionWriterChoice.of(
                step: .options, only: nil, model: ActionModelChoice(state, notesOnThisMac: true)))
    }

    /// The tab while nothing was chosen for the actions on a Mac without the model's memory: Claude, on the tab.
    private static func claudeChoice(
        _ step: ActionWriterChoice.Step, checking: Bool = false, problem: ActionAssistantProblem? = nil
    ) -> ActionsTabContent {
        ActionsTabContent(
            status: .needsWriter(asked: false),
            writer: ActionWriterChoice(
                downloadSize: nil, step: step, isClaudeOnly: true,
                only: ActionOnlyAssistant(notesOnThisMac: true, memoryNeeded: 48)),
            isCheckingAssistant: checking, assistantProblem: problem)
    }

    private static func failed(_ problem: ActionAssistantProblem) -> ActionsTabContent {
        ActionsTabContent(status: .failed, assistantProblem: problem)
    }

    private static var tabClaude: GalleryScene {
        GalleryScene(
            id: "actions.tab.assistant", title: "Actions: choosing Claude on the tab",
            states: [
                tab("choice", "A small Mac without a writer: only Claude can find actions and why, or not now.") {
                    claudeChoice(.options)
                },
                tab("model-download", "A Mac that can run the model: Download, what it misses, Use Claude.") {
                    model(.download(bytes: 22_130_000_000, remaining: nil))
                },
                tab("model-ready", "The model is here and nothing is chosen: what it misses and Use This Mac.") {
                    model(.downloaded)
                },
                tab("model-downloading", "The model is on its way: how far, what it misses and Cancel.") {
                    model(.downloading(done: 9_100_000_000, total: 22_130_000_000))
                },
                tab("consent", "What is sent, that it covers the next meetings, and Use Claude.") {
                    claudeChoice(.consent)
                },
                tab("checking", "Use Claude was clicked: Claude Code is looked at, nothing is chosen yet.") {
                    claudeChoice(.consent, checking: true)
                },
                tab("not-installed", "No Claude Code: what is missing and How to Install.") {
                    claudeChoice(.consent, problem: .notInstalled)
                },
                tab("signed-out", "Claude Code is not signed in: the command and Copy Command.") {
                    claudeChoice(.consent, problem: .notSignedIn)
                },
                tab("question-signed-out", "The question under notes by Claude, after a yes that could not be kept.") {
                    ActionsTabContent(
                        status: .needsWriter(asked: false), consentOffer: .anthropic, assistantProblem: .notSignedIn)
                },
                tab("failed-not-installed", "The search after a meeting did not start: no Claude Code.") {
                    failed(.notInstalled)
                },
                tab("failed-signed-out", "The search after a meeting did not start: signed out.") {
                    failed(.notSignedIn)
                },
                tab("failed-old", "The search failed with a Claude Code too old for Lintel.") {
                    failed(.outdated)
                },
                tab("failed-new", "The search failed with a Claude Code newer than Lintel knows.") {
                    failed(.tooNew)
                },
                tab("failed-limit", "The plan's limit is reached: the sentence and Try Again.") {
                    failed(.limitReached)
                },
                tab("failed-model", "Claude refused the model: the sentence and Try Again.") {
                    failed(.modelNotAvailable)
                },
            ])
    }

    private static var tabDetection: GalleryScene {
        GalleryScene(
            id: "actions.tab.detection", title: "Actions: detection",
            states: [
                tab("none-this-mac", "The model on this Mac looked and found nothing: it says it misses some.") {
                    ActionsTabContent(status: .empty, searchedOnThisMac: true)
                },
                tab("failed", "Detection failed: Try Again and Show Notes.") {
                    ActionsTabContent(status: .failed)
                },
                tab("interrupted", "Lintel closed during the first search: it says so and offers Find Actions.") {
                    ActionsTabContent(status: .none, isInterrupted: true)
                },
                tab("not-searched", "Nobody looked, e.g. the search was switched off then: Find Actions.") {
                    ActionsTabContent(status: .none, firstSearch: ActionFirstSearch(assistant: .anthropic))
                },
                tab("not-searched-older", "A meeting from before Lintel looked by itself: why, and Find Actions.") {
                    ActionsTabContent(
                        status: .none, searchWait: .olderThanAutomaticSearch,
                        firstSearch: ActionFirstSearch(assistant: .anthropic))
                },
                tab("writer-download", "A capable Mac without the model: the download offer with its size.") {
                    writer(.options)
                },
                tab("writer-weak", "A Mac that cannot run the model: Claude, your own server or not now.") {
                    writer(.options, weak: true)
                },
                tab("writer-claude", "Use Claude: the consent sentence before anything is chosen.") {
                    writer(.consent, weak: true)
                },
                tab("writer-server", "My server on this Mac: the address and what it found.") {
                    writer(.server(address: "http://127.0.0.1:11434", models: 2), weak: true)
                },
                tab("writer-downloading", "The actions model is downloading; Cancel.") {
                    writer(
                        .downloading(
                            percent: 41, done: ActionsFixtures.text("9.1 GB", "9,1 GB"),
                            total: ActionsFixtures.text("22.1 GB", "22,1 GB")))
                },
                tab("not-now", "After Not now: Lintel has not looked yet; Open Settings.") {
                    ActionsTabContent(status: .needsWriter(asked: true))
                },
                tab("not-now-only-claude", "After Not now in the app: only Claude can find them; Open Settings.") {
                    ActionsTabContent(
                        status: .needsWriter(asked: true),
                        onlyAssistant: ActionOnlyAssistant(notesOnThisMac: true))
                },
                tab("notes-by-claude", "Claude writes the notes and was not asked about actions: one question.") {
                    ActionsTabContent(status: .needsWriter(asked: false), consentOffer: .anthropic)
                },
                tab("before-the-choice", "Claude is chosen and the meeting is older than that: one click for it.") {
                    ActionsTabContent(status: .needsWriter(asked: false), searchOffer: .anthropic)
                },
                tab("older-than-choice", "The meeting is older than the choice of the model: it says so.") {
                    ActionsTabContent(
                        status: .needsWriter(asked: false), searchOffer: .anthropic, searchWait: .olderThanChoice)
                },
                tab("older-than-search", "The meeting ended before Lintel looked by itself: it says so.") {
                    ActionsTabContent(
                        status: .needsWriter(asked: false), searchOffer: .anthropic,
                        searchWait: .olderThanAutomaticSearch)
                },
                notice("notice", "Told once, on Start and above the notes list: Claude finds actions too.", width: 720),
                notice("notice-narrow", "The same in a narrow window.", width: 320, compact: true),
            ])
    }

    private static func notice(
        _ id: String, _ summary: String, width: CGFloat, compact: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: width)) {
            AnyView(
                NoteStripView(strip: NotesWorkspaceModel.actionsNoticeStrip, model: ActionsPreviewGalleryHost.model())
                    .environment(\.notesCompact, compact)
                    .background(LintelBrand.windowBackground))
        }
    }

    // MARK: - Mail

    private static var cardMail: GalleryScene {
        GalleryScene(
            id: "actions.card.mail", title: "Actions: email card",
            states: [
                card("acct", "Email with a connected account: what goes out and from where.") {
                    (ActionsFixtures.mail(), ActionsFixtures.mailContext())
                },
                card("spoken-day", "The promise named a day: the card says it, the mail stays as it is.") {
                    var item = ActionsFixtures.mail()
                    item.spokenDay = .day(year: 2030, month: 3, day: 6)
                    return (item, ActionsFixtures.mailContext())
                },
                card("nomail", "No mail account is connected: the email opens as a draft in the mail app.") {
                    (ActionsFixtures.mail(), ActionsFixtures.noMailContext())
                },
                card("long-subject", "A subject longer than the field: it wraps and shows whole.") {
                    (
                        ActionsFixtures.mail(
                            subject: ActionsFixtures.text(
                                "Recap: we start on 12 January, the price stays as quoted, and Marek sends the service levels by Wednesday",
                                "Podsumowanie: startujemy 12 stycznia, cena zostaje jak w ofercie, a Marek prześle poziomy usług do środy"
                            )),
                        ActionsFixtures.mailContext()
                    )
                },
                card(
                    "save-failed",
                    "A change did not save: the sentence over the buttons; Approve and the draft are off."
                ) {
                    var context = ActionsFixtures.mailContext()
                    // Stands for a change that is not saved yet: nothing may be sent.
                    context.unreadableFields = [ActionFieldID(rawValue: "gallery.unsaved")]
                    context.saveFailure = String(
                        localized: ActionsFixtures.resource(
                            "Sample: your change wasn’t saved. Try again.",
                            "Przykład: zmiana się nie zapisała. Spróbuj jeszcze raz."))
                    return (ActionsFixtures.mail(), context)
                },
                card("holding", "Approved: ten seconds to take it back before it is sent.") {
                    (
                        ActionsFixtures.mail(state: .holding(until: ActionsFixtures.now.addingTimeInterval(8))),
                        ActionsFixtures.mailContext()
                    )
                },
            ])
    }
}

struct ActionCardGalleryHost: View {
    let item: ActionItem
    let context: ActionCardContext

    var body: some View {
        ActionCardView(item: item, context: context)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LintelBrand.windowBackground)
    }
}
#endif
