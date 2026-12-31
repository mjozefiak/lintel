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

## The history switched off

**History switched off** (`plugins.dictation.historyEnabled` false, owner decision 2026-12-24): nothing new is recorded, listed or offered to Notes (`storeBox` is `nil`, and `noteSources` is empty, so Notes has no dictation source instead of one that fails; `noteSources` reads `historyModel.isEnabled`, which `AppCoordinator.observeNoteSources` observes to tell Notes; `noteHistoryIsOff` is `true` then, so Notes says the history is off rather than dictation), but the entries already there still expire and "Clear History…" works; "Keep for" stays on in the pane, "At most" too except for a history switched off through the question. `DictationHistory.keptStore` is that handle, opened only when the database file exists and its key is read under the current service: with no file the Keychain is not asked, and a missing or unreadable key (or one only under the pre-rename name) leaves every file as it is (no new database or key, no reset or archive). Switching off with entries asks first (`TurnOffHistorySheet`; "Keep", "Delete", "Cancel"; the switch stays on until answered) and records `plugins.dictation.historyOffExplained`; such a history keeps to the age and the purge of Recently deleted only, without the limit on the number. Kept Notes copies are not touched by either answer. Because Notes cannot ask a switched-off history which entries are gone, "Also delete kept copies" after a Clear passes `ownerErased`. `HistorySwitchedOffTests`, `DictationSwitchedOffHistoryTests`.

**Who was told.** The background passes delete nothing (entries by age or limit, Recently deleted, set-aside unreadable databases) until the seven days below are `over`; `historyOffExplained` lifts that only while no date was given (`waiting`): a date the line gave (`counting`) stays, whatever is answered at the switch afterwards. `DictationHistory.expiresUntoldEntriesWhileOff` (a switched-off history nobody told) is `false` and stays so. "Clear History" and Erase Data delete as usual. A stored `over` that says `settled` (below) counts as told. A history that could not be read when it was switched off, so that nothing was asked, is set back to `waiting`. `DictationHistoryUpdateTests`.

**Seven days before the first deletion** (`DictationHistoryHold`, `plugins.dictation.expiryHold`): for a history that was already off at the first start with the rule above and holds any entry, also only in Recently deleted or still within the term (`waiting`; the line comes once something would go within seven days). `applyRetention` deletes nothing until the hold is `over` (age, limit, Recently deleted), also with the history switched on again meanwhile; "Clear History…" and "Erase Data" end it. The days run from the first time the panel reads `searchStatus` (`showExpiryNotice()`), in counted time (at most a day per reading, so a clock set forward cannot end them), not from the update; switching the history on keeps the date (before any showing: seven days from the switch, only while it stays on; when nothing would go within them, the usual rules at once). For a history switched off without the question, until the line was shown, every switch off (also at a later start) takes it back to `waiting`, whatever the days did while it was on: the trace is `settled` in the stored value (`isSettled`), and a value without it means not shown. After the question the days are not restarted. The line (`DictationHistoryNotice`, a `SearchStatus`: a number and a date, never an entry) is there at every opening until a button, and its count and date are computed from the settings in force (`dueCount`). A new path that deletes by itself must ask the hold. `DictationHistoryHoldTests`, DEBUG `DictationHistoryQA`.

## Vocabulary panel (DICT-1.2, `Vocabulary/`)

The Vocabulary section of the pane (between Basics and Advanced; mockup part A, decisions D1 to D13): `VocabularyPanelModel` (`@MainActor @Observable`: rows alphabetical, search from 10 terms, the form as `Editor`, validation after Add or Save, delete confirmation, the file notices), `VocabularyRules` (pure: word keys, conflicts, the 8-word and short-variant rules, the example through the real `TermReplacer`), `VocabularyText` (messages built in code), `VocabularySection` / `VocabularyFormView` (views), `FormTextField` (`NSTextField` for Return, Escape and Backspace in an empty field), `WrappingLayout`, DEBUG-only `VocabularyQA` (`plugins.dictation.qaVocabulary=<state>`, `docs/qa.md`). `VocabularyStore` reports `condition` (`setAside`, `newerVersion`, `unreadable`) and takes an injected writer; loading and saving are unchanged. A short single-word variant (under 4 characters) needs a ticked "use anyway" before Add is active, the one exception to "the button is always active".

## Notes source (Notes workspace spec)

`DictationNoteSource` (`DictationNoteSource.swift`) offers the history to the Notes workspace through `noteSources` as `NoteKind.dictation` notes (layers from `DictationNoteMapping.layers`, the cleaned text with author `agent`; any thrown error from `list`, `exists` or `content` is reported by one `DictationNoteSourceError` and never logged with text). `delete` removes the history entry, Clear History and Erase Data show the kept-copies count and the optional "Also delete kept copies" box like Meetings, and the history list mode's "Open in Lintel" (⌘O) goes through `PluginContext.openNote`.

## Recently deleted (spec `2026-11-24-notes-explorer-main-window`, step 1.3, no UI and no caller yet)

Migration `v2-trash` adds `dictation_entry.deleted_at` (`NULL` = live) with the partial index `dictation_entry_deleted`; `DictationStore+Trash.swift` (`TrashStamp`, `trash`, `trashAll`, `restore`, `restoreBatch`, `trashedEntries`, `purgeTrashed`) and `DictationNoteSource : NoteSourceTrash` (`deletedAt`, `purgeAt` = the earlier of deleted + 30 days and created + `retentionDays`, `wordCount`). `recent`, `search`, `noteEntries`, `noteCount` and the list modes filter `deleted_at IS NULL`; only `exists`, `content` and `delete` see a trashed row, and a trashed entry does not count toward `maximumEntries`. `DictationHistory.applyRetention(purgesTrash:)` purges trashed entries 30 days after `deleted_at` only from the periodic job (first purge after `firstTrashPurgeDelay`, 10 minutes), never on a settings change; retention by age still deletes trashed rows at once. The status "N entries" and Clear History still count and delete trashed rows (Phase 5).

## Numbers of Start (spec `2026-12-23-start-screen`, behind the release flag `start`)

`DictationNumbers` (`Activity/`) exists only with `start` in `PluginContext.releasedFeatures`: without it no `activity.sqlite`, no row in Settings, no `activitySource`. `activate()` opens it right after the history with no `await` between, and one `count` in the `recordHistory` closure runs before `history.record`, so the history's own switch does not decide. Whether a dictation counts is `DictationSettings.countsNow`: one key, `countsWords`, on by default and the same with the history on and off (owner decision 130 A). The setting decides, not whether the database opened. `fillsNumbersFromHistory` is off: no history entry is read for the numbers. `DictationActivityStore` is plain SQLite and holds numbers only. Writes run one after another; `deactivate()` waits for them and closes the file, `eraseData()` does that first; a failed write is logged without content and stops nothing. "Clear History" keeps the numbers; "Clear Numbers…" (`DictationNumbersRows.swift`) deletes the days, keeps `activity_meta` and never creates the file.

## Search index

`dictation_fts` is rebuilt after deletes ([core-persistence](core-persistence.md), "Search index rebuild"). Every transaction that permanently deletes entries calls `queueSearchCleanup(in:)` first ("Clear History" rebuilds in the same transaction). Moving to Recently deleted and restoring are not deletes. A new delete path needs a case in `DictationSearchIndexTests`.
