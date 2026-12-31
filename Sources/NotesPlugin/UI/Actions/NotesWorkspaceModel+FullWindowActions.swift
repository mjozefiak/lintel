import LintelKit

/// The Actions tab of the full window: the tab beside the list, drawn in the place of the note's text. Which tab is
/// chosen is `ActionsModel`'s, so it goes with the note between the list and the full window; nothing is stored here.
extension NotesWorkspaceModel {
    /// The meeting in the full window whose switch can have an Actions segment.
    func actionsNote(inFullWindow document: NoteDocumentModel) -> NoteKey? {
        guard document.id == openedID, case .live(let key) = document.id, Self.isMeeting(document), !document.isManual
        else { return nil }
        return key
    }

    /// The full window shows the cards, not the note's text.
    var showsFullWindowActions: Bool {
        guard let document = currentDocument, document.phase == .loaded,
            let note = actionsNote(inFullWindow: document)
        else { return false }
        return actions.isTabSelected && actions.offersTab(for: note)
    }

    /// The switch's Actions: an edit ends and is written, as on the way to My notes, and the tab is chosen.
    func showFullWindowActions(_ document: NoteDocumentModel) {
        guard actions.offersTab(for: actionsNote(inFullWindow: document)) else { return }
        if document.isEditing { document.leaveEditing() }
        if document.compare != nil { document.setCompare(nil) }
        flushMyNotes(document)
        document.showsMine = false
        actions.selectTab(true)
    }

    /// Everything that shows or changes the note's text leaves the Actions tab first, so nothing acts on text that
    /// is not on screen.
    func leaveFullWindowActions() {
        guard showsFullWindowActions, let document = currentDocument else { return }
        actions.selectTab(false)
        // The preview's My notes may be under the tab: what comes next is about the note's layers.
        flushMyNotes(document)
        document.showsMine = false
    }

    /// A click on a thread in the side panel: the thread is about the text, so the text is shown.
    func selectThread(_ threadID: Int64, of document: NoteDocumentModel) {
        leaveFullWindowActions()
        document.selectedThreadID = threadID
    }
}
