#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// The card in the narrowest preview: the window at 880 pt leaves it 298 pt.
extension ActionsGallery {
    static var cardNarrow: GalleryScene {
        GalleryScene(
            id: "actions.card.narrow", title: "Actions: a card in a narrow preview",
            states: [
                narrow("holding", "The state stands under the title where the title would break inside a word.") {
                    ActionCardGalleryHost(
                        item: ActionsFixtures.mail(
                            state: .holding(until: ActionsFixtures.date(2026, 11, 24, 11, 52).addingTimeInterval(8))),
                        context: ActionsFixtures.mailContext())
                },
                narrow("cannot-approve", "The longest state wraps on its own line.") {
                    ActionCardGalleryHost(
                        item: ActionsFixtures.failed(ActionsFixtures.jira(), .unsupportedField("sprint")),
                        context: ActionsFixtures.jiraContext())
                },
            ])
    }

    private static func narrow(
        _ id: String, _ summary: String, _ make: @escaping @MainActor @Sendable () -> ActionCardGalleryHost
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 330)) { AnyView(make()) }
    }
}
#endif
