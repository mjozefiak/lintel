import Foundation
import LintelKit

/// Where the preview of a search result opens: words said in the meeting only take it to the Transcript, at the
/// sentence, the way "Show in Transcript" of a card goes; a hit in the notes or in the title stays on Notes.
extension NotesWorkspaceModel {
    /// What a row of a search says about where its words are.
    enum SearchHitPlace: Equatable {
        /// In the title, the notes or My notes.
        case notes
        /// In the transcript only.
        case transcript
        /// The source had no time left to mark the row: only the note's text can tell.
        case unknown
    }

    static func place(of summary: NoteSummary) -> SearchHitPlace {
        if summary.titleMatched { return .notes }
        if summary.matches.isEmpty { return .unknown }
        return summary.matches.allSatisfy { $0.layerID == NoteDocumentModel.transcriptLayerID } ? .transcript : .notes
    }

    /// The last search result the preview was sent to.
    struct SearchLanding {
        var id: NoteItemID
        var query: String
        var place: SearchHitPlace
        /// The note is not read yet, so the sentence is still to be found.
        var isWaiting = true
    }

    /// Sends the preview of the selected note to its search hit, once for a note and a query: a list read again does
    /// not take the user back from a tab they went to.
    func landOnSearchHit() {
        // Rows that do not answer the query yet say nothing about it.
        guard let query = searchQuery, listedQuery == query else {
            if searchQuery == nil { searchLanding = nil }
            return
        }
        guard openedID == nil, !explorer.showsInbox, let id = explorer.selection,
            let summary = row(for: id)?.summary,
            NoteCollection.meetings.contains(key: summary.id, kind: summary.kind),
            !isRecordingPanel(of: id)
        else { return }
        if let last = searchLanding, last.id == id, last.query == query.raw { return }
        // A tab an earlier query chose for this note does not stay for a hit that is elsewhere.
        let wasTaken = searchLanding.map { $0.id == id && $0.place != .notes } ?? false
        let place = Self.place(of: summary)
        switch place {
        case .notes:
            if wasTaken, previewTab == .transcript { selectPreviewTab(.notes) }
        case .transcript:
            selectPreviewTab(.transcript)
        case .unknown:
            break
        }
        // Words said in the meeting are not on the Actions tab either, as for Show in Transcript.
        if place == .transcript { actions.selectTab(false) }
        // After the tabs: a tab chosen by the user ends the wait, and these two calls are not the user's.
        searchLanding = SearchLanding(id: id, query: query.raw, place: place, isWaiting: place != .notes)
        finishSearchLanding()
    }

    /// Finds the sentence once the note is read. Called at the end of every read.
    func finishSearchLanding() {
        guard var landing = searchLanding, landing.isWaiting, explorer.selection == landing.id,
            let document = documents[landing.id], document.phase == .loaded
        else { return }
        landing.isWaiting = false
        let words = NoteSearch.words(of: landing.query)
        if landing.place == .unknown {
            let notes = document.layers.first { $0.id == "notes" }?.markdown
            // Words shared out between the title and the notes are on Notes, unless one sentence said them all.
            let isWritten =
                NoteSearch.covers(words, in: [notes])
                || document.quote(holding: words) == nil
                    && NoteSearch.covers(words, in: [document.summary?.title, notes])
            guard !isWritten, document.transcriptLayer != nil else {
                landing.place = .notes
                searchLanding = landing
                return
            }
            landing.place = .transcript
        }
        searchLanding = landing
        // No one fragment holds all the words: the Transcript, scrolled nowhere.
        showPreviewTranscript(at: document.quote(holding: words))
    }

    private func isRecordingPanel(of id: NoteItemID) -> Bool {
        guard case .live(let key) = id else { return false }
        return recording.panelKey == key
    }
}
