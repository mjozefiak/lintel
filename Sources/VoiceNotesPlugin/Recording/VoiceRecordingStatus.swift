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
    /// Set while the chosen microphone is not the one that records: its message says which does.
    var inputFallback: InputFallback?
    /// The microphone gives only zeros (muted or blocked): for ten seconds while recording, or for all of the
    /// recording that just ended.
    var silentInput = false
}

enum VoiceRecordingOutcome: Sendable, Equatable {
    /// The audio is kept and waits for its words.
    case saved(VoiceEndReason)
    case discarded
    /// The user discarded it and nothing could be written: it is kept as a note.
    case discardFailed
    /// There was no row left to finish: the note was removed elsewhere while it was recorded.
    case notSaved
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
    /// A step of the start (the model, the disk, the database or its key, the file) did not answer in time.
    case timedOut
}

/// What a quit would lose or redo, readable from any thread (`LintelPlugin.busyReason`).
final class VoiceActivity: Sendable {
    private struct State {
        var recording = false
        var saving = false
        var transcribing = false
        /// Files of recordings that are over and still being written.
        var writing = 0
    }

    private let state = Mutex(State())

    var busyReason: BusyReason? {
        state.withLock { state in
            if state.recording { return .recording }
            return state.saving || state.transcribing || state.writing > 0 ? .processing : nil
        }
    }

    func recorder(recording: Bool, saving: Bool) {
        state.withLock {
            $0.recording = recording
            $0.saving = saving
        }
    }

    func writingFile(_ change: Int) {
        state.withLock { $0.writing += change }
    }

    func transcriber(working: Bool) {
        state.withLock { $0.transcribing = working }
    }
}

/// Whether voice notes may still start something: a recording, or a call of a speech model. Shut before anything
/// is waited for, from any thread, so what is being recorded can be saved first without its words going anywhere.
final class VoiceGate: Sendable {
    private struct State {
        var held = false
        var quitting = false
    }

    private let state = Mutex(State())

    var isShut: Bool { state.withLock { $0.held || $0.quitting } }

    /// Until the next activation: `stopCapture()` and a switch-off.
    func hold() { state.withLock { $0.held = true } }

    func open() { state.withLock { $0.held = false } }

    /// For good: the app is quitting. An activation still under way opens nothing again.
    func quit() { state.withLock { $0.quitting = true } }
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
