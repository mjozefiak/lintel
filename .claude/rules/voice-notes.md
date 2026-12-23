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
- Every transaction that deletes or changes a row of `voice_fts` ends with `VoiceNotesStore.purgeSearchIndex` (once per batch), or the old words stay in the index. It is FTS5 `rebuild`; `optimize` is not enough. `VoiceNotesSearchIndexTests` searches every decrypted page after random histories.
- `VoiceNotesStore.removeAudio` (by hand, later by retention): one transaction marks kept audio `deleted`; the waveform goes with it. The note and its words stay.
- `VoiceNotesLibrary.sweepFiles()`: folders of a tombstone or of deleted audio, in `Spool` and in `SetAside`. A folder with neither row nor tombstone is **not** deleted: after an hour without writes it is moved, still encrypted, to `SetAside/<uuid>~<set aside>~<last look>~<kept>` (`SetAsideAudio` in `LintelAudio`, shared with meetings), and deleted at least 30 days later, longer when Lintel is rarely open (owner decision 2026-12-23). `kept` grows only when a sweep looks (`looked(at:now:)`, 7 days at most per look), so one wrong reading of the clock deletes nothing, and a clock seen more than a day before the last look or before the set-aside date starts the 30 days again; never for an unreadable record, never by file dates. Never a running recording, never with a database that is missing, cannot be read or is of a newer build.
- `VoiceNotesLibrary.purgeOldArchives()`: `*.unreadable-<date>` (the database and audio of a lost key), 30 days after the date in the name. `Spool.orphaned-<date>` (audio of a lost database) is never deleted.
- Erase Data: the key, then the host removes the plugin's folder with everything above.
- Recovery (`recover()`) deletes nothing it finds: what a crash left stays until the user removes it. Only a recording the user discarded (`state = 'discarded'`) is removed, by it and by every sweep.
- `NoteRemovalSweep` (`NotesPlugin`): deletes what Notes holds of a removed note (all overlays, detached too, revisions, comments, folder entry) on the source's recorded answer only (`NoteSourceRemovals.removedKeys`); it runs before the trash sweep and before anything detaches, and both paths that detach a gone note ask first. An error decides nothing.

A recorder (step 3) starts with `beginRecording` (the row before the first frame), writes with `SpoolWriter` to `library.spool`, ends with `endRecording` or `discard` (which answers `removed`, `pending` or `kept`, and says `kept` to the user); recovery, the sweeps and Delete leave a running recording alone.

A database file that is not there or has no bytes is no database (audio set aside, no note exists); one that cannot be examined or read is "unknown" and throws.
