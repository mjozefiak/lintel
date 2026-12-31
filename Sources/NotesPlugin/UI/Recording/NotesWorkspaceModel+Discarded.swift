import Foundation
import LintelKit

/// A recording that was thrown away ("Nothing heard", LIN-145): what was typed in its My notes is the user's and
/// becomes a note of its own. The note is shown only to somebody who had the recording chosen.
extension NotesWorkspaceModel {
    /// The field is saved first, to the last character; then the new note is made and the copy goes, in one step of
    /// the store. Nothing typed can come between the two: there is no wait from the last check to the closed field.
    /// A failure at any step leaves the copy, which then shows as "Recording removed".
    /// That the recording is removed is said only with `recordingRemoved`.
    func recordingDiscarded(_ key: NoteKey, recordingRemoved: Bool) async {
        let heard: Feedback = recordingRemoved ? .recordingRemoved : .nothingHeard
        let made: NoteKey?
        let chosen: Bool
        do {
            try await saveTyped(of: key)
            chosen = isChosen(key)
            let presentation = presentation
            made = try environment.keepTyped(key) { Self.typedNoteTitle($0, presentation) }
        } catch {
            let chosen = isChosen(key)
            recording.discardSettled()
            await environment.reconcile(key)
            await refresh()
            if chosen { show(heard) }
            return
        }
        for (id, document) in documents where id.key == key { document.myNotes?.close() }
        if chosen {
            if let made {
                showInPreview(made)
                show(recordingRemoved ? .recordingRemovedNotesStay : .nothingHeard)
                recording.discardSettled()
            } else {
                recording.showDiscarded(recordingRemoved: recordingRemoved)
            }
        } else {
            recording.discardSettled()
        }
        await environment.registry?.discard(removed: [key])
        for id in documents.keys where id.key == key { dropDocument(id) }
        await refresh()
    }

    /// "Notes from 25 December, 11:48": the title of the new note, written once, by when the recording started.
    static func typedNoteTitle(_ started: Date, _ presentation: NoteRowPresentation) -> String {
        String(
            localized: "Notes from \(presentation.longDay(started)), \(presentation.time(started))",
            comment: "Title of a note made from My notes of a thrown-away recording: its day and time")
    }

    /// Every writer of the recording has its text in the store, also what is typed while the others are written.
    private func saveTyped(of key: NoteKey) async throws {
        await awaitRelease(.live(key))
        guard let registry = environment.registry else { return }
        repeat {
            for writer in registry.openWriters(of: key) { try await writer.flush(closingSession: true) }
        } while registry.openWriters(of: key).contains { $0.unsettledText != nil }
    }

    /// Whether the user had the recording on screen as theirs: chosen, open, or taken from them by the list itself
    /// (the source dropped it before the recorder said it was thrown away) with no move of their own since.
    private func isChosen(_ key: NoteKey) -> Bool {
        if let openedID { return openedID.key == key }
        guard !explorer.showsInbox else { return false }
        if explorer.selection?.key == key { return true }
        return listTook.map { $0.key == key && $0.moves == moves } ?? false
    }
}
