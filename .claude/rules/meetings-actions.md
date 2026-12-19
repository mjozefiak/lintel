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

- `ActionsService` (`@MainActor`) owns the queue and runs one job at a time; every database access and the detection run off the main actor (`ActionsIO`, `@concurrent`), and every call of the store waits on a thread of Dispatch (`ActionsIO.database`), never on one of the cooperative pool: the pool has as many threads as the Mac has cores, and a job that waits there for a busy database starves every other task (on a three-core CI runner a test that held the database never got its turn to let it go; `ActionsJobTests.aResultThatWaitsForTheDatabaseLeavesThePoolToOtherTasks`). `ActionsBoard` is the thread-safe status per meeting that `ActionSource.detectionStatus` reads.
- The only automatic way in is `NotesService.Dependencies.notesStored`, called in `conclude` for a `.stored` result (`ok` or `partial`), never for `.storedStale` or `.discarded`. It carries the provider **as chosen** (the alias), not the exact model of the note's mark. Notes written on this Mac queue nothing (their writer policy is step 1.6).
- `mayRun` (accepting, gate, detector, `plugins.meetings.actionsEnabled`, the job's writer is the one chosen now) is asked when a job is queued and before it starts. Before it starts the row is read again: live, `ready`, notes `ok` or `partial`, `actions_status` still the expected one, and the notes written by the job's provider.
- One job per meeting. A newer one takes the place of the one that waits, with its writer, and stays a retry (`expected = failed`) when either is one, so a Try Again that answered yes runs. A retry also starts from `none` (a running one ended with nothing to ask meanwhile), and a retry whose turn came while the notes were being written again waits for them (`waitingForNotes`): the next notes of that meeting run as that retry.
- `claimDetection` reads the row, the document and the identity of the notes (`NotesIdentity`: status, time, text) and writes `running` in one transaction. Only its `DetectionClaim` finishes or settles that run (`MeetingsStore.detectionHolds`, in memory). `finishDetection` stores nothing when the notes are not those any more (written again, or stale after a rename or "To ja") and asks `isWanted` (cancelled, switch, choice) last, directly before the commit: there is no check on the main actor that a write could outrun. That closure runs inside the transaction and must not read the store.
- A stopped or superseded job (plugin off, quit, trash, delete, another writer, the switch, other notes) puts the earlier `actions_status` back and stores nothing; `finishDetection` refuses a trashed meeting as well. A real failure is settled as `failed`, which "Try Again" (`retry`) needs, but only for the notes it was made from; when that end cannot be written, what the transaction decided is what the store answers with (`unsettledStatus`) and what the board shows. `ActionsDetectionFailure.nothingToAsk` (no connected app, nothing said) always goes back to `none`, never `empty`.
- The board never outlives the database: a job left behind by an earlier start still reports its end while the same store is open, and a run whose end cannot be written is shown, and can be claimed again, as what it should say.
- A cut answer (`ActionsDetection.isPartial`) keeps its actions and is logged; with none it is `failed`, never `empty`. Neither the database nor `ActionDetectionStatus` can say "some may be missing" yet. `MeetingsPlugin.deactivate()` stops the actions before the notes.
- A process with content starts only through `ActionsProviderCall.run` (`ProviderFeatureID.meetingsActions`, `background` lane). `ActionsAuthorization` keeps no answer: gate, switch, choice, model and "the meeting is live" are read again at both questions of `ProviderRunner.run`, the meeting first (it may wait for the database) and the consent after it.
- `ActionsRecovery` runs in `MeetingsLibrary.performOpen` before anyone else has the store and never stops the open: on a newer schema only the actions stay as they are.

## Card source

`MeetingActionSource` reads and edits only. `approve` and `sendToAutomation` answer `notConnected` (the card's own state for a stale revision, a card under way or one that still asks), and it asks `ActionConnectors` only for what a card is drawn from. A change is one transaction (`MeetingsStore.changeAction`): the app's fields are asked for first, then the check, the write, the readiness and the returned card belong together, so whatever throws has changed nothing. `MeetingActionMapping` is pure: names are the speakers' current ones, the candidates for "Who will do it?" are the guard's (`ActionGuard.owners`, the one rule), the owner the user chose stays one more entry after the two while that speaker has a name and is on that track, an owner who cannot be chosen any more is an open question again, a value or a type this build does not know (stored, or the app's) is reported as `ActionValue.unsupported`, counts as missing and is read-only whatever the app says (the store refuses it too; its JSON stays), a chosen mail account stays the choice also when `ActionConnectors` does not name it (it names the card's app and the preferred one only; with none at all the card is `notConnected`), a time with less than its field takes (a day or a start where the app needs a start and an end) is shown and keeps the card at `needsYou`, with or without the app's fields, a card stored as `needsYou` (the detection may have asked about something no field shows: a person or a day it could not read) stays `needsYou` when it is read again and becomes `ready` only after the user's own change of it (`changedByUser`), a card with `flags.withdrawalReported` is `needsYou` on every read whatever its row says, with the reason `ActionAskReason.withdrawalReported` from `MeetingActionMapping.askReason` and `MeetingActionSource.askReason(of:)` (a model value, no words; `ActionItem` and `ActionSource` in `LintelKit` have no field for it, so no screen can show it before an additive change there), and only `MeetingsStore.answerReportedWithdrawal` clears it, in the same transaction as the user's edit of a field or owner answer, or `confirmReportedWithdrawal` (nothing offers that yet, LIN-58), before the readiness is worked out again; the account choice does not answer it, and the revision covers everything the card shows and sends. Every change is announced through `changed()`.

## Content

No title, quote, name, field value or transcript text reaches a log or an error: logs carry counts and closed codes (`ActionsTriggerTests.theLogLinesOfTheActionsCarryNoContent`), and `MeetingsStore.access` turns GRDB's errors, which print the statement's arguments, into `MeetingsStoreError.database(code:)` or `.unreadable`. An error of `MeetingsStore.open` is not mapped; only its type may be logged.
