---
paths:
  - "Sources/MeetingsPlugin/Actions/**"
  - "Sources/MeetingsPlugin/MeetingsPlugin.swift"
  - "Sources/MeetingsPlugin/Notes/NotesService.swift"
  - "Sources/MeetingsPlugin/Storage/ActionRecords.swift"
  - "Sources/MeetingsPlugin/Storage/MeetingsLibrary.swift"
  - "Sources/MeetingsPlugin/Storage/MeetingsStore.swift"
  - "Sources/MeetingsPlugin/Storage/MeetingsStore+Actions.swift"
  - "Sources/MeetingsPlugin/Storage/MeetingsStore+Detection.swift"
  - "Tests/MeetingsPluginTests/Actions/**"
  - "Tests/MeetingsPluginTests/Storage/Actions*.swift"
---

# Meetings plugin: post-meeting actions

Spec `2026-12-09-post-meeting-actions`. The tables and their transitions are in [meetings-storage](meetings-storage.md); this file owns what runs.

## Nothing runs yet (step 1.5, part 1)

Two locks, and both stay until their step: `ActionsReleaseGate.enabled` is `false` until step 2.10, and no type in `Sources` conforms to `ActionsDetecting` until part 2 of step 1.5, so `MeetingsPlugin` passes no detector and nothing can run even with the gate on (`ActionsTriggerTests.noDetectorExistsInTheApp`). While the gate is off `ActionsService` queues nothing, no second request leaves the Mac, nothing is written to the store and `MeetingsPlugin.actionSources` is empty. Only tests pass `Dependencies.isReleased`; the app's wiring never names it. The prompt, the parser, the guard, the date resolver and the merger (steps 1.3 and 1.4) have no caller yet.

## Service

- `ActionsService` (`@MainActor`) owns the queue and runs one job at a time; every database access and the detection run off the main actor (`ActionsIO`, `@concurrent`). `ActionsBoard` is the thread-safe status per meeting that `ActionSource.detectionStatus` reads.
- The only automatic way in is `NotesService.Dependencies.notesStored`, called in `conclude` for a `.stored` result (`ok` or `partial`), never for `.storedStale` or `.discarded`. It carries the provider **as chosen** (the alias), not the exact model of the note's mark. Notes written on this Mac queue nothing (their writer policy is step 1.6).
- `mayRun` (accepting, gate, detector, `plugins.meetings.actionsEnabled`, the job's writer is the one chosen now) is asked when a job is queued, before it starts and before its result is stored. Before it starts the row is read again: live, `ready`, notes `ok` or `partial`, `actions_status` still the expected one, and the notes written by the job's provider.
- A stopped job (plugin off, quit, trash, delete, another writer, the switch) puts the earlier `actions_status` back and stores nothing; `finishDetection` refuses a trashed meeting as well. A real failure is settled as `failed`, which "Try Again" (`retry`) needs. A cut answer (`ActionsDetection.isPartial`) keeps its actions and is logged; with none it is `failed`, never `empty`. Neither the database nor `ActionDetectionStatus` can say "some may be missing" yet. `MeetingsPlugin.deactivate()` stops the actions before the notes.
- A process with content starts only through `ActionsProviderCall.run` (`ProviderFeatureID.meetingsActions`, `background` lane). `ActionsAuthorization` keeps no answer: gate, switch, choice, model and "the meeting is live" are read again directly before each process.
- `ActionsRecovery` runs in `MeetingsLibrary.performOpen` before anyone else has the store and never stops the open: on a newer schema only the actions stay as they are.

## Card source

`MeetingActionSource` reads and edits only. `approve` and `sendToAutomation` answer `notConnected` (the card's own state for a stale revision, a card under way or one that still asks), and it asks `ActionConnectors` only for what a card is drawn from. `MeetingActionMapping` is pure: names are the speakers' current ones, an owner who is gone is an open question again, a time with less than its field takes (a day or a start where the app needs a start and an end) is shown and keeps the card at `needsYou`, and the revision covers everything the card shows and sends. Every change is announced through `changed()`.

## Content

No title, quote, name, field value or transcript text reaches a log or an error: logs carry counts and closed codes (`ActionsTriggerTests.theLogLinesOfTheActionsCarryNoContent`), and `MeetingsStore.access` turns GRDB's errors, which print the statement's arguments, into `MeetingsStoreError.database(code:)` or `.unreadable`. An error of `MeetingsStore.open` is not mapped; only its type may be logged.
