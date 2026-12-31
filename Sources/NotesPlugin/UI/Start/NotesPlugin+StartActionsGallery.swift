#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scene of the waiting actions on Start, over the invented cards of
/// `NotesQAStartActions`.
extension StartGallery {
    static var actions: GalleryScene {
        /// The size of the approved mockup, so the whole screen is in the picture.
        let whole = GalleryPresentation.window(width: 986, height: 744)
        func state(
            _ id: String, _ summary: String, _ scenario: StartGalleryCase,
            presentation: GalleryPresentation = whole, variants: [GalleryVariant] = GalleryVariant.ciSubset
        ) -> GalleryState {
            GalleryState(id: id, summary: summary, presentation: presentation, variants: variants) {
                AnyView(scenario.view())
            }
        }
        return GalleryScene(
            id: "start.actions", title: "Start: what waits",
            states: [
                state(
                    "three-of-seven", "Seven actions wait and three are listed; their meetings are not last notes.",
                    StartGalleryCase(actions: .waiting)),
                state(
                    "meeting-filter", "One meeting of the line of the day is picked: its four actions and “Show all”.",
                    StartGalleryCase(actions: .waiting, filtersMeeting: "design")),
                state(
                    "nothing-waits", "Every inbox answered and nothing waits: all is reviewed.",
                    StartGalleryCase(actions: .done)),
                state(
                    "error", "The actions cannot be read: the date alone, and the column offers to try again.",
                    StartGalleryCase(actions: .failed)),
                state(
                    "hidden", "Hide content: the titles of actions and meetings are masked.",
                    StartGalleryCase(hidesContent: true, actions: .waiting)),
                state(
                    "narrow", "One column: the actions over the last notes.", StartGalleryCase(actions: .waiting),
                    presentation: .window(width: 254, height: 900),
                    variants: [
                        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
                        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
                    ]),
            ])
    }
}
#endif
