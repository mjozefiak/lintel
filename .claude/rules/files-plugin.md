---
paths:
  - "Sources/FilesPlugin/**"
  - "Tests/FilesPluginTests/**"
---

# File search plugin

Read first: `Sources/FilesPlugin/`, `Tests/FilesPluginTests/`, `docs/perf.md`.

## Index

`RootPlanner` decides the roots from the settings and Full Disk Access (without it Desktop, Documents, Downloads and iCloud Drive are skipped unless added one at a time, so there are no TCC prompts); `IgnoreRules` (default exclusions `node_modules`, `.git`, `~/Library`, caches, `DerivedData`; user names, `*` patterns and paths); `BulkScanner` (`getattrlistbulk`, parallel on a GCD queue, never enters packages, other volumes or firmlinks; only a root may be a symbolic link, which is followed); `NameStore` (flat arrays, about 80 B per entry) owned by `actor FileIndex`, which publishes immutable copies so a search never waits for a scan; `FileSearch` (parallel top-N, byte prefilter, then `FuzzyMatcher`); `FileEventWatcher` + `RescanPlanner` (FSEvents, coalesced rescans, dropped events and `MustScanSubDirs` handled); `IndexSnapshot` (versioned LZFSE file written atomically to `Plugins/files/index.snapshot`, replayed from its FSEvents id on launch); `IndexController` runs all of it. About a minute after a start from a complete snapshot it reads the history since the snapshot's id once more (`secondReadDelay`, one further attempt when the stream does not start or reports dropped events; dropped events of the second stream cause no scan, but another scan its history asks for and the live stream did not is carried out, so a request for `/` still scans every root); until that read reaches `HistoryDone` or every root was scanned again, saves keep the snapshot's id. Once a cancellation (quit, disable, a new plan) cut a scan short, every save is partial (`complete: false`), so the next start scans every root. Tests inject the streams and the clock (`Configuration.makeStream`, `clock`).

## Path mode

**Path mode** (spec `2026-11-02-file-path-search`): a query starting with `/` or `~` is answered by `PathSearchSource` (`files.path`) instead of the index: `PathQuery` splits it into folder and filter, `DirectoryLister` reads that one folder from disk with `BulkScanner.list` (index exclusions do not apply; hidden entries only for a `.` filter or the hidden setting), and `TCCPathResolver` (`LintelPersistence`, over `TCCProtectedLocations` in `LintelCore`) keeps it from opening protected places without Full Disk Access (it checks every path on the way, links included, before touching it); its uses are recorded without a query prefix.

## Settings and first scan

Settings `plugins.files.*` and the Files settings pane (`FilesSettingsPane`: in the main window `FilesPaneContent` on the `SettingsPane` template with Basics (Folders to index, Include iCloud Drive), Advanced (searched folders, protected folders, exclusions, hidden files) and Data (Rebuild…); banner from `settingsStatus`: "Indexing hasn’t started" with Start Indexing and Allow Full Disk Access, progress, "Ready · N items indexed.", `acknowledgedPermissions: [.fullDiskAccess]` while it runs without it); `plugins.files.qaHome` (DEBUG only) gives QA a fake home. TSan runs on `FilesPluginTests` in CI.
