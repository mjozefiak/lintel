---
paths:
  - "Sources/NotesPlugin/**"
  - "Tests/NotesPluginTests/**"
---

# Notes plugin: registration, workspace, shortcuts

Read first: `Sources/NotesPlugin/`, `Tests/NotesPluginTests/`, `.ai/specs/2026-11-04-notes-workspace.md`, `docs/decisions/0008-main-window-and-notes-library.md`.

## Registration and the lazy library

**Registered in `PluginRegistry` in every build since step 7.1** (Notes enabled): every user has the Notes section, but the library is lazy: a fresh profile has no Keychain item, no `notes.sqlite` and no `plugins.notes.*` key until the first write (listing, opening, history, comments, reconcile and the sweeps read only when `notes.sqlite` already exists: `NotesPlugin.hasLibrary`).

## Plugin (step 1.2)

Step 1.2: `NotesPlugin` (manifest `notes`, order 5, `defaultEnabled: true`, `canBeDisabled: false`), a `notesSection` stub through `workspaceSections`, DEBUG-only `NotesQAFixtures` shown with `--qa-notes` (sets `plugins.notes.qaFixtures`, not a contract).

## Workspace (Phase 3, step 3.2)

`Library/` (`NoteLibrary` and its parts, `NoOverlays` as the overlay ports until the store), `Document/` (`NoteRoute`: the `openNote` route is kind `openNote`, id the note key's raw value; `NoteDocumentModel`, one per note on screen) and `UI/` (`NotesWorkspaceModel`: rows, groups and documents keyed by `NoteItemID`, `openedID` for the one note in the full window (phase 3b retired the tabs, `NoteTabSet`, `NoteTabBar` and the path bar; `NotesUIScanTests` keeps them out), `handle(_:)` for routes (selects and opens), `handleClose()` for ⌘W (leaves the full window first); `NotesSectionView` with `Explorer/`, `FullWindow/NoteFullWindowBar` ("‹ All notes", ⌘[ / Esc, the note's actions and strips), `NotesStatusBar` and `NoteDocumentView`; colours only through `LintelBrand`, scanned by `NotesUIScanTests`). The shell wires `PluginContext.noteSources` (active plugins only, a mismatched or repeated id dropped and logged once by `AppCoordinator.activeNoteSources`), `noteSourcesChanged` (`NoteSourcesRelay`, signalled when a plugin is switched on or off) and `openNote` (to `MainWindowRouter.open`; `true` only when a section handled it, so Meetings' ⌘O opens the Notes section and otherwise its own window). The dictation history has an "Open in Lintel" action (⌘O).

## Shortcuts and docs (steps 7.x)

⌘N (New Note), ⌘⇧C (Copy Markdown), ⇧⌘M (comment on the selection), ⌘↩ (send a comment) act only while the main window is key; ⌘P (Go to Note…, the command palette: `Palette/`, `CommandPaletteEntries` pure, `NotesWorkspaceModel+Palette`, `NoteCommandPalette`; it lists the notes in the explorer's order, then `PluginContext.availableCommands`, which the shell fills with the active plugins' commands without key-event ones and Open Settings) and ⌘⇧H (Hide content: `NotesWorkspaceModel.hidesContent`, session-only and never stored, blurs the explorer list, document and inspector, masks titles with "••••••" and shows the strip "Content hidden…"; the palette stays closed while hidden) are `CommandInfo` menu items of the Notes section since step 7.1 and are listed in `BACKWARD_COMPATIBILITY.md` section 5; below the width the inspector needs (explorer 250 + inspector 300 + 420 × text scale) the inspector hides and the path bar's button shows it over the document (`inspectorFits`). QA `plugins.notes.qaPalette` / `qaHidden`. The release gate flip and its rollback (export first: `notes.sqlite` is encrypted with a login-keychain key) are in the ADR 0008 addendum "Notes enabled"; the budgets are in `docs/perf.md` ("Notes workspace", all "not yet measured"); every DEBUG QA key is in `docs/qa.md` and none is a contract.
