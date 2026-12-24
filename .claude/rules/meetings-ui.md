---
paths:
  - "Sources/MeetingsPlugin/UI/**"
  - "Sources/MeetingsPlugin/Export/**"
  - "Sources/MeetingsPlugin/MeetingsPlugin+*.swift"
  - "Tests/MeetingsPluginTests/UI/**"
  - "Tests/MeetingsPluginTests/Export/**"
---

# Meetings plugin: library list mode and settings pane

## Library list mode (step 1.11, `MeetingsPlugin+Library.swift`)

`MeetingsLibrarySource` (`PanelModeSource`; rows newest first from `MeetingsStore.libraryEntries`, at most 1000, no paging, which is the shell's `modeLimit`; a query is folded like the index and matches the title and notes through `meeting_notes_fts` and the transcript through `meeting_fts`, every word a prefix inside one segment or the notes; filters ⌘1 All, ⌘2 With Notes, ⌘3 Needs Attention = `incomplete`/`failed` meetings or `failed`/`stale` notes), `MeetingLibraryPresentation` (title or "Meeting <date>", date, duration, source app from `source_bundle_id`, one badge for the meeting or notes state), `MeetingPreviewBuilder` + `MeetingLibraryPreview` (notes if any, else the transcript, shown with `Text(verbatim:)` after `MarkdownExporter.cleaned`: no Markdown is rendered, no link is active, no image loads; cut at 20 000 characters), `MeetingsLibraryActions` (Return copies the Markdown with the transient and concealed markers, for this Mac only, as the window's "Copy Markdown" does, ⌘O / ⌘Return opens `MeetingWindowController`, ⌘R writes the notes again (`NotesService.regenerate`), "Download Notes Model" opens Settings on a row that waits for the model, ⌃X deletes through `deleteMeeting` with the spool after the shell's confirmation (`MeetingsLibrarySource.deleteConfirmation`, "Delete this meeting?"; the action itself no longer arms a second press), like dictation and clipboard; active meetings are refused), and a status banner or empty state when the library is unavailable. The mode never calls `PluginContext.usage` and never writes `ranking.sqlite` (tests assert it).

## Settings pane

The Meetings settings pane (`MeetingsSettingsPane`): in the main window `MeetingsPaneContent` on the `SettingsPane` template (prototype `set-meetings`) with Basics (Record meeting, Write notes after each meeting and, while it is on, the notes model with its `ModelChoiceRow` summary, Speech model with its summary and "Use Downloaded Model" (`UseDownloadedModelButton` in `LintelUI`) while it comes from a folder the user chose, a Speaker model row only while that model does, the Whisper language only for Whisper, Keep meetings for), Advanced (input device, echo reduction, meeting suggestions with the muted and added apps, Test System Audio) and Privacy and data (the consent reminder, Clear Library…, Delete Temporary Recordings…, all destructive ones behind `.destructiveConfirmation`); banner from `settingsStatus` (`MeetingsPlugin+Status.swift`), which only reads the speech model place and microphone that `MeetingsSettingsModel.refreshStatus()` caches on activation, pane appear and app activation: "2 things to do" with one "Fix Next" (`.plugin(id: "allowMicrophone")`, asks only on the click) for a `.notDetermined` microphone plus a missing speech model, then "1 thing to do" with Get It in Models (`.models(packageID:)`) or Allow Microphone, "Meetings are paused" (error) with Try Again (`.plugin(id: "retry")`) when the library cannot be opened, else Ready; a denied microphone is listed by the shell and counted in the number (`ThingsToDo`); the speaker model is never counted and System Audio Recording (unreadable) is never a problem; Erase Data stays in Features → Advanced.
