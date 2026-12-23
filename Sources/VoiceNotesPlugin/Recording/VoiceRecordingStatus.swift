import Foundation
import LintelKit
import LintelSpeech
import Synchronization

/// What the recorder is doing: the input of the pill and the Record button (step 4). Who holds the claim is
/// `RecordingClaim.holder` / `changes()`.
struct VoiceRecordingStatus: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case idle
        case starting
        case recording
        /// The microphone is closed; the rest is being written.
        case saving
    }

    var phase = Phase.idle
    var note: UUID?
    /// Audio recorded so far.
    var elapsedMs = 0
    /// The loudness of the last 100 ms, 0...1 (`MicrophoneCapture.level`).
    var level: Float = 0
    /// How the last recording ended, or why one did not start. `nil` while one runs.
    var outcome: VoiceRecordingOutcome?
}

enum VoiceRecordingOutcome: Sendable, Equatable {
    /// The audio is kept and waits for its words.
    case saved(VoiceEndReason)
    case discarded
    case refused(VoiceRecordingRefusal)
}

/// Why a recording did not start. Codes only.
enum VoiceRecordingRefusal: Sendable, Equatable {
    case busy(RecordingClaim.Holder)
    case microphoneDenied
    case noSpeechModel
    case lowDisk
    /// The library cannot be used: the Keychain, a database of a newer build, a write that failed.
    case libraryUnavailable
    case microphoneUnavailable
}

/// What a quit would lose or redo, readable from any thread (`LintelPlugin.busyReason`).
final class VoiceActivity: Sendable {
    private struct State {
        var recording = false
        var saving = false
        var transcribing = false
    }

    private let state = Mutex(State())

    var busyReason: BusyReason? {
        state.withLock { state in
            if state.recording { return .recording }
            return state.saving || state.transcribing ? .processing : nil
        }
    }

    func recorder(recording: Bool, saving: Bool) {
        state.withLock {
            $0.recording = recording
            $0.saving = saving
        }
    }

    func transcriber(working: Bool) {
        state.withLock { $0.transcribing = working }
    }
}

/// Streams of values for the UI: each call gets its own, nothing is skipped.
final class VoiceBroadcast<Value: Sendable>: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])

    func stream() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .unbounded)
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func send(_ value: Value) {
        for continuation in continuations.withLock({ Array($0.values) }) { continuation.yield(value) }
    }
}
