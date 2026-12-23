---
paths:
  - "Sources/DictationPlugin/Vocabulary/**"
  - "Sources/DictationPlugin/VocabularyStore.swift"
  - "Sources/DictationPlugin/DictationStore*.swift"
  - "Sources/DictationPlugin/DictationHistory*.swift"
  - "Sources/DictationPlugin/HistorySettingsModel.swift"
  - "Sources/DictationPlugin/DictationNoteSource.swift"
  - "Tests/DictationPluginTests/*Vocabulary*.swift"
  - "Tests/DictationPluginTests/*History*.swift"
  - "Tests/DictationPluginTests/*Trash*.swift"
  - "Tests/DictationPluginTests/DictationNoteSourceTests.swift"
---

# Dictation plugin: vocabulary, history, Notes source

## Vocabulary (DICT-1.1)

`VocabularyStore` owns `Plugins/dictation/vocabulary.json`; `TermReplacer` (`LintelCore`) is applied to the final text after the formatter, also in raw mode, `rawText` stays as heard, `plugins.dictation.vocabularyEnabled` switches it off, and the history keeps the replaced text as the cleaned text.

## History (Phase 3)

Phase 3 history: `DictationStore` (`dictation.sqlite`, SQLCipher, migration `v1-history`, FTS5 over raw and formatted text), `DictationHistory` (opens through `EncryptedDatabaseOpener`/`MasterKeyStore(service: com.lintelapp.dictation)`, records after the paste, hourly retention 30 days / 500 entries, `VACUUM` at most daily, Clear and Erase Data), the `dictation.history` list mode (`DictationHistorySource`: Return pastes the cleaned text, ⌘Return the raw one, ⌃X deletes after the shell's confirmation (`DictationHistorySource.deleteConfirmation`); filters All/Formatted/Raw). Settings `plugins.dictation.*`; microphone usage text in `Resources/InfoPlist.xcstrings`, entitlement `com.apple.security.device.audio-input`.

## Vocabulary panel (DICT-1.2, `Vocabulary/`)

The Vocabulary section of the pane (between Basics and Advanced; mockup part A, decisions D1 to D13): `VocabularyPanelModel` (`@MainActor @Observable`: rows alphabetical, search from 10 terms, the form as `Editor`, validation after Add or Save, delete confirmation, the file notices), `VocabularyRules` (pure: word keys, conflicts, the 8-word and short-variant rules, the example through the real `TermReplacer`), `VocabularyText` (messages built in code), `VocabularySection` / `VocabularyFormView` (views), `FormTextField` (`NSTextField` for Return, Escape and Backspace in an empty field), `WrappingLayout`, DEBUG-only `VocabularyQA` (`plugins.dictation.qaVocabulary=<state>`, `docs/qa.md`). `VocabularyStore` reports `condition` (`setAside`, `newerVersion`, `unreadable`) and takes an injected writer; loading and saving are unchanged. A short single-word variant (under 4 characters) needs a ticked "use anyway" before Add is active, the one exception to "the button is always active".

## Notes source (Notes workspace spec)

`DictationNoteSource` (`DictationNoteSource.swift`) offers the history to the Notes workspace through `noteSources` as `NoteKind.dictation` notes (layers from `DictationNoteMapping.layers`, the cleaned text with author `agent`; any thrown error from `list`, `exists` or `content` is reported by one `DictationNoteSourceError` and never logged with text). `delete` removes the history entry, Clear History and Erase Data show the kept-copies count and the optional "Also delete kept copies" box like Meetings, and the history list mode's "Open in Lintel" (⌘O) goes through `PluginContext.openNote`.

## Recently deleted (spec `2026-11-24-notes-explorer-main-window`, step 1.3, no UI and no caller yet)

Migration `v2-trash` adds `dictation_entry.deleted_at` (`NULL` = live) with the partial index `dictation_entry_deleted`; `DictationStore+Trash.swift` (`TrashStamp`, `trash`, `trashAll`, `restore`, `restoreBatch`, `trashedEntries`, `purgeTrashed`) and `DictationNoteSource : NoteSourceTrash` (`deletedAt`, `purgeAt` = the earlier of deleted + 30 days and created + `retentionDays`, `wordCount`). `recent`, `search`, `noteEntries`, `noteCount` and the list modes filter `deleted_at IS NULL`; only `exists`, `content` and `delete` see a trashed row, and a trashed entry does not count toward `maximumEntries`. `DictationHistory.applyRetention(purgesTrash:)` purges trashed entries 30 days after `deleted_at` only from the periodic job (first purge after `firstTrashPurgeDelay`, 10 minutes), never on a settings change; retention by age still deletes trashed rows at once. The status "N entries" and Clear History still count and delete trashed rows (Phase 5).

## Search index

`dictation_fts` is rebuilt after deletes ([core-persistence](core-persistence.md), "Search index rebuild"). Every transaction that permanently deletes entries calls `queueSearchCleanup(in:)` first ("Clear History" rebuilds in the same transaction). Moving to Recently deleted and restoring are not deletes. A new delete path needs a case in `DictationSearchIndexTests`.
