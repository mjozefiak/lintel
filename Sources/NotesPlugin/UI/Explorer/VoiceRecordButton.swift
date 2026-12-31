import LintelKit
import LintelUI
import SwiftUI

/// "Record" / "Stop" in the header of the list (mockup of voice notes). While something else holds the microphone it
/// is disabled and says what.
struct VoiceRecordButton: View {
    let model: NotesWorkspaceModel
    let state: VoiceRecordingState
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Button {
            Task { await model.pressRecord() }
        } label: {
            HStack(spacing: 5 * textSize.scale) {
                Image(systemName: state == .recording ? "stop.fill" : "mic")
                    .accessibilityHidden(true)
                Text(verbatim: Self.title(state))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .disabled(!Self.isEnabled(state))
        .help(Text(verbatim: tooltip))
    }

    static func isEnabled(_ state: VoiceRecordingState) -> Bool { state == .idle || state == .recording }

    static func title(_ state: VoiceRecordingState) -> String {
        switch state {
        case .idle, .starting:
            String(
                localized: "voicenotes.button.record", defaultValue: "Record",
                comment: "Notes: the button that records a voice note")
        case .recording:
            String(
                localized: "voicenotes.button.finish", defaultValue: "Stop",
                comment: "Notes: the button that ends and saves a voice note")
        case .saving:
            String(localized: "Saving…", comment: "My notes: what was typed is being written")
        case .busy(.meeting):
            String(
                localized: "A meeting is being recorded",
                comment: "Voice note: cannot record while a meeting is recorded")
        case .busy(.dictation):
            String(localized: "Dictation is on", comment: "Voice note: cannot record while dictating")
        }
    }

    private var tooltip: String {
        let action =
            state == .recording
            ? String(
                localized: "End Voice Note", comment: "Command and pill button: end the voice note and save it")
            : String(localized: "Record Voice Note", comment: "Command: start or end a voice note")
        guard let shortcut = model.environment.voiceShortcut() else { return action }
        return "\(action) (\(NotesWorkspaceModel.display(shortcut)))"
    }
}
