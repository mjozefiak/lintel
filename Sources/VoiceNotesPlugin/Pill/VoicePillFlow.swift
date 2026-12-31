import Foundation
import LintelSpeech

/// What the voice note's pill shows. A pure value: every state and the way into it are tested without a window.
/// It says what happened, never what was asked for: "discarded" and "ready" only after the recorder or the
/// transcriber said so.
enum VoicePillState: Equatable, Sendable {
    /// The start is under way; `asksForMicrophone` while the system's permission prompt is on screen.
    case starting(asksForMicrophone: Bool)
    case recording(VoicePillRecording)
    /// "Discard the recording?"; the recording goes on.
    case question(VoicePillRecording)
    /// The file is being written, or the words are being made.
    case saving
    /// A discard was asked for and has not happened yet.
    case discarding
    /// The shortcut came while the last recording was still being written: it starts nothing, and says so.
    case stillSaving
    case ready(UUID)
    case noWords(UUID, silent: Bool)
    case partWords(UUID)
    /// The note is in the list, but there is no recording to read: no words will come.
    case unreadable(UUID)
    /// The note is kept and gets its words later.
    case wordsLater(UUID)
    /// The recording ended by itself (the limit, the microphone, the disk) and the note is kept.
    case savedWith(VoiceEndReason, UUID?)
    /// The words take long; nothing is claimed about the note yet.
    case stillWriting
    case nothingHeard
    case discarded
    case discardFailed(UUID?)
    case notSaved
    case refused(VoiceRecordingRefusal)
}

struct VoicePillRecording: Equatable, Sendable {
    var elapsedMs = 0
    var level: Float = 0
    /// Escape is claimed: the ✕ shows on hover only. Without the claim it is always there.
    var escapes = false
    /// The microphone has given only zeros for ten seconds.
    var silent = false
    var fallback: InputFallback?
}

/// Turns what the recorder, the transcriber and the user say into the pill's state.
struct VoicePillFlow: Sendable {
    /// A recording up to this long is discarded by Escape at once; a longer one is asked about first.
    static let discardsAtOnceUpToMs = 30_000

    /// `nil` shows no pill.
    private(set) var state: VoicePillState?
    /// Whether Escape is claimed (`VoicePillRecording.escapes`).
    private var escapes = false
    /// The recording now or the last one.
    private var note: UUID?
    /// The saved note whose words the pill waits for.
    private(set) var awaited: UUID?
    private var awaitedIsSilent = false
    private var isDiscarding = false
    private var isAsking = false
    /// Results that came before the end of their recording did: the two come on different streams.
    private var early: [UUID: VoiceTranscriber.Outcome] = [:]

    mutating func escapeClaimed(_ claimed: Bool) {
        escapes = claimed
        switch state {
        case .recording(var recording):
            recording.escapes = claimed
            state = .recording(recording)
        case .question(var recording):
            recording.escapes = claimed
            state = .question(recording)
        default: break
        }
    }

    mutating func recorder(_ status: VoiceRecordingStatus, microphoneUndecided: Bool = false) {
        switch status.phase {
        case .starting:
            note = nil
            awaited = nil
            isDiscarding = false
            isAsking = false
            early = [:]
            state = .starting(asksForMicrophone: microphoneUndecided)
        case .recording:
            note = status.note
            if isDiscarding {
                state = .discarding
                return
            }
            let recording = VoicePillRecording(
                elapsedMs: status.elapsedMs, level: status.level, escapes: escapes, silent: status.silentInput,
                fallback: status.inputFallback)
            state = isAsking ? .question(recording) : .recording(recording)
        case .saving:
            // The limit, a lost microphone or the shortcut: the question is over and the note is being saved.
            isAsking = false
            note = status.note ?? note
            if state != .stillSaving { state = isDiscarding ? .discarding : .saving }
        case .idle:
            ended(status)
        }
    }

    private mutating func ended(_ status: VoiceRecordingStatus) {
        let note = status.note ?? note
        isAsking = false
        isDiscarding = false
        self.note = nil
        switch status.outcome {
        case nil:
            // Given up before anything was recorded: there is nothing to say.
            state = nil
        case .saved(let reason)?:
            // Only a recording ended by hand (or by a quit) can still be removed for being silent.
            guard reason == .stopped || reason == .closed || reason == .recovered, let note else {
                state = .savedWith(reason, note)
                return
            }
            awaited = note
            awaitedIsSilent = status.silentInput
            state = .saving
            if let outcome = early.removeValue(forKey: note) { result(note: note, outcome) }
        case .discarded?: state = .discarded
        case .discardFailed?: state = .discardFailed(note)
        case .notSaved?: state = .notSaved
        case .refused(let refusal)?: state = .refused(refusal)
        }
    }

    mutating func result(note: UUID, _ outcome: VoiceTranscriber.Outcome) {
        guard outcome != .skipped else { return }
        guard awaited == note else {
            early[note] = outcome
            return
        }
        awaited = nil
        switch outcome {
        case .words: state = .ready(note)
        case .noWords: state = .noWords(note, silent: awaitedIsSilent)
        case .incomplete: state = .partWords(note)
        case .unreadable: state = .unreadable(note)
        case .discarded: state = .nothingHeard
        case .waiting: state = .wordsLater(note)
        case .skipped: break
        }
    }

    /// Escape or the ✕. `true` when the recording is to be discarded now.
    mutating func cancel() -> Bool {
        switch state {
        case .starting:
            return beginDiscard()
        case .recording(let recording):
            guard recording.elapsedMs > Self.discardsAtOnceUpToMs else { return beginDiscard() }
            isAsking = true
            state = .question(recording)
        case .question:
            keepRecording()
        default: break
        }
        return false
    }

    mutating func keepRecording() {
        guard case .question(let recording) = state else { return }
        isAsking = false
        state = .recording(recording)
    }

    /// "Discard" in the question. `false` when the question is gone (the limit saved the note meanwhile).
    mutating func discardChosen() -> Bool {
        guard case .question = state else { return false }
        return beginDiscard()
    }

    private mutating func beginDiscard() -> Bool {
        isAsking = false
        isDiscarding = true
        state = .discarding
        return true
    }

    /// The recorder refused the shortcut because it is still writing.
    mutating func refusedWhileSaving() {
        state = .stillSaving
    }

    /// The words took longer than the pill waits. They are still awaited.
    mutating func patienceRanOut() {
        if state == .saving, awaited != nil { state = .stillWriting }
    }

    /// The pill went away.
    mutating func dismiss() {
        state = nil
    }
}
