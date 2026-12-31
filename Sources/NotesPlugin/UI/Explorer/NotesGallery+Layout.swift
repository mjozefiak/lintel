#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the list where it is tightest (LIN-144): the narrowest column at Medium and at Extra Large, a selected
/// row with a state in words, and a whole narrow section with its status bar. The real views over the fixtures.
@MainActor enum NotesLayoutGallery {
    private static let m = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .dark, textSize: .medium, language: "en"),
    ]
    private static let xl = [GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl")]

    static var layout: GalleryScene {
        GalleryScene(
            id: "notes.layout", title: "Notes → the list in a narrow column",
            states: [
                list(
                    "list-180", "The narrowest list at Medium: the time starts the meta line and no word breaks.",
                    width: 180, variants: m),
                list(
                    "list-215-xl", "The narrowest list at Extra Large (215 pt): no word breaks.",
                    width: 215, variants: xl),
                list(
                    "interrupted-selected",
                    "A selected interrupted meeting: its text is in ink, the state is said in words.",
                    width: 237.5, selected: NotesQAFixtures.interruptedID, variants: m + xl),
                section,
            ])
    }

    private static func list(
        _ id: String, _ summary: String, width: CGFloat, selected: NoteKey = NotesQAFixtures.meetingID,
        variants: [GalleryVariant]
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: width, height: 620), variants: variants) {
            let model = galleryModel(NotesExplorerGalleryCase(selected: selected))
            return AnyView(
                NotesLayoutGalleryHost(model: model, selected: selected) {
                    NoteListView(model: model, width: width)
                })
        }
    }

    private static var section: GalleryState {
        GalleryState(
            id: "section-564",
            summary: "A section 564 pt wide: the list at its narrowest beside the preview, the status bar under both.",
            presentation: .window(width: 564, height: 520), variants: m
        ) {
            let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID))
            return AnyView(
                NotesLayoutGalleryHost(model: model, selected: NotesQAFixtures.meetingID) {
                    NotesSectionView(model: model)
                })
        }
    }
}

/// Reads the list and selects a row before the picture settles.
private struct NotesLayoutGalleryHost<Content: View>: View {
    let model: NotesWorkspaceModel
    let selected: NoteKey
    @ViewBuilder let content: Content
    @State private var isDone = false

    var body: some View {
        content
            .background(LintelBrand.windowBackground)
            .galleryWaits(for: model, done: isDone)
            .task {
                defer { isDone = true }
                await model.galleryList()
                let id = NoteItemID.live(selected)
                model.select(row: id)
                await model.galleryPreview(id)
            }
    }
}
#endif
