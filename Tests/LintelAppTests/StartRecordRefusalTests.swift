import LintelKit
import Testing

@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Start's "Record a meeting" says a refusal and fixes it as the sidebar's Record button does. Plugins never import
/// the shell, so the two copies are pinned together here.
@MainActor
@Suite struct StartRecordRefusalTests {
    private nonisolated static let failures: [LiveRecordingFailure] = [
        .microphoneDenied, .alreadyRecording, .libraryUnavailable, .modelMissing, .stillProcessing, .noAudioInput,
        .lowDisk, .modelBusy, .noteRecording, .discarded, .other,
    ]

    @Test(arguments: failures)
    func startSaysAndFixesItAsTheSidebarDoes(_ failure: LiveRecordingFailure) {
        #expect(StartRecording.sentence(failure) == RecordFailureCopy.sentence(failure))
        let start = StartRecording.fix(failure)
        let sidebar = RecordFailureCopy.fix(failure)
        switch sidebar {
        case nil: #expect(start == nil)
        case .models: #expect(start == .models)
        case .microphoneSettings: #expect(start == .microphoneSettings)
        }
        guard let start, let sidebar else { return }
        #expect(StartRecording.title(start) == RecordFailureCopy.title(sidebar))
        #expect(StartRecording.spokenTitle(start) == RecordFailureCopy.spokenTitle(sidebar))
    }

    /// The windows have no words of their own for a voice note: the pill's (both are one key of the catalog).
    @Test func theWindowsSayThatAVoiceNoteRecordsAsThePillDoes() {
        let pill = MeetingHUDState.problem(.noteRecording).title
        #expect(RecordFailureCopy.sentence(.noteRecording) == pill)
        #expect(StartRecording.sentence(.noteRecording) == pill)
        #expect(RecordingPanelContent.make(status: .idle, details: nil, failure: .noteRecording)?.title == pill)
    }

    @Test func bothOpenTheSameMicrophonePage() {
        #expect(StartRecording.microphoneSettings == Permission.microphone.settingsURL)
    }
}
