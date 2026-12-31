import Foundation
import LintelKit

/// Delete (spec "Delete", prototype `dlg-delete-meeting`, `dlg-delete-dictation`): always behind a confirmation
/// sheet, the owner first and the overlays only after it succeeded, never while a meeting is being recorded or
/// processed. A refused or failed deletion changes nothing and says so in a strip.
extension NotesWorkspaceModel {
    /// What the confirmation sheet asks about. Holds the note's title, which is other people's words: never logged.
    struct DeleteRequest: Equatable, Identifiable {
        enum Subject: Equatable {
            case meeting, dictation, voiceNote, manual
            /// The edited copy of a recording that is gone ("Recording removed").
            case copy
        }
        var id: NoteItemID
        var title: String
        var subject: Subject
        /// A copy in Notes (user writing) goes too: the sheet says so.
        var hasEdits: Bool
    }

    /// Whether Delete is offered for the note: not while it is being recorded or processed (the owner refuses
    /// those), and only where the section can delete at all. A voice note waiting for its words may be deleted at
    /// any time: its owner refuses only a running recording.
    func canDelete(_ id: NoteItemID) -> Bool {
        guard environment.canDeleteNotes else { return false }
        let summary = row(for: id)?.summary ?? documents[id]?.summary
        switch summary?.state {
        case .recording?: return false
        case .processing?: return summary?.kind == .voice
        default: return true
        }
    }

    /// ⌘⌫ in the explorer, the row's menu and "Delete…" in Details: builds the request, which the sheet shows.
    func requestDelete(_ id: NoteItemID) async {
        guard canDelete(id) else { return }
        let heads = await environment.overlayHeads(id) ?? []
        // Read after the wait, so the sheet never shows a title from before a change made during it.
        let summary = row(for: id)?.summary ?? documents[id]?.summary
        let subject: DeleteRequest.Subject
        switch id {
        case .detached: subject = .copy
        case .live(let key) where key.pluginID == NotesStore.manualPluginID: subject = .manual
        case .live(let key):
            if NoteCollection.isDictation(key: key, kind: summary?.kind) {
                subject = .dictation
            } else if NoteCollection.voice.contains(key: key, kind: summary?.kind) {
                subject = .voiceNote
            } else {
                subject = .meeting
            }
        }
        let title = summary.map(presentation.title) ?? id.key.rawValue
        pendingDelete = DeleteRequest(id: id, title: shown(title), subject: subject, hasEdits: !heads.isEmpty)
    }

    func cancelDelete() { pendingDelete = nil }

    /// The sheet's confirm button. The owner deletes first; only on success the note leaves the screen (the full
    /// window goes back to the list) and the copy goes.
    /// The sheet hands the request over itself: closing the sheet clears `pendingDelete` before this task runs.
    func confirmDelete(_ request: DeleteRequest) async {
        pendingDelete = nil
        do {
            try await environment.deleteNote(request.id)
        } catch let failure as NoteDeleter.Failure {
            switch failure {
            case .overlaysNotRemoved:
                // The owner deleted it: the note is gone, only the copy in Notes stays until the next sweep.
                remove([request.id])
                show(.copyNotRemoved)
                await refresh()
            default:
                show(.deleteFailed)
            }
            return
        } catch {
            show(.deleteFailed)
            return
        }
        remove([request.id])
        show(.deleted)
        await refresh()
    }

    /// The registry discarded these documents behind the UI's back: they leave the screen and the list is read again.
    func documentsDiscarded(_ items: Set<NoteItemID>) {
        for id in items { dropDocument(id) }
        Task { await refresh(retrying: false) }
    }
}
