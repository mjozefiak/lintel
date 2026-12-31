#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: "… is already in this meeting. Merge?" in the transcript (LIN-144). The real section over the
/// fixtures, with the meetings' speakers editable.
@MainActor enum NotesSpeakerMergeGallery {
    private static let all = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .dark, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    static var merge: GalleryScene {
        GalleryScene(
            id: "notes.speaker-merge", title: "Notes → Transcript → a name another speaker has",
            states: [
                state("window-880", 880, isFullWindow: true, "The question under the line where the name was typed."),
                state("window-1180", 1180, isFullWindow: true, "The same in a wide window."),
                state("preview-880", 880, isFullWindow: false, "The same in the list's preview."),
                state("preview-1180", 1180, isFullWindow: false, "The same in a wide preview."),
            ])
    }

    private static func state(_ id: String, _ width: Int, isFullWindow: Bool, _ summary: String) -> GalleryState {
        GalleryState(
            id: id, summary: summary, presentation: .window(width: CGFloat(width), height: 560), variants: all
        ) {
            let model = galleryModel(
                NotesExplorerGalleryCase(sources: .editableSpeakers, selected: NotesQAFixtures.meetingID))
            return AnyView(NotesSpeakerMergeHost(model: model, isFullWindow: isFullWindow))
        }
    }
}

private struct NotesSpeakerMergeHost: View {
    let model: NotesWorkspaceModel
    let isFullWindow: Bool
    @State private var isDone = false

    var body: some View {
        NotesSectionView(model: model)
            .background(LintelBrand.windowBackground)
            .galleryWaits(for: model, done: isDone)
            .task {
                defer { isDone = true }
                await model.galleryList()
                let id = NoteItemID.live(NotesQAFixtures.meetingID)
                model.select(row: id)
                await model.galleryPreview(id)
                if isFullWindow {
                    model.open(id)
                    await model.galleryContent(id)
                } else {
                    model.selectPreviewTab(.transcript)
                }
                guard let document = isFullWindow ? model.currentDocument : model.previewDocument else { return }
                if isFullWindow { document.selectLayer(NoteDocumentModel.transcriptLayerID) }
                // Speaker 2 takes speaker 1's name, typed in other letters.
                guard let block = document.blocks.first(where: { $0.speakerID == "2" }),
                    let taken = document.speakers.first(where: { $0.id == "1" })?.name
                else { return }
                document.beginRenaming(SpeakerPlace(speakerID: "2", block: block.index))
                document.speakerNaming.draft = taken.lowercased()
                document.commitRenaming()
                await document.speakerNaming.work?.value
            }
    }
}
#endif
