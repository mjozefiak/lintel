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

`LintelCore` is pure logic without file or network I/O (`PathText`, the string-only path helpers (`expand`, which standardises through the file system, stays in `FilesPlugin`), `TCCProtectedLocations`: which paths macOS guards with a privacy prompt, classified from a path and a home folder passed in, shared so no target needs `FilesPlugin` for it (DICT-3.0; `LintelCoreTests/NoFileSystemAccessTests` scans the sources for file-system calls, `LintelPersistenceTests/SharedTCCDependencyTests` keeps both targets free of plugins); `TextNormalizer`, `FuzzyMatcher`, `TermReplacer` (the dictation vocabulary's deterministic alias replacement), `Ranker`, `TrashStamp` (the one rule for `deleted_at` stamps and the 30-day retention of Recently deleted, shared by the Meetings, Dictation and Notes stores), `MarkdownBlocks.split` for note blocks, `MarkdownText.cleaned` / `strippingBidiAndControls` for untrusted Markdown) plus `withDeadline`, a clock-driven helper that bounds an `async` call (it spawns two tasks and sleeps on the injected clock); `LintelPersistence` (depends on `LintelKit` and `LintelCore`) is GRDB, `TCCPathResolver` (follows symbolic links component by component and stops before reading inside a protected place; the I/O half of `TCCProtectedLocations`), the per-owner `DatabaseMigrator` factory, `UsageRepository` over `ranking.sqlite`, the atomic-write helper, `FullTextErasure` (takes deleted rows' words out of an FTS5 index; used by the Meetings and Notes stores), and the shared key logic for encrypted plugin stores: `MasterKeyStore(service:)` (Keychain master key, HKDF sub-keys) and `EncryptedDatabaseOpener` (the one reset policy: only `errSecItemNotFound` archives and resets, any other Keychain error leaves every file alone).

## Matching and ranking

Matching tiers: exact > prefix > word start/acronym > substring > fuzzy; frecency never promotes across tiers.

## Persistence and migrations

`DatabaseFactory.openQueue` opens every database (encrypted with a `DatabaseKey` raw key, or plain) with its owner's migrator and mode 0600; `UsageRepository` owns `ranking.sqlite` (migration `v1-usage`). Two separate databases: `ranking.sqlite` (plain, at the Application Support root, owned by `LintelApp` and shared through `UsageRecorder`) and `clipboard.sqlite` (SQLCipher, in `Plugins/clipboard/`, private to `ClipboardPlugin`, with its own migrator). SQLCipher variant chosen in spike 0.4: GRDB 7.11.1 with SQLCipher.swift 4.20.0 (`docs/decisions/0001-sqlite.md`).
