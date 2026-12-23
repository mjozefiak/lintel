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
        [cardMail, tabReady, tabFinding, tabNone, tabDone, tabDetection] + cardScenes + surfaceScenes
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
                tab("none", "The meeting has nothing to send, set up or create; Show Notes.") {
                    ActionsTabContent(status: .empty)
                }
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

    private static var tabDetection: GalleryScene {
        GalleryScene(
            id: "actions.tab.detection", title: "Actions: detection",
            states: [
                tab("failed", "Detection failed: Try Again and Show Notes.") {
                    ActionsTabContent(status: .failed)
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
            ])
    }

    // MARK: - Mail

    private static var cardMail: GalleryScene {
        GalleryScene(
            id: "actions.card.mail", title: "Actions: email card",
            states: [
                card("acct", "Email with a connected account: what goes out and from where.") {
                    (ActionsFixtures.mail(), ActionsFixtures.mailContext())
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
                card("holding", "Approved: ten seconds to take it back before it is sent.") {
                    (
                        ActionsFixtures.mail(state: .holding(until: ActionsFixtures.now.addingTimeInterval(8))),
                        ActionsFixtures.mailContext()
                    )
                },
            ])
    }
}

private struct ActionCardGalleryHost: View {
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
