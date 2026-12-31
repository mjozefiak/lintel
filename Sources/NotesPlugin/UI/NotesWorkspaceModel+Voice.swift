import Foundation
import LintelKit

/// The Record button of voice notes (LIN-139): in the header of All notes and Voice Notes.
extension NotesWorkspaceModel {
    /// The state of the button of the list's header; `nil` where there is none.
    var recordButton: VoiceRecordingState? {
        collection == .all || collection == .voice ? voiceState : nil
    }

    /// Follows the voice recording while the header is on screen. Returns when cancelled or when the recording's
    /// stream ends (the plugin was switched off).
    func followVoiceRecording() async {
        guard let recorder = environment.voiceRecorder() else {
            voiceState = nil
            return
        }
        for await state in recorder.states() { voiceState = state }
        if !Task.isCancelled { voiceState = nil }
    }

    /// Starts, or ends and shows the saved note in the preview. Only a recording ended here is shown: the shortcut
    /// never brings the window or a note forward.
    func pressRecord() async {
        guard let recorder = environment.voiceRecorder() else { return }
        switch voiceState {
        case .idle?:
            await recorder.start()
        case .recording?:
            guard let key = await recorder.stop() else { return }
            if isSearching { await clearSearch() } else { await refresh() }
            // Not listed: the user went to a list that does not have it meanwhile.
            let id = NoteItemID.live(key)
            if row(for: id) != nil { select(row: id) }
        case .starting?, .saving?, .busy?, nil:
            return
        }
    }
}
