---
paths:
  - "Sources/ClipboardPlugin/**"
  - "Tests/ClipboardPluginTests/**"
---

# Clipboard plugin

Read first: `Sources/ClipboardPlugin/`, `Tests/ClipboardPluginTests/`, Data Model section of the spec, `docs/decisions/0002-pasteboard-reads.md`.

## Capture, storage and settings

`NSPasteboard` is read on the main actor (ADR 0002); classification, hashing and storage run in the background. `KeyStore` (master key in the login keychain, HKDF sub-keys), `ClipStore` (SQLCipher, FTS5, AES-GCM blobs > 1 MB), `PasteboardWatcher`, `RetentionJob` (30 days / 1000 entries), `PasteService` (layout-aware ⌘V, only into the app the panel was opened over and only while it is in front, copy-only fallbacks), ⌃X Delete in the list mode asks first through the shell (`ClipboardSearchSource.deleteConfirmation`), settings `plugins.clipboard.*` and the Clipboard settings pane (`ClipboardSettingsPane`: in the main window `ClipboardPaneContent` on the `SettingsPane` template with Basics (Keep clipboard history, Keep for, At most, the shortcut), Advanced (ignored apps) and Data (Clear History…); banner from `settingsStatus`: "Ready · Recording. N entries.", "History is paused" (error) with Try Again (`.plugin(id: "retry")`, the plugin's own retry; nothing is deleted) while the key cannot be read, pasteboard access, the reset notice and the paused state; Erase Data is in Features → Advanced). Tests use a named pasteboard, an in-memory keychain and temporary directories.

## Search index

`clip_fts` is rebuilt after deletes ([core-persistence](core-persistence.md), "Search index rebuild"). A blob file is written before its row, so nothing takes a file that no row names yet for waste: the orphan sweep leaves files written within the last hour, and "Clear History" removes only the files named in the transaction that deletes the rows. Every transaction that permanently deletes entries calls `queueSearchCleanup` or rebuilds in the same transaction ("Clear History", which also runs `VACUUM`). No FTS5 `secure-delete`: it would slow every paste and copy of a long entry. A new delete path needs a case in `ClipSearchIndexTests`.
