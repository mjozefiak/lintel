#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of the post-meeting actions (spec `2026-12-09-post-meeting-actions`). Every scene
/// draws the REAL views over invented actions; nothing opens a store, the Keychain, a model, the network or a file,
/// and no button does anything.
@MainActor enum ActionsGallery {
    static var scenes: [GalleryScene] { [cardMail, tabReady] }

    private static let cardWidth: CGFloat = 600
    private static let tabWidth: CGFloat = 600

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
