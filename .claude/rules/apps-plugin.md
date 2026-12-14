---
paths:
  - "Sources/AppsPlugin/**"
  - "Tests/AppsPluginTests/**"
---

# App search plugin

Read first: `Sources/AppsPlugin/`, `Tests/AppsPluginTests/`, `.ai/specs/2026-11-01-app-suggestions.md`.

## Search

Directory scan is the source of truth; `NSMetadataQuery` only supplements. Dedupe by bundle ID. Icons load off the main thread (`IconCache` in the shell). Settings `plugins.apps.roots` and `plugins.apps.spotlight`; list cache `apps.json` in the plugin's caches directory.

## App suggestions

**App suggestions** (Phase 1): `ActivityTracker` counts time in front through the `WorkspaceClient` activation and idle-time ports (5 s threshold, a 10-minute heartbeat only while the user gives input), `ActivitySeeder` fills history once from Spotlight's `kMDItemUsedDates`, `ActivityStore` owns `Plugins/apps/activity.json` (versioned JSON through `AtomicFile`, deferred writes, one `.corrupt` copy, read-only for a newer version), `SuggestionEngine` picks the top 5 by decayed frecency and `AppSuggestionSource` (`suggestionSources`) gives them to the shell's "Suggested" section. This is the only reason `AppsPlugin` depends on `LintelPersistence` (`AtomicFile`). Settings `plugins.apps.suggestions.enabled` / `.hidden` and the Apps settings pane (`AppsSettingsPane`: in the main window `AppsPaneContent` on the `SettingsPane` template with Basics, Advanced (Spotlight, searched folders) and Data (Reset Suggestions…), banner from `settingsStatus` "N apps indexed."); QA keys `plugins.apps.qaActivity` / `qaLiveActivity` (DEBUG only).
