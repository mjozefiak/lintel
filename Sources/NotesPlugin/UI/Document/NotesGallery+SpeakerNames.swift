#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: naming a speaker in the transcript (LIN-144). The real section over the fixtures, with the meetings'
/// speakers editable. The menu itself is AppKit's and is not drawn: its state shows the highlighted name.
@MainActor enum NotesSpeakerNamesGallery {
    private static let all = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .dark, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    enum Step {
        case menu, field, renamed
    }

    static var names: GalleryScene {
        GalleryScene(
            id: "notes.speaker-names", title: "Notes → Transcript → a speaker's name",
            states: [
                state(.menu, "menu", "The clicked name is highlighted while its menu is open."),
                state(.field, "field", "“Rename…”: a field where the name was; Return saves, Escape cancels."),
                state(
                    .renamed, "renamed", "The new name on every line of that speaker, and what happens to the notes."),
            ])
    }

    private static func state(_ step: Step, _ id: String, _ summary: String) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 760, height: 520), variants: all) {
            let model = galleryModel(
                NotesExplorerGalleryCase(sources: .editableSpeakers, selected: NotesQAFixtures.meetingID))
            return AnyView(NotesSpeakerNamesHost(model: model, step: step))
        }
    }
}

private struct NotesSpeakerNamesHost: View {
    let model: NotesWorkspaceModel
    let step: NotesSpeakerNamesGallery.Step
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
                model.open(id)
                await model.galleryContent(id)
                guard let document = model.currentDocument else { return }
                document.selectLayer(NoteDocumentModel.transcriptLayerID)
                // Speaker 2's first words.
                guard let block = document.blocks.first(where: { $0.speakerID == "2" }) else { return }
                let place = SpeakerPlace(speakerID: "2", block: block.index)
                switch step {
                case .menu: document.speakerNaming.menu = place
                case .field:
                    document.beginRenaming(place)
                    document.speakerNaming.draft = "Tomek"
                case .renamed:
                    document.beginRenaming(place)
                    document.speakerNaming.draft = "Tomek"
                    document.commitRenaming()
                    await document.speakerNaming.work?.value
                }
            }
    }
}
#endif
