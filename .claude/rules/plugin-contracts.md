---
paths:
  - "Sources/LintelKit/**"
  - "Tests/LintelKitTests/**"
  - "Sources/LintelApp/PluginRegistry.swift"
  - "Sources/LintelApp/PluginHost.swift"
  - "Sources/LintelApp/PluginServicesStore.swift"
  - "Sources/LintelApp/Migration/PluginDefaultsMigration.swift"
  - "Sources/LintelApp/Migration/NotesDefaultMigration.swift"
---

# Plugin contracts, registration and defaults

Read first: `Sources/LintelKit/`, `CODE_REVIEW.md` (plugin rules), `BACKWARD_COMPATIBILITY.md`.

## Defaults (owner decision 2026-11-24)

Dictation and Meetings (the core) are on and Notes is always on; Apps, Files, Clipboard and Windows (add-ons) are off. `PluginDefaultsMigration` (`LintelApp/Migration/`) pinned the old defaults once for installs that ran before, so a later default change needs the same kind of pin. Automatic meeting notes (`plugins.meetings.notesEnabled`) are on by default since #252 and `NotesDefaultMigration` (same folder, marker `app.notesDefaultMigrated`) pins `false` for those installs; both steps share one "ran before" answer in `AppEnvironment.pinPreviousPluginDefaults`.

## Shared per-plugin services

`PluginServices` (a port in `LintelKit`, `PluginContext.services`; the host's implementation `AppPluginServices` lives in `LintelApp`, one per app) holds typed, per-plugin shared values (`PluginServiceKey`, the plugin named by `PluginContext.pluginID`) for one app instance, made on first request and torn down by the host when it quits; it replaces process-wide globals (the Windows plugin's `JournalOwner` is one). A context built without a host gets `UnsharedPluginServices` (nothing shared).

## Main window additions

Main window additions (ADR 0008, `Sources/LintelKit/MainWindow.swift`): `WorkspaceSection`/`WorkspaceRoute`, `SettingsStatus`/`SettingsStatusAction`, `ModelUsage`/`ModelKind` (with `customFolder`, the folder a plugin loads the model from, shown by the Models pane), `SettingsGroup`, `CommandInfo`, `ActionConfirmation`; the `workspaceSections`, `settingsStatus`, `modelUsage` and `busyReason` (`BusyReason?`: `.recording` or `.processing`, default `nil`) contributions (requirements with empty defaults); `PluginManifest.canBeDisabled` (enforced by `PluginHost`), `settingsGroup`, `summary` (the one-line description in Settings → Features) and `sectionTitle` (the launcher heading when it differs from `displayName`, read through `resultsTitle`: Apps is "Apps" in Settings and "Applications" in the launcher, Clipboard "Clipboard" and "Clipboard History"); `ResultAction.confirmation`; `OnboardingStep.text` (the welcome page's line under the heading); `Permission.isReadable`; `PluginContext.availableCommands` and `openModels`; `LintelPlugin.handleOpenedFile(_:)` (default `false`; `PluginHost.openFile` offers a file opened with Lintel to the plugins in order, `AppDelegate.application(_:open:)` waits for `start()`).

## Notes workspace additions

Notes workspace additions (spec `2026-11-04-notes-workspace`, `Sources/LintelKit/NoteContract.swift`): `NoteKey`, the open sets `NoteKind` and `NoteAuthor`, the closed `NoteState`, `NoteSummary`, `NoteLayer` and the other note value types, `NoteSource` / `NoteSourceEditing` (a plugin lets Notes read the recordings it owns; Notes never imports the plugin), the `noteSources` contribution (default `[]`), `PluginContext.noteSources` / `noteSourcesChanged` / `openNote`, `PasteboardClient.write(_:options:)` with `PasteboardWriteOptions`, and (step 4.6) `LintelPlugin.keptNoteCopyCount(ofOwner:)` / `deleteKeptNoteCopies(ofOwner:ownerErased:)` with `PluginContext.keptNoteCopies` / `deleteKeptNoteCopies`, plus `keptNoteCopiesAreUnreadable` on both (all with defaults). With the Start screen (spec `2026-12-23-start-screen`): `PluginContext.noteSourcesState` with the closed `NoteSourcesState` (default `complete`; the shell answers over the enabled plugins with note sources, so it reads `noteSources` of plugins that are not active: build sources in `init` and open nothing there). A source is a class built once: the Notes library tells a changed set by identity, so a new object at every read starts every listing over. `LintelPlugin.noteHistoryIsOff` (default `false`) with `PluginContext.noteHistoryOffOwners` (default empty) says that a plugin is on with its history off, so it has no note source; its change comes with a change of `noteSources`, which `noteSourcesChanged` tells.

## Notes explorer contracts (spec `2026-11-24-notes-explorer-main-window`, Phase 1, additive, nothing calls them yet)

`NoteSourceTrash: NoteSource` (optional refinement found with `as?`: `trash` returns the `deleted_at`, `trashAll(at:)` with `TrashBatch`, batch `restore` returning the keys that are gone, `restoreBatch(deletedAt:)`, `liveCount`, `trashedCount`, `trashed(after:limit:)`, `trashedKeys` as `[NoteKey: Date]`; 500 keys per call, the stamp is the batch with 1 µs precision) with `NoteSourceError` (`busy`, `notFound`), `TrashSource` + `TrashPage` + `TrashedItem` for stores that are not note sources (`LintelPlugin.trashSources`, `PluginContext.trashSources`), `NoteSummary.deletedAt`/`purgeAt`/`taskCount`/`wordCount`/`liveSince`, `NoteLayer.writer` with the closed `NoteWriter` (`thisMac`, `claude`; the source maps, never the UI), `LiveRecorder` + `LiveRecordingStatus` + `LiveRecordingFailure` (`LintelPlugin.liveRecorder`, `PluginContext.liveRecorder`), `WorkspaceSection.sidebar` (`WorkspaceSidebar`, `WorkspaceSidebarContext`) and the routes `WorkspaceRoute.showDictionary` / `showRecentlyDeleted`; a trashed note still `exists` and still has `content`, `list` and search never return it. Defaults for all of them are in `LintelKitTests/NotesExplorerContractTests`.

## Post-meeting action contracts (spec `2026-12-09-post-meeting-actions`, step 1.1, additive, nothing uses them yet)

`Sources/LintelKit/ActionContract.swift` (`ActionSource`, the card's values `ActionItem` / `ActionField` / `ActionValue`, `ActionDraft`, the port `ActionConnectors` with its default `NoConnectors`), `LintelPlugin.actionSources`, `PluginContext.actionSources` / `connectors` / `setMenuBarAttention`, `WorkspaceRoute.showActions(_:)` and `KeychainClient.updateGenericPassword`; which sets are open and which closed is in `BACKWARD_COMPATIBILITY.md` section 1.

## Menu-only commands (additive)

`LintelPlugin.menuOnlyCommands` (default `[]`) are commands of the menu bar menu alone, read each time it opens (`PluginHost.menuBarCommands`), for something that makes sense only now: Dictation's "Cancel Dictation" while a recording runs. Never read them for shortcuts, Settings or the palette.

## Dictation numbers contract (spec `2026-12-23-start-screen`, additive)

`Sources/LintelKit/ActivityContract.swift` (`ActivitySource`, `ActivityDay`, `CalendarDay`), `LintelPlugin.activitySource` (default `nil`) and `PluginContext.activitySources` (active plugins only, filled by `AppCoordinator.activeActivitySources`).

## Settings sections and pages (spec `2026-12-23-settings-welcome`, step 2A, additive, no page is drawn from them yet)

`Sources/LintelKit/SettingsSections.swift`: `SettingsSection` (a part of a page: `page`, `group`, `order`, `isMore`, `rows` as `SettingsRowInfo`, `onShow`, `makeView`), `LintelPlugin.settingsSections()` / `settingsHomePage` (defaults), `SettingsPageID` / `SettingsPageGroupID` (open sets), `SettingsPlace`, `WorkspaceRoute.showSettings(_:)` and `PluginCommand.shortcutPlace`. Rules for a plugin:

- **A section is rows only:** `makeView` draws no `Section`, heading or card (the page does; one card can hold rows of two plugins). A part with cards of its own (the vocabulary, "Notes are written by") stays whole. A piece has its own `@State`; a confirmation and a VoiceOver announcement hang on a single row view that is always there, never on a group of rows (each row would get one).
- **Building and drawing a section is free of effects**, like `settingsPane()`: the plugin may be off (`InactiveSettingsPaneTests` goes through every section). Work belongs in `onShow`, the same from every section of the plugin; the shell runs it once per page opening for an active plugin (`SettingsPageWork`).
- **`settingsPane()` is put together from the same row views** (Dictation, Meetings, Notes), in the pane's own file, which several source scans read. A new row goes into a row view and into its section's `rows` (`SettingsSectionsTests`: the pane and the sections hold the same rows, each listed once) and into `SettingsRowList` (`SettingsRowListTests`, the list the pages are checked against).
- `LintelApp/Settings/SettingsPages.swift` is the pure model of the pages (order, groups, add-ons, where a stored id leads); it names no plugin.
