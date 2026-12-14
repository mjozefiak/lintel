---
paths:
  - "Sources/NotesPlugin/History/**"
  - "Sources/NotesPlugin/UI/History/**"
  - "Sources/NotesPlugin/Agent/**"
  - "Tests/NotesPluginTests/History/**"
  - "Tests/NotesPluginTests/Agent/**"
  - "Tests/NotesPluginTests/Revise/**"
  - "Tests/NotesPluginTests/Fixtures/revise/**"
---

# Notes plugin: history, proposals, agent revisions

## History, Compare and Restore (step 4.5, `History/`, `UI/History/`)

The inspector has a History tab next to Details (`NoteInspectorTab`); `NoteHistory` (pure) lists the revisions of the shown layer's document newest first as `HistoryEntry` (who, when, a count of edited/added/removed blocks, never text; discarded ones are not listed; the head and proposals have no Restore, the first revision has no Compare), `NoteDiff` (pure, block level over `MarkdownBlocks.split`, with the author of each block from `blocks_json`) feeds the inline Compare that replaces the document while `NoteDocumentModel.compare` is set, and Restore (`NotesWorkspaceModel.restore`) goes through the layer's one `RevisionWriter.restore`: a new applied `human` revision with `restored_from` and the authors of the chosen one, nothing removed; it is not offered on a detached overlay and refused with `plugins.notes.readOnly`. The strip "Your edits were kept as a proposal" (`NoteEditingSession.keptAsProposal`) has a Compare action.

## Proposals (step 6.3)

A pending `proposed` revision (a source rewrite on a note with user writing, or text kept after a compare-and-set loss) shows a dot after the tab's title, a count on the History tab and Compare/Apply/Discard on its History row; Compare shows it against the head it would replace with Apply and Discard in the header. Apply is `RevisionWriter.applyProposal(id:expectingHead:)` (a new `applied` revision of the proposal's author through compare-and-set, the proposal set to `discarded`; a moved head or unsaved typed text writes nothing), Discard is `discardProposal(id:)`; neither deletes a row (Discard of a proposal that holds the user's own typed text, author `human`, asks first and records `resolved` in `meta_json`; `prune` keeps an unconfirmed one), both are refused on a detached overlay, with `plugins.notes.readOnly` and while a revise run holds the lock. QA `plugins.notes.qaHistory=history|compare`.

## Agent revisions (Phase 6, `Agent/`)

`ReviseNotesPrompt` (versioned, BC section 5, pinned digest in its test) and `ReviseGuard` (pure: bidi and control characters stripped with `MarkdownText.strippingBidiAndControls`; only the commented blocks, planned by `ReviseUnitPlanner` from the open threads and their `anchor_block_hash`, can change; a block you edited after the comment is skipped and reported; a unit with another block count or kind, new links, images or HTML, an empty answer or one longer than 3x the input (never less than 120 characters) is rejected and left as it was), `EditLock` (the state machine `idle > flushing > waitingForModel > generating > validating > applying > idle` with the ends `cancelled`, `timedOut`, `rejected`, `conflict`, `failed`; the editor is read-only from `generating`; the 10 minute limit counts only `generating` and is checked against an injected clock) and `ReviseService` (`@MainActor`, one run per document; takes the `LLMLease` on the notes model at `background` priority through `ReviseModelLeasing`, key `(model file path, 8192)` built like Meetings' `NotesPipeline`, waits and polls on `busy` and on a `yielded` generation, flushes and captures the head in one main-actor step, applies ONLY through `RevisionWriter.appendApplied(expectingHead:)` as an `agent` revision (a moved head or typed text is a `conflict`: nothing is written), answers and resolves the revised threads, queues "Ask agent" behind a running run, cancels on Cancel, a closed tab and `deactivate()`; no prompt, answer, note or comment is ever logged). `NotesPlugin.modelUsage.isInUse` is `runActive || LLMLease.shared.isInUse(modelID: path)` and its `reserveRemoval` blocks a new run (`NotesModelUsageParityTests`). The lock strip, the report strips and "Ask agent" are in `NotesWorkspaceModel+Revise`; Regression corpus (step 6.4): `Tests/NotesPluginTests/Fixtures/revise/` with `ReviseRegressionTests` (offline, snapshots of the prompt and of the result) and `RealReviseTests` (real model, off by default, `LINTEL_REVISE_LLM_MODEL`, never run in CI; procedure in `docs/qa.md`, budgets in `docs/perf.md`, all "not yet measured"). QA `plugins.notes.qaRevise`.
