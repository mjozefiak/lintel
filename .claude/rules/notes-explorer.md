---
paths:
  - "Sources/NotesPlugin/Library/**"
  - "Sources/NotesPlugin/UI/Explorer/**"
  - "Sources/NotesPlugin/UI/States/**"
  - "Sources/NotesPlugin/UI/FullWindow/**"
  - "Sources/NotesPlugin/UI/Panes/**"
  - "Sources/NotesPlugin/UI/NotesSectionView.swift"
  - "Sources/NotesPlugin/UI/NotesWorkspaceModel+Explorer.swift"
  - "Tests/NotesPluginTests/Explorer/**"
  - "Tests/NotesPluginTests/Library/**"
  - "Tests/NotesPluginTests/Workspace/**"
---

# Notes plugin: explorer, search, states, layout

## Explorer lists (owner decision 2026-11-07, ADR 0008 deviations 14 and 15)

The explorer has a Notes / Dictations switch (`NoteCollection`, classified by the `dictation` plugin id or `NoteKind.dictation`, nothing imported): Notes lists meetings and manual notes, Dictations only dictations; search, counts, paging, states and ⌘P follow the list on screen, the choice is in memory per window, opening a dictation switches to Dictations. "Make note" on a dictation copies its cleaned text into a NEW manual note with no link back (`NotesStore.createManualNote(body:)`, `NotesWorkspaceModel.makeNote(from:)`).

## Explorer model and sidebar

`ExplorerModel` owns the collection (`NoteCollection`: `all`, `meetings`, `voice`, `dictations`; setting `plugins.notes.explorer.collection`; `voice` has a sidebar row, empty or not, only while a `voicenotes` source exists, and without one a shown or stored `voice` is All notes with the stored value kept), the sidebar counts (`NoteLibrary.counts()`) and the selection; `NotesWorkspaceModel+Explorer` has the empty states (`ExplorerEmptyContent`, pure, the dictation shortcut read through `PluginContext.commandShortcut("dictation.record")`), the sidebar click and the retry. The shell draws Workspace mode's sidebar (`LintelApp/Window/MainSidebar`, pure ordering in `MainSidebarModel`): each active section's `WorkspaceSection.sidebar` block (Notes: `NotesSidebarBlock` over `SidebarRow` of `LintelUI`) or one default row, and a Settings row; `EmptyStateView` is the shared empty state. Gallery scenes `notes.explorer`, `notes.preview` and `notes.sidebar` (`NotesPlugin+Gallery.swift`, DEBUG) draw the real views over `NotesQAFixtureSource`.

## Search and states (steps 3.4 and 3.5)

The explorer's search field lists through `NoteLibrary.list(matching:)` (sources only until the store, step 4.0; the hit's snippet is marked by `NoteRowPresentation.highlightRanges`); `UI/States/` holds `NotesWorkspaceModel.Screen` (loading, locked, empty with `recordingOff`, noResults, list), the status line, the strips (interrupted, needs a model, writing, locked, save error with a retry to the place that failed, a failed source action) and their views; QA `plugins.notes.qaState` / `qaSearch` (`docs/qa.md`).

## Notes explorer layout (spec `2026-11-24-notes-explorer-main-window`, phase 3a; PR with `Refs #255`)

The section is a list column (`UI/Explorer/NoteListView`: collection heading, `NewNoteButton(.icon)`, search, day groups, `NoteRowView` with a `LintelRing`, the meta line and the state in words) and a read-only preview (`NotePreviewView`: Notes · My notes · Transcript for a meeting, none for a dictation or a note you wrote, and no writer footer or any AI mark: owner decision 2026-11-27 on #348, `NoAuthorMarksTests.thePreviewDrawsNoWriterFooter`; `NoteLayer.writer` stays in the contract but no view reads it; the tab is the model's `previewTab` (`PreviewTab`, Notes again for every new selection), independent of the shown layer, and the Notes tab of a meeting without notes says why through the pure `PreviewNotice` (failed, waiting for a download, writing, notes off, no text yet); `Try Again` / `Write Notes` only through `LiveRecorder.retryNotes` when the recorder exists), while no tab is open; a sidebar click changes the list and leaves open tabs open (closing them would cancel an Ask agent run); the list's keys go through `NotesWorkspaceModel.handleListKey` (↑ ↓ Return ⌘⌫, Esc ends a search), a click on a row (`click(row:)`) also moves the keyboard focus to the list (`listFocusRequests`) and the selected row draws a ring while the list has it, a row view reads the model's current copy of its row (a lazy list kept a stale one and lost a search snippet), the snippet starts a few words before its first hit (`NoteRowPresentation.focusedSnippet`), and a row that leaves the list hands the selection to its neighbour (`ExplorerModel.reconcile`); a section narrower than `NotesPaneLayout.isCompact` (180 + 300 pt at Medium: a window tiled to about 310 pt by a tiling window manager; owner decision on #348: wrap and stack, never a minimum window width) stacks the list over the preview (`NoteStackedExplorer`, `NoteListView(width: nil)`, `NotePreviewView(compact: true)` with the title's buttons under it, the tabs on a `WrappingRow`, 14 pt margins and the transcript's speaker above the words through `\.notesCompact`) and hides the list while a note is open in the full window, the shell turns the sidebar into a 56 pt rail of symbols below a 640 pt window (`MainSidebar.width(windowWidth:)`, `MainWorkspaceView`, `\.lintelSidebarRail` in `SidebarRow`), the status bar wraps, and `NotesNarrowLayoutTests` keeps the margins of the `narrow-*` gallery states empty; while no tab is open the strips (`explorerStrips`: Hide content with its way back, notes that can't be opened with Try again, a failed delete) run across the list and the preview, and Hide content also leaves out the sidebar's numbers (`sidebarCount`) and the status bar's count; `SidebarRow` keeps a press action for VoiceOver, Voice Control and Switch Control; QA `plugins.notes.qaSelect=<key>[@<tab>]`; Open (Return, double click, ⌘P, a route) shows the note in the full window (phase 3b): the shell's sidebar hides through the additive `WorkspaceSection.hidesSidebar` (`LintelApp/Window/MainWorkspaceView`), the inspector and the editor are unchanged, "‹ All notes" / ⌘[ / Esc / ⌘W go back with the note selected and the preview on the tab that was shown, and going back never cancels an Ask agent run (the document stays while its lock is active and goes after the run if the user moved on).
