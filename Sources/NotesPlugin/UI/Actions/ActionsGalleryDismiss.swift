#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: "Dismiss" on a closed and on an open card (LIN-144), at the widths the section has in a 600 pt window
/// (544 pt, beside the rail), in an 880 pt one (660 pt) and in one a tiling window manager made about 310 pt wide.
extension ActionsGallery {
    static var dismissRows: GalleryScene {
        GalleryScene(
            id: "actions.dismiss", title: "Actions: Dismiss on a card",
            states: [
                dismissState("closed-544", "Every closed card has Dismiss behind a line, at the right.", width: 544),
                dismissState("closed-660", "The same in an 880 pt window.", width: 660),
                dismissState(
                    "dismissed-544", "A dismissed card stays as one line of the same height, Undo at the left.",
                    width: 544, dismissed: 1),
                dismissState("dismissed-660", "The same in an 880 pt window.", width: 660, dismissed: 1),
                dismissState(
                    "open-544", "On an open card Dismiss stands at the right end, away from the other buttons.",
                    width: 544, opens: true),
                dismissState("open-660", "The same in an 880 pt window.", width: 660, opens: true),
                dismissState("closed-narrow", "No room beside: Dismiss goes under, to the right.", width: 254),
                dismissState(
                    "open-narrow", "No room beside on the open card: its own row under a line.", width: 254,
                    opens: true),
            ])
    }

    private static func dismissState(
        _ id: String, _ summary: String, width: CGFloat, opens: Bool = false, dismissed: Int? = nil
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: width)) {
            var items = Array(ActionsFixtures.nordlysItems().prefix(3))
            let contexts = ActionsFixtures.nordlysContexts(items)
            var kept: [ActionKey: ActionItem] = [:]
            if let dismissed {
                kept[items[dismissed].key] = items[dismissed]
                items[dismissed].state = .dismissed
            }
            let content = ActionsTabContent(
                status: .ready(count: items.count), items: items, contexts: contexts,
                openKey: opens ? items.first?.key : nil, dismissedInPlace: kept)
            return AnyView(
                ActionsTabView(content: content)
                    .padding(LintelSpacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LintelBrand.windowBackground))
        }
    }
}
#endif
