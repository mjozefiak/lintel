---
paths:
  - "Sources/NotesPlugin/Storage/**"
  - "Sources/NotesPlugin/Settings/**"
  - "Sources/NotesPlugin/Export/**"
  - "Sources/NotesPlugin/Document/RevisionWriter.swift"
  - "Sources/NotesPlugin/Document/NoteDocumentRegistry.swift"
  - "Sources/NotesPlugin/Document/OverlaySeeder.swift"
  - "Sources/NotesPlugin/Document/SourceReconciler.swift"
  - "Sources/NotesPlugin/Document/NoteDeleter.swift"
  - "Sources/NotesPlugin/Document/NoteTrashSweep.swift"
  - "Sources/NotesPlugin/Document/NoteEditingSession.swift"
  - "Sources/NotesPlugin/Document/NoteOverlayContent.swift"
  - "Sources/NotesPlugin/Agent/ReviseService.swift"
  - "Sources/NotesPlugin/NotesPlugin+KeptCopies.swift"
  - "Tests/NotesPluginTests/Storage/**"
  - "Tests/NotesPluginTests/Delete/**"
  - "Tests/NotesPluginTests/Export/**"
  - "Tests/NotesPluginTests/Settings/**"
---

# Notes plugin: store, revisions, delete, export, retention

## Store (step 4.0, `Storage/`)

`NotesKeyStore` (`MasterKeyStore(service: com.lintelapp.notes)`, HKDF `sqlcipher`), `NotesLibraryOpener` (LAZY: opens on first need, never in `activate()`, a manifest read or a settings pane; only `errSecItemNotFound` archives to `notes.sqlite.unreadable-<date>`, any other Keychain error disables editing and deletes nothing), `NotesStore` (`notes.sqlite`, SQLCipher, migration `v1-notes`: `note_doc` with the partial unique index `note_doc_live`, `note_revision` with `UNIQUE(doc_id, seq)`, `note_comment`, `note_fts` over the head of applied revisions through the view `note_fts_source` that folds `ł`, `đ`, `ø` (`NotesFullTextFolding`, frozen); a database with a newer migration is read-only; every write refuses while `plugins.notes.readOnly` (hidden) is on), `StoreOverlayIndex` (the `OverlayIndex`/`OverlayDetacher` ports over the store, not wired into the workspace before step 4.2, which still uses `NoOverlays`), `NotesSearchMerge`, `NotesError` (stable codes) and `NotesLogging` (codes, counts, durations and hashed keys only), `eraseData()` (Keychain item plus `Plugins/notes/`, never the sources).

## Revisions and editing (step 4.2, `Document/`, `Attribution/`)

`RevisionWriter` (the one writer per layer document: a 1 s debounce on the injected clock, flush points, amend until referenced, seed + first `human` revision in one transaction pinned to the rendered snapshot, proposal on a compare-and-set loss, `restore`/`appendApplied`/`appendProposal`/`reconcile`, pruning at 200 revisions with re-anchoring first, `blocks_json` through `BlockAttribution`; with `plugins.notes.readOnly` it never writes), `OverlaySeeder` (per-layer seed plan, allowed states), `NoteDocumentRegistry` (one writer per `NoteDocumentID`, `flushAll` on window close and `deactivate()`, tab release) with `RegistryOverlayDetacher` (the one detach: flush, re-key, delete unkept detached rows when not open), `SourceReconciler` (per-layer `version`, open documents only, detach sweep through `exists` in batches of 500, on activation and every 10 minutes), `NoteEditingSession` (editor to writer) and `NoteOverlayContent` (head over source text; a detached note never reads the source). The overlay ports are wired to the real store (`LazyStoreOverlays`, opens on first need and answers "no overlays" while no library exists); the editor itself is not yet hosted in the section (step 4.3+).

## Delete and kept copies (step 4.6)

Delete is always behind a confirmation sheet (`NoteDeleteConfirmation`, prototype `dlg-delete-*`; ⌘⌫ in the explorer only on the focused row, the row menu and Details → Actions → Delete…); `NoteDeleter` calls the owner's `NoteSource.delete` FIRST and removes the overlays only after it succeeded (a refusing or failing owner, an owner that is off, a meeting being recorded or processed: nothing changes and a strip says so); a manual note and the copy of a removed recording ("Recording removed") have no owner; the writers of a deleted note are discarded without writing (`RevisionWriter.discardPending`). A recorded note's title is a field when its owner supports `NoteSourceEditing` and is renamed there, never in `notes.sqlite`. The source-side confirmations (Clear Library, Clear History, Erase Data) read "N copies in Notes are kept" from `PluginContext.keptNoteCopies` (answered by `NotesPlugin.keptNoteCopyCount`, which never opens a store that does not exist) and, ONLY when the user ticks "Also delete kept copies" (off by default) and ONLY after the owner's own deletion succeeded, call `PluginContext.deleteKeptNoteCopies` (`NotesPlugin.deleteKeptNoteCopies`: it asks the owner which recordings are gone and deletes the detached copies, an owner that cannot answer loses none; after Erase Data every copy of that owner goes, never a manual note). The panel's ⌃X confirmation is keyboard-only and has no checkbox, so a copy there stays (badged "Recording removed"). QA `plugins.notes.qaDelete=…`.

## Removed notes (voice notes, LIN-139)

A source that conforms to `NoteSourceRemovals` records the notes it removed for good. `NoteRemovalSweep` (`Document/`) starts every sweep and every trash sweep: it asks about the keys Notes holds (`heldSourceKeys` plus the open writers), stops the writers without writing and deletes all their documents and folder entries (`deleteRemovedNotes`). `NoteLibrary.sweep` and `SourceReconciler.reconcile` ask `removedKeys` before they detach, so a removed note never becomes a kept copy; an error changes nothing.

## Settings pane, export and retention (step 4.7, `Settings/`, `Export/`, `Storage/NotesStore+Retention.swift`)

`NotesPlugin.settingsPane()` (`NotesSettingsPane` on the `SettingsPane` template; it reads settings and the install state of the catalog models only, no store, no Keychain) has Basics (the notes model picker over the installed `LLMModelCatalog` models plus the one in use, default = stored choice, else the first installed, else the catalog default, written only when the user picks; the Details toggles, shared with the inspector through `NotesPlugin.preferences`) and Data: **Export All Notes…** (`NotesExporter`: every live overlay is reconciled first, then one `.md` per document head, stripped with `MarkdownText.strippingBidiAndControls`, plus `manifest.json` schema 1 with key, `doc_id`, kind, layer, title, created/updated, authors per block and open comments with quotes; leftover detached rows are skipped; written to a hidden temporary folder next to the destination and renamed, never replacing an existing folder; 0700/0600) and **Erase Notes Data…** (`ConfirmSheet`, `NotesPlugin.eraseNotesData()`: open documents are dropped without writing, then `NotesLibraryOpener.erase()`; Meetings and Dictation data are untouched). `modelUsage` reports the notes model as optional (`isInUse` stays at its default until step 6.2). Retention: `NotesStore.applyRetention` deletes leftover detached rows (no user writing, no open comment, not open) on store open and in each sweep and runs `VACUUM` at most daily after a delete. QA `--qa-settings notes`.

## Notes explorer data (spec `2026-11-24-notes-explorer-main-window`, step 1.4, no UI and no caller yet)

Migration `v2-explorer` adds `note_doc.deleted_at` with the partial index `note_doc_deleted`, the tables `note_folder` and `note_folder_entry` (`key` primary key: one folder per note, `ON DELETE CASCADE`), the view `note_fts_source` with `deleted_at IS NULL` and the trigger `note_fts_trash` (a trashed document leaves `note_fts`, a restored one is indexed again). `NotesStore+Trash.swift` (`TrashStamp`, trash, restore, `trashAll` / `restoreBatch`, counts and pages for manual notes, 30-day purge that skips open documents) and `ManualNotesTrash`, the `TrashSource` for manual notes (id `notes`, `NotesPlugin.trashSources`, lazy: a fresh profile answers 0 with no Keychain call and no file; trash writes go through `writeMaintenance`, so `plugins.notes.readOnly` does not block them). `NoteTrashSweep` copies the owner's `deleted_at` from `trashedKeys` onto the overlays of a trashed recorded note (a mark, cleared only after a positive `exists`; an overlay marked when its owner purges the note is deleted, never kept as a copy; `visibleHits` is the per-page search guard), `SourceReconciler.sweep` runs trash sweep, detach sweep, folder-entry cleanup and retention with `purgesTrash` (the first sweep after a start never purges) and the sweeps run in ONE task that lives as long as the plugin is active (`NotesPlugin.startTrashSweeps()`, started by `activate()`, ended by `deactivate()`; the Notes section does not start a loop, it only asks for one trash pass when it is shown): a pass at activation, then every 10 minutes, and a trash sweep on every `library.changes` event; each pass asks `hasLibrary()` first, so `activate()` and a fresh profile still touch no file and no Keychain, and a library created later is swept from the next pass on. Search, the manual list, kept copies and their count and export filter `deleted_at IS NULL`. The layer `mine` (My notes) is written only by `human` (`RevisionWriter` throws `NotesError.mineIsHumanOnly`; `ReviseService` answers `nothingToRevise` on it without taking the model).
