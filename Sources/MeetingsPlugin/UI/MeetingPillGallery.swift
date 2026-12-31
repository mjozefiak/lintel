#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scene of the meeting pill once the notes and the actions are done (spec
/// `2026-12-09-post-meeting-actions`, step 2.8 in Stage 1: only "Ready · N actions" with Open). Each state draws the
/// real `LintelPill` from the real `MeetingHUDState.pill`; no panel is made and nothing is recorded or detected.
@MainActor enum MeetingPillGallery {
    static let sceneID = "actions.pill"

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Meeting pill → Ready · N actions",
            states: [
                state("ready-1", "One action found: Open and ✕ for 8 s.", .ready(actions: 1)),
                state("ready-3", "Three actions (the Polish \"few\" form).", .ready(actions: 3)),
                state("ready-5", "Five actions (the Polish \"many\" form).", .ready(actions: 5)),
                state("no-actions", "No action found: the pill behaves as today (\"Meeting saved\").", .saved),
            ])
    }

    private static func state(_ id: String, _ summary: String, _ content: MeetingHUDState) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .hud(shape: .capsule), includesLargeInSheet: true) {
            AnyView(LintelPill(content.pill()).environment(\.lintelRingMotion, .frozen))
        }
    }
}
#endif
