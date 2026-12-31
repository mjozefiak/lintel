---
paths:
  - "Package.swift"
  - "Package.resolved"
  - "Packages/GRDBCipher/**"
---

# Package manifest and targets

Read first: `Package.swift`, `Packages/GRDBCipher/`, the Architecture section of the MVP spec.

## Targets

Targets today: `LintelKit`, `LintelCore`, `LintelPersistence`, `LintelUI` (shared views and brand tokens; depends on `LintelKit` and `LintelCore` only, no `defaultIsolation`), `AppsPlugin`, `FilesPlugin`, `ClipboardPlugin`, `LintelSpeech` (depends on no repository target; `LintelSpeechTests` reads `Package.swift` and the sources to keep it so), `LintelProviders` (depends only on `LintelSpeech`; used by `MeetingsPlugin` and `DictationPlugin`, `Package.swift:126`; `DictationPluginTests` uses it for the provider eval), `LintelConnectors` (depends only on `LintelKit`; used by `LintelApp` only), `DictationPlugin`, `MeetingsPlugin` (registered in `PluginRegistry`, on by default since 2026-11-24), `NotesPlugin` (the Notes workspace, spec `2026-11-04-notes-workspace`; registered in `PluginRegistry` in every build since step 7.1; depends on `LintelKit`, `LintelCore`, `LintelUI`, `LintelPersistence`, `LintelSpeech` and the GRDB product since the store step 4.0, no new third-party package), `WindowsPlugin` (registered, off by default), `LintelTestSupport` (test infrastructure in `Tests/LintelTestSupport/`: Foundation, Synchronization, Observation and Testing only, depends on no repository target, and no non-test target may depend on it; `LintelTestSupportTests/PackageGraphTests` reads `Package.swift` to keep it so), `LintelTestWindows` (test windows off every screen in `Tests/LintelTestWindows/`: AppKit and Foundation only, no dependency, only test targets may depend on it, the same tests check that), `LintelApp` (executable, product `Lintel`) and the test targets `LintelKitTests`, `LintelCoreTests`, `LintelUITests`, `LintelPersistenceTests`, `LintelSpeechTests`, `LintelProvidersTests`, `LintelConnectorsTests`, `AppsPluginTests`, `FilesPluginTests`, `ClipboardPluginTests`, `DictationPluginTests`, `MeetingsPluginTests`, `NotesPluginTests`, `WindowsPluginTests`, `LintelTestSupportTests`, `LintelAppTests`.

## Packages

`ClipboardPlugin` also depends on the GRDB product directly for its private SQLCipher database; `MeetingsPlugin` does the same for `meetings.sqlite` and `NotesPlugin` for `notes.sqlite`. GRDB comes from the local wrapper package `Packages/GRDBCipher` (a git submodule pinned to an unmodified GRDB tag, built against SQLCipher; clone with `--recurse-submodules`).

Approved packages: GRDB (in `LintelPersistence`, variant from spike 0.4), KeyboardShortcuts 1.17.0 (in `LintelApp`, pinned exactly; its resource bundle is copied into the app by `scripts/make-app.sh`) and FluidAudio 0.18.4 (in `LintelSpeech` and, for the offline speaker diarizer, `MeetingsPlugin`; pinned exactly, Apache-2.0, with `traits: ["Diarizer"]` so only speech recognition, voice activity detection and diarization are built, ADR 0007), and WhisperKit 1.1.1 (argmax-oss-swift, in `LintelSpeech`, pinned exactly, MIT; the second speech engine with a pinned language, loaded with `download: false` from the `ModelManager` folder that also holds its tokenizer). and llama.cpp (the official `llama` XCFramework, release b11600 pinned by URL and SHA-256, MIT; a dynamic framework that `scripts/make-app.sh` embeds with the arm64 slice only; behind the `LLMRuntime` port in `LintelSpeech`, ADR 0005).

Sparkle 2.10.1 (in `LintelApp` only, pinned exactly, MIT; a prebuilt framework that `scripts/make-app.sh` embeds without its XPC services and signs inside-out: `Autoupdate`, `Updater.app`, then the framework; only `Updates/SparkleUpdateChecker.swift` imports it, ADR 0012).
