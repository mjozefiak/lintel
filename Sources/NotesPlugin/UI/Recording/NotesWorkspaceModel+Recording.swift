import Foundation
import LintelKit
import LintelUI

/// Where the recording panel stands beside the list (LIN-145) and what its My notes need read.
extension NotesWorkspaceModel {
    /// The panel in the place of the preview: of the selected meeting while it records, or one with no note yet
    /// (starting, or a refused start). `nil` leaves the preview.
    var recordingPanel: RecordingPanelContent? {
        guard let content = recording.content else { return nil }
        guard let running = content.recording else { return recording.isDismissed ? nil : content }
        return explorer.selection == .live(running.key) ? content : nil
    }

    /// Whether a row is drawn as chosen: none is while the panel beside the list is about no note at all.
    func highlights(_ id: NoteItemID) -> Bool {
        guard explorer.selection == id else { return false }
        guard let panel = recordingPanel else { return true }
        return panel.recording != nil
    }

    /// The row "Now" carries the panel's ring: the amber dot while the recording has a problem.
    func ring(of id: NoteItemID, otherwise: LintelRingState) -> LintelRingState {
        guard let content = recording.content, content.ring == .warning, let running = content.recording,
            id == .live(running.key)
        else { return otherwise }
        return .warning
    }

    /// When the panel's meeting started: seen by the recorder, else what its note says.
    func recordingStart(_ recording: RecordingPanelContent.Recording) -> Date? {
        if let since = recording.since { return since }
        let id = NoteItemID.live(recording.key)
        return (row(for: id)?.summary ?? previewDocument.flatMap { $0.id == id ? $0.summary : nil })?.startedAt
    }

    /// The panel's heading: the meeting's title once it has one (masked while content is hidden), "New meeting"
    /// before there is a meeting.
    func recordingHeading(_ recording: RecordingPanelContent.Recording?) -> String {
        guard let recording else {
            return String(localized: "New Meeting", comment: "Recording panel: heading before a meeting is saved")
        }
        let id = NoteItemID.live(recording.key)
        let summary = row(for: id)?.summary ?? previewDocument.flatMap { $0.id == id ? $0.summary : nil }
        guard let summary else {
            guard let since = recording.since else {
                return String(localized: "Meeting", comment: "Meeting window title while loading")
            }
            let when = presentation.dateTime(since)
            return shown(String(localized: "Meeting \(when)", comment: "Explorer: name of a meeting without a title"))
        }
        return shown(presentation.title(summary))
    }

    /// The panel's My notes: the preview's own document and its one pad, so the note has a single writer. A meeting
    /// with no transcript yet has them too.
    func loadRecordingNotes(_ id: NoteItemID) async {
        await loadPreview(id)
        if let document = previewDocument, document.id == id { prepareMyNotes(document) }
    }
}
