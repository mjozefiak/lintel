#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the open note in the full window (LIN-144): its text, the transcript, the editor and a comparison of
/// two versions. The real section over the fixtures.
@MainActor enum NotesDocumentGallery {
    private static let lightM = [GalleryVariant(appearance: .light, textSize: .medium, language: "en")]
    private static let all = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .dark, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    private static let longTitle = "Podsumowanie kwartalne zespołu produktowego i plan na następny rok"

    static var document: GalleryScene {
        GalleryScene(
            id: "notes.document", title: "Notes → the open note in the full window, and long titles",
            states: [
                state("notes", "A meeting's notes: title, chips, the layer switch and the text.", variants: all),
                state(
                    "transcript", "The transcript: names, times and words.", note: NotesQAFixtures.meetingID,
                    layer: NoteDocumentModel.transcriptLayerID, variants: lightM),
                state(
                    "editing", "The same notes in the editor: the text is the size it is read at.", editing: true,
                    variants: lightM),
                state("compare", "Two versions of the notes compared.", compare: true, variants: lightM),
                NotesExplorerGallery.headerState(
                    title: longTitle, width: 378, textSize: .extraLarge, previewOnly: true, id: "long-title",
                    summary: "A long title in the preview of an 880×560 window at Extra Large."),
                NotesExplorerGallery.headerState(
                    title: longTitle, width: 564, textSize: .extraLarge, previewOnly: false, id: "long-title-stacked",
                    summary: "A long title in a window 620 pt wide at Extra Large: the list over the preview."),
            ])
    }

    static func state(
        _ id: String, _ summary: String, note: NoteKey = NotesQAFixtures.summaryID, layer: String? = nil,
        editing: Bool = false, compare: Bool = false, variants: [GalleryVariant], readDelay: Duration? = nil
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 760, height: 620), variants: variants) {
            let model = galleryModel(NotesExplorerGalleryCase(selected: note, readDelay: readDelay))
            if editing { model.qaEditor = "on" }
            return AnyView(NotesDocumentGalleryHost(model: model, note: note, layer: layer, compare: compare))
        }
    }
}

private struct NotesDocumentGalleryHost: View {
    let model: NotesWorkspaceModel
    let note: NoteKey
    let layer: String?
    let compare: Bool
    @State private var isDone = false

    var body: some View {
        NotesSectionView(model: model)
            .background(LintelBrand.windowBackground)
            .galleryWaits(for: model, done: isDone)
            .task {
                defer { isDone = true }
                await model.galleryList()
                let id = NoteItemID.live(note)
                model.select(row: id)
                await model.galleryPreview(id)
                model.open(id)
                await model.galleryContent(id)
                guard let document = model.currentDocument else { return }
                if let layer { document.selectLayer(layer) }
                if compare { document.setCompare(Self.comparison) }
            }
    }

    private static var comparison: CompareState {
        let newer = NotesQAFixtures.summaryNotes
        let older = newer.replacingOccurrences(of: "on Friday", with: "next week")
        // A fixed moment, as everywhere in the gallery.
        let date = Date(timeIntervalSince1970: 1_730_635_200)
        return CompareState(
            layer: "notes", revisionID: 1, baseAuthor: .agent, baseDate: date.addingTimeInterval(-3600),
            author: .human, date: date,
            result: NoteDiff.compare(old: older, oldAuthors: nil, new: newer, newAuthors: nil))
    }
}
#endif
