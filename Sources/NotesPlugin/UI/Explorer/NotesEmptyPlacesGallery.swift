#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the two empty places drawn anew (spec `2026-12-23-settings-welcome`, "Empty places"): the empty
/// Meetings list with its "Record Meeting" and a search in Meetings that finds nothing, as the list column draws
/// them, also at the narrowest column of Extra Large. The REAL `NoteListView` over invented sources; the recorder is
/// a stand-in that records nothing.
@MainActor enum NotesEmptyPlacesGallery {
    /// The column as it opens at Extra Large, and as narrow as it may be dragged there.
    private static let opened = NotesPaneLayout.defaultWidth(.explorer, textScale: TextSize.extraLarge.scale)
    private static let narrowest = NotesPaneLayout.minimumWidth(.explorer, textScale: TextSize.extraLarge.scale)
    private static let extraLargePolish = [GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl")]

    static var scene: GalleryScene {
        GalleryScene(
            id: "notes.empty", title: "Notes → Explorer: empty Meetings and nothing found",
            states: [
                state(
                    "meetings",
                    "No meeting yet: Hum asleep, the sentence, the promise of notes and actions, Record Meeting.",
                    width: opened, query: nil),
                state(
                    "meetings-narrowest",
                    "The same in the narrowest column at Extra Large: the button on one line.",
                    width: narrowest, query: nil, variants: extraLargePolish),
                state(
                    "nothing-found",
                    "A search that found nothing: Hum asleep, Clear, and the quiet Search All Notes under it.",
                    width: opened, query: "zzzz"),
                state(
                    "nothing-found-narrowest",
                    "The same in the narrowest column at Extra Large: Search All Notes on two lines, nothing cut.",
                    width: narrowest, query: "zzzz", variants: extraLargePolish),
            ])
    }

    private static func state(
        _ id: String, _ summary: String, width: CGFloat, query: String?,
        variants: [GalleryVariant] = GalleryVariant.ciSubset
    ) -> GalleryState {
        GalleryState(
            id: id, summary: summary, presentation: .window(width: width, height: 620), variants: variants
        ) {
            let scenario = NotesExplorerGalleryCase(
                sources: .empty, collection: .meetings, query: query, canRetry: true, looksForActions: true)
            return AnyView(Host(model: galleryModel(scenario), isSearch: query != nil, width: width))
        }
    }

    private struct Host: View {
        let model: NotesWorkspaceModel
        let isSearch: Bool
        let width: CGFloat
        @State private var isDone = false

        var body: some View {
            NoteListView(model: model, width: width)
                .background(LintelBrand.windowBackground)
                .galleryWaits(for: model, done: isDone)
                .task {
                    defer { isDone = true }
                    if isSearch {
                        await model.runSearch()
                    } else {
                        await model.galleryList()
                    }
                }
        }
    }
}
#endif
