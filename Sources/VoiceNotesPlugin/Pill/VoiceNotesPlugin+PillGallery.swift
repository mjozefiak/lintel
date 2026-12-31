#if DEBUG
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only: every state of the voice note's pill, drawn by the real `LintelPill` from the real
/// `VoicePillState.pill` mapping over invented values. Nothing starts: no microphone, no model, no panel. The scene
/// is listed only while voice notes are registered (`--qa-voice-notes`), so it has no golden pictures yet.
extension VoiceNotesPlugin: GalleryProviding {
    public static var galleryScenes: [GalleryScene] {
        [GalleryScene(id: "voicenotes.hud-pills", title: "Voice note pill", states: VoicePillGallery.states)]
    }
}

@MainActor enum VoicePillGallery {
    private static let note = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))

    private static func state(
        _ id: String, _ summary: String, _ pill: VoicePillState, expanded: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .hud(shape: .capsule), includesLargeInSheet: true) {
            AnyView(LintelPill(pill.pill, expanded: expanded).environment(\.lintelRingMotion, .frozen))
        }
    }

    private static func recording(
        _ seconds: Int = 12, escapes: Bool = true, silent: Bool = false, fallback: InputFallback? = nil
    ) -> VoicePillRecording {
        VoicePillRecording(
            elapsedMs: seconds * 1000, level: 0.65, escapes: escapes, silent: silent, fallback: fallback)
    }

    static var states: [GalleryState] {
        let fallback = InputFallback(requestedName: "USB Microphone", usingName: "MacBook Pro Microphone")
        return [
            state("starting", "Starting: Hum at work and the ✕.", .starting(asksForMicrophone: false)),
            state(
                "allow-microphone", "The system's microphone prompt is on screen.",
                .starting(asksForMicrophone: true)),
            state("recording", "Recording: the wave, the time and stop. Esc cancels.", .recording(recording())),
            state("recording-hover", "Recording, hovered: the ✕ appears.", .recording(recording()), expanded: true),
            state(
                "recording-escape-unclaimed", "Escape is somebody else's: the ✕ is always visible.",
                .recording(recording(escapes: false))),
            state("recording-countdown", "The last two minutes: an amber countdown.", .recording(recording(1_090))),
            state("recording-silent", "Only silence for ten seconds.", .recording(recording(silent: true))),
            state(
                "recording-microphone-fallback", "The chosen microphone is missing: the input used.",
                .recording(recording(fallback: fallback))),
            state("question", "Escape after 30 s: the question; recording goes on.", .question(recording(192))),
            state("saving", "Saving the words.", .saving),
            state("discarding", "A discard is under way.", .discarding),
            state("still-saving", "The shortcut while the last note is being written.", .stillSaving),
            state("ready", "The note and its words are saved.", .ready(note)),
            state("no-words", "Saved without recognised words.", .noWords(note, silent: false)),
            state("no-words-silent", "Saved, but silent.", .noWords(note, silent: true)),
            state("part-words", "A part of the audio could not be read.", .partWords(note)),
            state("unreadable", "No recording to read: no words will come.", .unreadable(note)),
            state("words-later", "Saved; the words come later.", .wordsLater(note)),
            state("saved-limit", "Ended at 20 minutes.", .savedWith(.limit, note)),
            state("saved-microphone-lost", "The microphone went away.", .savedWith(.microphoneLost, note)),
            state("saved-disk-full", "The disk is full.", .savedWith(.diskFull, note)),
            state("saved-disk-slow", "The disk could not keep up.", .savedWith(.diskSlow, note)),
            state("saved-write-failed", "Writing failed.", .savedWith(.writeFailed, note)),
            state("still-writing", "The words take long; nothing is claimed yet.", .stillWriting),
            state("nothing-heard", "A short silent note was removed.", .nothingHeard),
            state("discarded", "Thrown away, 2.2 s.", .discarded),
            state("discard-failed", "The discard failed: the note stayed.", .discardFailed(note)),
            state("not-saved", "The note is not there any more.", .notSaved),
            state("refused-meeting", "A meeting is being recorded.", .refused(.busy(.meeting))),
            state("refused-dictation", "Dictation is on.", .refused(.busy(.dictation))),
            state("refused-note", "A note is still being recorded.", .refused(.busy(.voiceNote))),
            state("refused-microphone-denied", "Microphone access denied.", .refused(.microphoneDenied)),
            state("refused-no-model", "No speech model: Download.", .refused(.noSpeechModel)),
            state("refused-low-disk", "Less than 200 MB free.", .refused(.lowDisk)),
            state("refused-library", "The library cannot be used.", .refused(.libraryUnavailable)),
            state("refused-microphone", "The input did not start.", .refused(.microphoneUnavailable)),
            state("refused-timeout", "A step of the start did not answer.", .refused(.timedOut)),
        ]
    }
}
#endif
