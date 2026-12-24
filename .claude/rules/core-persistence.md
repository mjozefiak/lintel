---
paths:
  - "Sources/LintelCore/**"
  - "Tests/LintelCoreTests/**"
  - "Sources/LintelPersistence/**"
  - "Tests/LintelPersistenceTests/**"
---

# Core and persistence (`LintelCore`, `LintelPersistence`)

Read first: `Sources/LintelCore/` (`TextNormalizer`, `FuzzyMatcher`, `Ranker`), `Tests/LintelCoreTests/`; `Sources/LintelPersistence/`, `BACKWARD_COMPATIBILITY.md`, `docs/decisions/0001-sqlite.md`.

## The two targets

`LintelCore` is pure logic without file or network I/O (`PathText`, the string-only path helpers (`expand`, which standardises through the file system, stays in `FilesPlugin`), `TCCProtectedLocations`: which paths macOS guards with a privacy prompt, classified from a path and a home folder passed in, shared so no target needs `FilesPlugin` for it (DICT-3.0; `LintelCoreTests/NoFileSystemAccessTests` scans the sources for file-system calls, `LintelPersistenceTests/SharedTCCDependencyTests` keeps both targets free of plugins); `TextNormalizer`, `FuzzyMatcher`, `TermReplacer` (the dictation vocabulary's deterministic alias replacement), `Ranker`, `TrashStamp` (the one rule for `deleted_at` stamps and the 30-day retention of Recently deleted, shared by the Meetings, Dictation and Notes stores), `MarkdownBlocks.split` for note blocks, `MarkdownText.cleaned` / `strippingBidiAndControls` for untrusted Markdown) plus `withDeadline`, a clock-driven helper that bounds an `async` call (it spawns two tasks and sleeps on the injected clock); `LintelPersistence` (depends on `LintelKit` and `LintelCore`) is GRDB, `TCCPathResolver` (follows symbolic links component by component and stops before reading inside a protected place; the I/O half of `TCCProtectedLocations`), the per-owner `DatabaseMigrator` factory, `UsageRepository` over `ranking.sqlite`, the atomic-write helper, `FullTextErasure` with `DeferredRebuild` and `RebuildGate` (take deleted rows' words out of an FTS5 index; used by the Meetings, Notes, Clipboard and Dictation stores, see "Search index rebuild" below), and the shared key logic for encrypted plugin stores: `MasterKeyStore(service:)` (Keychain master key, HKDF sub-keys) and `EncryptedDatabaseOpener` (the one reset policy: only `errSecItemNotFound` archives and resets, any other Keychain error leaves every file alone).

## Matching and ranking

Matching tiers: exact > prefix > word start/acronym > substring > fuzzy; frecency never promotes across tiers.

## Persistence and migrations

`DatabaseFactory.openQueue` opens every database (encrypted with a `DatabaseKey` raw key, or plain) with its owner's migrator and mode 0600; `UsageRepository` owns `ranking.sqlite` (migration `v1-usage`). Two separate databases: `ranking.sqlite` (plain, at the Application Support root, owned by `LintelApp` and shared through `UsageRecorder`) and `clipboard.sqlite` (SQLCipher, in `Plugins/clipboard/`, private to `ClipboardPlugin`, with its own migrator). SQLCipher variant chosen in spike 0.4: GRDB 7.11.1 with SQLCipher.swift 4.20.0 (`docs/decisions/0001-sqlite.md`). A statement that reaches a closed `DatabaseQueue` crashes the process, so a store's closed check and its access must not be separable by `close()`: the stores run both on one serial queue, together with the close (`…StoreCloseTests`); not a lock, which would let a run of background accesses keep the main thread waiting. GRDB's `async` write answers a closed queue with an error, so `markProcessing` holds no lock.

## Search index rebuild (`FullTextErasure.swift`)

- A permanent delete is followed by a `rebuild` of the index (`optimize` and FTS5's `secure-delete` alone are not enough). The "waiting" mark is written in the same transaction as the delete (`DeferredRebuild.queue(in:)`), and only the rebuild's transaction clears it. **A new delete path calls the store's `queueSearchCleanup(in:)` first** and gets a case in that store's search index tests, with the crash-after-delete check.
- The first rebuild leaves an `AFTER DELETE` trigger on each table an index takes its rows from (named in the store's `FullTextErasure(indexes:)`), so a delete by an older build clears the mark too. **A migration that recreates such a table also deletes the `lintel-rebuilt` row**, or the trigger is gone while the index stays marked clean.
- `DeferredRebuild` runs it off the caller's thread: after 30 s without a read or write (`touch()` is in every store's `access`), at most an hour after it was asked for, after an open that found one due right after the first read; never while `RebuildGate` is busy (`LintelPlugin.busyReason`, wired in `LintelMain`) or after it was closed at quit. An open never rebuilds itself. The gate knows only its own process: a second copy of the app waits for the rebuild (`DatabaseFactory.busyTimeout`) instead of failing its write.
- Secure-delete is kept on only for indexes whose text is edited (meetings, notes); for clipboard and dictation it would make every update of a long entry far slower.
- Tests hold the rebuild with a busy gate and run it with `finishSearchCleanup()`; timing is tested with `TestClock` in `DeferredRebuildTests`.

