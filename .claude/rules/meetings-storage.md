---
paths:
  - "Sources/MeetingsPlugin/Storage/**"
  - "Sources/MeetingsPlugin/Notes/MeetingNote*.swift"
  - "Tests/MeetingsPluginTests/Storage/**"
---

# Meetings plugin: Notes source, Recently deleted, post-meeting actions

## Notes source (Notes workspace spec, steps 2.x)

The plugin offers its recordings to the Notes workspace through `noteSources` (`MeetingNoteSource`, an `any NoteSource` from `LintelKit`; Meetings never imports `NotesPlugin`): `list`/`exists`/`content` read the library, `delete` is the meeting's own delete (refused while it is recording or processing), `NoteSourceEditing` renames the title and speakers inside `meetings.sqlite`, and its change stream ends on `deactivate()`. Clear Library and Erase Data show "N copies in Notes are kept" and call `PluginContext.deleteKeptNoteCopies` only after the user ticked the box and the deletion succeeded (`keptNoteCopies`).

## Recently deleted (spec `2026-11-24-notes-explorer-main-window`, step 1.2, no UI and no caller yet)

Migration `v4-trash` adds `meeting.deleted_at` (`NULL` = live) with the partial index `meeting_deleted`; `MeetingsStore+Trash.swift` (`TrashStamp`, `trash` refusing recording, processing and protected meetings with `busy`, `trashAll`, `restore`, `restoreBatch`, `trashedEntries`, `purgeTrashed`) and `MeetingNoteSource : NoteSourceTrash` (`taskCount`, `liveSince`, `writer` from `notes_provider`: `NULL` is `thisMac`, `claude-code` is `claude`, anything else `nil`; `purgeAt` = the earlier of deleted + 30 days and the retention limit). The library list and its filters, counts, both full-text searches, `loadDocument(id:)`, recovery, "Dokończ" and the notes-provider reads filter `deleted_at IS NULL`; `exists`, `content` and the orphan-spool bookkeeping (`allMeetingUUIDs`, so a trashed meeting's spool is never swept) see a trashed row. The spool and the kept recording stay with a trashed meeting. `RetentionJob` purges trashed meetings 30 days after `deleted_at` (first purge 10 minutes after activation, never on a retention-setting change); retention by age still deletes trashed rows at once. `keptAudioCount`, Delete Kept/Temporary Recordings and Clear Library still count and delete trashed rows (Phase 5).

## Post-meeting actions (spec `2026-12-09-post-meeting-actions`, step 1.2; the service over it is in [meetings-actions](meetings-actions.md))

Migration `v6-actions` adds `meeting.actions_status` / `actions_writer` / `actions_prompt_version` / `actions_seen_at` and the table `meeting_action` (cascade with the meeting; only an `origin = manual` row may lack its quote and speaker role). `MeetingsStore+Actions.swift` stores a detection result in one transaction and only for the claim that has the run (`DetectionClaim`), reads per meeting and for the inbox (live meetings only) and moves a card with one guarded `UPDATE` per transition (`false` from a wrong state; `schemaNewer` on a database a newer build migrated); `ActionRecords.swift` owns the JSON of the `*_json` columns, a persisted format of its own (`BACKWARD_COMPATIBILITY.md` section 2). A trash cancels the meeting's holds (`+Trash`), a speaker merge repoints its actions, and in a second speaker plan they follow the name the user gave, or "To ja" (the speaker only with the quoted sentence, `+SpeakerNames`). A card without its own speaker names who the transcript gives the quoted sentence to now, then the name at detection. A card with `flags.withdrawalReported` is never `ready`, stored or read (`ActionFlags.state(_:)`); only `answerReportedWithdrawal` clears the flag, for a deliberate answer of the user (`MeetingActionSource.change`: an edit of a field, the owner answer, `confirmReportedWithdrawal`; not the account choice). An edit patches `edited_json` and never encodes it again. A uuid stored as a BLOB makes the row unreadable and an account id with a NUL is refused.
