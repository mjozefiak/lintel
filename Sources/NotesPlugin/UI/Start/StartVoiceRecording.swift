import LintelKit
import Observation

/// "Record a voice note" of the first day, through the voice notes plugin's `VoiceRecording`. It only ever STARTS:
/// ending stays with the pill and the shortcut. The recorder gives no reason for a start that did not happen; its
/// pill says it, as for the Record button of the Notes list. Nothing here logs.
@MainActor @Observable
final class StartVoiceRecording {
    /// What the recorder said last; `nil` until it has.
    private(set) var state: VoiceRecordingState?
    private var isStarting = false
    /// The press that runs (tests wait on it).
    @ObservationIgnored private(set) var attempt: Task<Void, Never>?

    /// A press is under way, or something holds the microphone: the row is off.
    var isBusy: Bool {
        if isStarting { return true }
        return switch state {
        case .idle?, nil: false
        case .starting?, .recording?, .saving?, .busy?: true
        }
    }

    /// What else holds the microphone, in the words of the Record button of the Notes list.
    var busySentence: String? {
        guard let state, case .busy = state else { return nil }
        return VoiceRecordButton.title(state)
    }

    func press(_ recorder: any VoiceRecording) {
        guard !isBusy else { return }
        isStarting = true
        attempt = Task { [weak self] in
            await recorder.start()
            self?.isStarting = false
        }
    }

    /// Follows the recorder while the first day is on screen. Returns when cancelled or when its stream ends.
    func follow(_ recorder: (any VoiceRecording)?) async {
        guard let recorder else { return }
        for await next in recorder.states() { state = next }
        if !Task.isCancelled { state = nil }
    }

    #if DEBUG
    /// The design gallery's fixed picture of one state.
    func preview(_ state: VoiceRecordingState) { self.state = state }
    #endif
}
