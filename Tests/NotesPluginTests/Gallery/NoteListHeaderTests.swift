#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The header of the list with "Record" (voice notes): in a narrow column the button stands under the name, and
/// neither is broken into letters.
@MainActor
@Suite(.serialized)
struct NoteListHeaderTests {
    @Test(arguments: TextSize.allCases, [VoiceRecordingState.idle, .recording])
    func aNarrowListPutsRecordUnderTheName(textSize: TextSize, state: VoiceRecordingState) async throws {
        let narrow = NotesPaneLayout.minimumWidth(.explorer, textScale: textSize.scale)
        let beside = try await Self.height(width: 420, textSize: textSize, state: state)
        let under = try await Self.height(width: narrow, textSize: textSize, state: state)

        // One line of the name and one of the button; a broken word would make it several lines taller.
        #expect(under > beside, "the button did not move under the name at \(narrow) pt")
        #expect(under <= beside * 2, "a word broke at \(narrow) pt: \(under) pt, one row is \(beside)")
    }

    private static func height(width: CGFloat, textSize: TextSize, state: VoiceRecordingState) async throws -> CGFloat {
        let model = galleryModel(
            NotesExplorerGalleryCase(sources: .withVoiceNotes, collection: .voice, recordButton: state))
        await model.refresh()
        #expect(model.recordButton == state)
        let header = GalleryState(id: "header", summary: "test only", presentation: .window(width: width)) {
            AnyView(NoteListHeader(model: model))
        }
        let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
        return try await GalleryRenderer.render(header, variant).size.height
    }
}
#endif
