---
paths:
  - "Sources/VoiceNotesPlugin/**"
  - "Sources/LintelNotes/**"
  - "Sources/NotesPlugin/Document/NoteRemovalSweep.swift"
  - "Sources/LintelApp/VoiceNotesFlag.swift"
  - "Tests/VoiceNotesPluginTests/**"
  - "Tests/LintelNotesTests/**"
---

# Voice notes (LIN-139)

Read first: `.ai/specs/2026-12-23-voice-notes.md`, `Sources/VoiceNotesPlugin/`, `Sources/LintelNotes/`, the `voicenotes` row of `BACKWARD_COMPATIBILITY.md`.

**Release flag.** `VoiceNotesFlag.isReleased` (`LintelApp`) stays `false` until the spec's phase 12; off means not registered, `PluginContext.releasedFeatures` empty and no new file. DEBUG `--qa-voice-notes` turns it on.

**Never log** words, titles, device names or waveform values; codes, counts and durations only.

**Words (`LintelNotes`, pure).** `SpokenText.sentences` joins all segments before it splits them; every word of the recognition is in exactly one sentence, in order (property test). Nothing is cleaned.

**Store.** `voicenotes.sqlite`, `v1-voicenotes`; only `VoiceNotesLibrary.storeForRecording()` makes a key or a database, and only there does a missing key archive the old one with its audio. Activation touches no file and no Keychain.

**What deletes data** (keep this list complete):

- `VoiceNotesStore.remove`: one transaction deletes the note, words, versions, jobs, waveform and search row and leaves a tombstone. The audio folder goes afterwards, and again at every sweep.
- `VoiceNotesStore.removeAudio` (by hand, later by retention): one transaction marks kept audio `deleted`; the waveform goes with it. The note and its words stay.
- `VoiceNotesLibrary.sweepFiles()`: folders of a tombstone or of deleted audio; a folder with neither row nor tombstone only after an hour without writes; never a running recording, never with a database it cannot read or of a newer build.
- Recovery (`recover()`) deletes nothing, ever: what it finds stays until the user removes it.
- `VoiceRecorder`: a start that captured nothing removes its empty row (and file); `discard()` removes the recording being made, after its file is closed (if that fails the recording is kept). No other ending deletes: limit, lost microphone, slow or full disk, failed write, quit and switch-off all keep the audio.
- `VoiceTranscriber`, "nothing heard": removes a note only when the recorder of this process flagged it (ended by hand, under 30 s, level never above -50 dBFS), the whole file was read to its end mark and the voice activity detector found no speech. Any doubt (no model, an error, a damaged or recovered file) keeps it.
- `NoteRemovalSweep` (`NotesPlugin`): deletes what Notes holds of a removed note (all overlays, detached too, revisions, comments, folder entry) on the source's recorded answer only (`NoteSourceRemovals.removedKeys`); it runs before the trash sweep and before anything detaches, and both paths that detach a gone note ask first. An error decides nothing.

**Recorder** (`Recording/`). Order: `RecordingClaim` `.voiceNote`, permission, speech model, 200 MB free, `beginRecording` (the row before the first frame), `SpoolWriter`, then the microphone (`MicrophoneCapture`, system default). The claim is given back when the microphone is closed, not when the file is. Writes go through `VoiceSpoolSink` on its own queue; more than 4 s unsaved for more than 1 s, 20 minutes, a lost microphone, a failed write and quit end and save (`end_reason`: `stopped`, `limit`, `recovered`, `microphone_lost`, `disk_slow`, `disk_full`, `write_failed`, `closed`). The waveform is optional and never stops anything. Recovery, the sweeps and Delete leave a running recording alone.

**Words of a recording** (`Transcription/`). Always read from the file, one segment (at most 14 s) at a time on a `.background` lease taken and released per segment; nothing is sent while a dictation holds the claim; words are saved whole or not at all, and a note without them stays `waiting` and is queued again by each maintenance pass. On quit the transcriber is stopped first.

**Tests** use `VoiceFakes` (no microphone, permission prompt or model); `VoiceNotesPlugin(context:runtime:limits:)` is the seam.
