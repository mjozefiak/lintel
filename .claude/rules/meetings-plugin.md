---
paths:
  - "Sources/MeetingsPlugin/**"
  - "Tests/MeetingsPluginTests/**"
---

# Meetings plugin: layout and parts

Read first: `Sources/MeetingsPlugin/`, `Tests/MeetingsPluginTests/`, `.ai/specs/2026-11-03-meeting-notes.md` (Data Model, step 1.2).

## Layout

Both targets are split by domain into `Recording/`, `Capture/`, `Spool/`, `Diarization/`, `Names/` (speaker names, spec `2026-11-25-meeting-speaker-names`), `Storage/`, `Notes/`, `Actions/` (post-meeting actions, spec `2026-12-09-post-meeting-actions`), `Suggestions/`, `Export/` and `UI/` (tests also `Support/`); the plugin facade (`MeetingsPlugin*.swift`, `MeetingsRuntime`, `MeetingsSettings`) stays at the root. File names are unique across folders; source-scanning tests find files through `TestPaths`.

## Detecting actions (`Actions/ActionsPipeline`)

The pure detection: `ActionsPrompt` (`actions2`) → the writer, outside → `ActionsParser` → `ActionsAdapter` → `ActionGuard` → `ActionMerger` → `[DetectedAction]` (fields named in `ActionCardContent`). No store, clock, process, network or logger in it; only `ActionsPipeline.Counts` and the closed failure may be logged. Every claim of the model (speaker, `promised_by`, a withdrawal, a day, a length) is checked against the transcript, and what cannot be confirmed stays empty or drops the card. A card can also ask (`needsYou`) with its people still on it, when the words leave open for whom it is. Another person's promise stays only as their own task in a tracker of `ActionsPrompt.trackers`; while no speaker is marked as the user (a room) nobody is certainly another person and every card asks. An action that is dropped, joined or taken back is in exactly one count. Whom words are for is read by `ActionNames` alone (the case in Polish, the word before the name in English); a withdrawal takes off only the people its words name, the model's list never narrows them, and a text that names somebody taken off is emptied. After a withdrawal a card is `ready` only when the new promise names everybody on it directly beside its words and nobody else is mentioned; everything else asks. A value that was given and cannot be read is marked (`Proposal.unreadable`), never treated as missing. A change of the prompt's text bumps `ActionsPrompt.version` and its golden files. Nothing calls it yet.

## Registration, manifest and store

**Registered in `PluginRegistry` since step 1.10** (on by default since 2026-11-24). `MeetingsPlugin` (manifest `meetings`, order 50, `defaultEnabled: true`, `requiredPermissions` microphone and system audio recording, commands `meetings.record` (⌃⌥M, in the menu) and `meetings.library` (in the menu, no default shortcut; opens the `meetings.library` list mode), `eraseData()` removes the Keychain item and `Plugins/meetings/`), `MeetingsSettings` (every `plugins.meetings.*` key, declared once), `MeetingsStore` (`meetings.sqlite`, SQLCipher, migration `v1-meetings`: `meeting`, `meeting_speaker`, `meeting_segment`, `meeting_fts` over the transcript and `meeting_notes_fts` over title and notes; both indexes read their text through a view that folds `ł`, `đ` and `ø`, because `remove_diacritics 2` does not, and queries are folded the same way), `MeetingKeyStore` (`MasterKeyStore(service: com.lintelapp.meetings)`, HKDF `sqlcipher` and `spool`), `MeetingsLibrary` (opens through `EncryptedDatabaseOpener`: only `errSecItemNotFound` archives to `meetings.sqlite.unreadable-<date>` for 30 days, any other Keychain error disables the library and recording and deletes nothing), `RetentionJob` (`retentionDays` default 90, 0 = unlimited; **`keepAudio`** (MEET-1.1, default off, `keptAudioDays` 30): the three `ready` paths (`MeetingSession.markReady`, `MeetingResumer.markReady`, `RecoveryJob.removeLeftovers`) leave the encrypted spool and write `AudioState.kept`, retention removes kept audio older than `keptAudioDays` from `ended_at`, `MeetingsPrivacyActions.deleteKeptRecordings` is Settings → Meetings → "Delete Kept Recordings…"; `VACUUM` at most daily; `SpoolMaintenance` is a stub until the spool, step 1.3).
