#if DEBUG
import Foundation
import LintelSpeech

/// DEBUG only: the meeting's side of a `--qa` run's audio. The tracks and the permission are `QAAudioSource` and
/// `QAGrantedAuthorizer` of `LintelSpeech`; `MeetingsRuntime` and `MeetingsSystem` use them as soon as
/// `MeetingsSettings.qaAudio` is set, which `AppEnvironment.qa` always does. Not a contract.

/// A tap that delivers one audible buffer and nothing real: the system-audio test of a QA run says "works" without
/// touching Core Audio.
struct QAProcessTapBackend: ProcessTapBackend {
    private struct Session: ProcessTapSession {
        func stop() {}
    }

    private struct Observation: OutputChangeObservation {
        func cancel() {}
    }

    func startTap(
        excludingOwnProcess: Bool, onBuffer: @escaping @Sendable (TapBuffer) -> Void
    ) throws(SystemAudioError) -> any ProcessTapSession {
        onBuffer(TapBuffer(samples: [0.5, -0.5, 0.5, -0.5], channels: 2, sampleRate: 48_000, hostTime: 0))
        return Session()
    }

    func observeOutputDeviceChanges(
        _ handler: @escaping @Sendable () -> Void
    ) throws(SystemAudioError) -> any OutputChangeObservation {
        Observation()
    }
}

/// The self-test's tone, silent: a QA run never plays a sound on the speakers.
struct QASilentTonePlayer: TonePlayer {
    func play(duration: TimeInterval) async throws {}
}

extension MeetingsSystem {
    /// This system with the microphone permission granted and a self-test over `QAProcessTapBackend`; the
    /// microphone and the tracks of a session come from `MeetingsRuntime`, which reads the same QA settings.
    func forQAAudio() -> MeetingsSystem {
        var system = self
        system.microphoneAuthorizer = { QAGrantedAuthorizer() }
        system.makeSelfTest = { SystemAudioSelfTest(backend: QAProcessTapBackend(), player: QASilentTonePlayer()) }
        return system
    }
}
#endif
