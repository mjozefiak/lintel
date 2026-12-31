import Foundation
import LintelKit
import LintelSpeech

/// `VoiceRecording` over the recorder and the app's recording claim, for the Record button of the Notes window.
@MainActor
final class VoiceRecordingPort: VoiceRecording {
    private enum Event: Sendable {
        case recorder(VoiceRecordingStatus.Phase)
        case claim(RecordingClaim.Holder?)
    }

    private let recorder: VoiceRecorder
    private let claim: RecordingClaim
    /// The open streams of `states()`, ended by `finish()`.
    private var readers: [UUID: AsyncStream<Event>.Continuation] = [:]

    init(recorder: VoiceRecorder, claim: RecordingClaim) {
        self.recorder = recorder
        self.claim = claim
    }

    func states() -> AsyncStream<VoiceRecordingState> {
        let statuses = recorder.statuses.stream()
        let holders = claim.changes()
        let (events, input) = AsyncStream.makeStream(of: Event.self)
        let (states, output) = AsyncStream.makeStream(
            of: VoiceRecordingState.self, bufferingPolicy: .bufferingNewest(1))
        let forwards = [
            Task { for await status in statuses { input.yield(.recorder(status.phase)) } },
            Task { for await holder in holders { input.yield(.claim(holder)) } },
        ]
        let merge = Task { [recorder] in
            // Read after subscribing: a change made in between arrives again, in order.
            var phase = await recorder.status.phase
            var holder: RecordingClaim.Holder?
            var last: VoiceRecordingState?
            for await event in events {
                switch event {
                case .recorder(let new): phase = new
                case .claim(let new): holder = new
                }
                let state = Self.state(phase, holder: holder)
                if state != last {
                    last = state
                    output.yield(state)
                }
            }
            output.finish()
        }
        let id = UUID()
        readers[id] = input
        output.onTermination = { [weak self] _ in
            for forward in forwards { forward.cancel() }
            merge.cancel()
            input.finish()
            let port = self
            Task { @MainActor in port?.readers[id] = nil }
        }
        return states
    }

    nonisolated static func state(
        _ phase: VoiceRecordingStatus.Phase, holder: RecordingClaim.Holder?
    ) -> VoiceRecordingState {
        switch phase {
        case .starting: .starting
        case .recording: .recording
        case .saving: .saving
        case .idle:
            switch holder {
            case .meeting: .busy(.meeting)
            case .dictation: .busy(.dictation)
            // Taken just before the recorder says it starts, or kept until the microphone of an ended recording
            // is closed: in both a new one cannot start yet.
            case .voiceNote: .starting
            case nil: .idle
            }
        }
    }

    func start() async {
        await recorder.start()
    }

    func stop() async -> NoteKey? {
        let note = await recorder.status.note
        await recorder.stop()
        guard case .saved? = await recorder.status.outcome, let note else { return nil }
        return VoiceNoteSource.key(note)
    }

    /// The plugin is switched off: every stream ends.
    func finish() {
        for reader in readers.values { reader.finish() }
        readers = [:]
    }
}
