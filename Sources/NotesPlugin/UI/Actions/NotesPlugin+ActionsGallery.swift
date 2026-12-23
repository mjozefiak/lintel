#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of the post-meeting actions (spec `2026-12-09-post-meeting-actions`). Every scene
/// draws the REAL views over invented actions; nothing opens a store, the Keychain, a model, the network or a file,
/// and no button does anything.
@MainActor enum ActionsGallery {
    static var scenes: [GalleryScene] { [cardMail] }

    private static let cardWidth: CGFloat = 600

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

    // MARK: - Mail

    private static var cardMail: GalleryScene {
        GalleryScene(
            id: "actions.card.mail", title: "Actions: email card",
            states: [
                card("acct", "Email with a connected account: what goes out and from where.") {
                    (ActionsFixtures.mail(), ActionsFixtures.mailContext())
                },
                card("nomail", "No mail account is connected: the email opens as a draft in the mail app.") {
                    (ActionsFixtures.mail(), ActionsFixtures.context("Mail"))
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
