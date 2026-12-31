// swift-tools-version: 6.2
import PackageDescription

// Dependency graph (one way only, see AGENTS.md):
//   LintelApp -> plugins (AppsPlugin, FilesPlugin, ClipboardPlugin, DictationPlugin, MeetingsPlugin, WindowsPlugin, NotesPlugin) -> LintelUI / LintelPersistence / LintelCore -> LintelKit
//   LintelUI holds the shared views and brand tokens (SwiftUI and AppKit, no I/O) and imports only LintelKit and
//   LintelCore (docs/decisions/0008-main-window-and-notes-library.md, decision 8)
//   VoiceNotesPlugin -> LintelAudio (the encrypted audio file), LintelNotes (pure text rules) and LintelSpeech
//   plugins that use speech (DictationPlugin, MeetingsPlugin) -> LintelSpeech, which depends on no repository target
//   (docs/decisions/0006-shared-speech-layer.md)
//   LintelApp -> LintelConnectors (the apps post-meeting actions go to) -> LintelKit; no plugin depends on it
// Only LintelApp is MainActor by default; every other target stays nonisolated and declares
// isolation explicitly.
let package = Package(
    name: "Lintel",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Lintel", targets: ["LintelApp"])
    ],
    dependencies: [
        // GRDB built against SQLCipher (spike 0.4, docs/decisions/0001-sqlite.md).
        .package(path: "Packages/GRDBCipher"),
        // Global shortcuts and the shortcut recorder (MIT), used by LintelApp only.
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", exact: "1.17.0"),
        // Local speech to text (Parakeet), voice activity detection and offline speaker diarization through
        // Core ML (Apache-2.0), used by LintelSpeech and, for diarization, by MeetingsPlugin. 0.x: its API stays
        // behind the SpeechEngine and Diarizer ports (ADR 0003, ADR 0007). `traits: ["Diarizer"]` leaves out text
        // to speech and the bundled Rust text engine (the trait is opt-out upstream, which is why Lintel names it).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4", traits: ["Diarizer"]),
        // Whisper large-v3-turbo through Core ML (MIT), the second speech engine with a pinned language
        // (ADR 0003), used by LintelSpeech only.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        // In-app updates (MIT), used by LintelApp only, behind the `UpdateChecking` port
        // (docs/decisions/0012-distribution-and-updates.md). A prebuilt XCFramework: `scripts/make-app.sh`
        // embeds Sparkle.framework and signs its nested code inside-out.
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.1"),
    ],
    targets: [
        // llama.cpp (MIT) as the project's own prebuilt XCFramework, pinned to a release and its checksum
        // (ADR 0005). Used by LintelSpeech only, behind the `LLMRuntime` port.
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b11600/llama-b11600-xcframework.zip",
            checksum: "a44f73ae282a7dc38c73107dd646d22d2463a442c7d2a36d8c9c373764759e68"
        ),
        .target(name: "LintelKit"),
        .target(
            name: "LintelCore",
            dependencies: ["LintelKit"]
        ),
        .target(
            name: "LintelUI",
            // Shared views and brand tokens for LintelApp and the plugins' settings panes (ADR 0008, decision 8).
            // Never a plugin or LintelApp (`DependencyRuleTests` checks that).
            dependencies: ["LintelKit", "LintelCore"]
        ),
        .target(
            name: "LintelPersistence",
            dependencies: [
                "LintelKit",
                "LintelCore",
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .target(
            name: "LintelAudio",
            // Shared encrypted audio spool format, writer, reader and storage (LIN-139 phase 1). Depends on
            // LintelKit and LintelPersistence (for MasterKeys) only; never on a plugin or LintelApp.
            dependencies: ["LintelKit", "LintelPersistence"]
        ),
        .target(
            name: "LintelNotes",
            // Sentences and paragraphs of a voice note, later its templates, checks and merge (LIN-139). Pure: no I/O.
            dependencies: ["LintelKit", "LintelCore"]
        ),
        .target(
            name: "AppsPlugin",
            // LintelPersistence only for AtomicFile (activity.json, app suggestions spec); no GRDB.
            dependencies: ["LintelKit", "LintelCore", "LintelPersistence", "LintelUI"]
        ),
        .target(
            name: "FilesPlugin",
            dependencies: ["LintelKit", "LintelCore", "LintelPersistence", "LintelUI"]
        ),
        .target(
            name: "ClipboardPlugin",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelUI",
                // The plugin owns clipboard.sqlite and its migrator (spec: Migracje), so it uses GRDB
                // directly: the same SQLCipher build LintelPersistence uses (ADR 0001).
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .target(
            name: "LintelSpeech",
            // The shared speech layer (ADR 0006): audio capture, speech to text, voice activity detection, model
            // downloads, the built-in language model and the loopback-only HTTP client. Depends on nothing from this
            // repository (`LintelSpeechTests` checks that), so every plugin may use it.
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                "llama",
            ]
        ),
        .target(
            name: "LintelProviders",
            // External AI providers (spec 2026-11-10-external-ai-providers, ADR 0011): runs the provider's CLI as a
            // child process behind a consent check. Depends only on LintelSpeech (the value types ChatMessage and
            // GenerationResult), on no plugin and not on LintelApp (`LintelProvidersTests` checks that). Only
            // `MeetingsPlugin` (the notes provider) and `DictationPlugin` (the cleanup provider, spec
            // 2026-11-25-dictation-cleanup-levels Phase 5) call it, each behind its own setting that is off by default.
            dependencies: ["LintelSpeech"]
        ),
        .target(
            name: "LintelConnectors",
            // The apps a post-meeting action goes to (spec 2026-12-09-post-meeting-actions, "Connector model"). Only
            // `LintelApp` uses it, behind the port `ActionConnectors`: no plugin ever sees a connector, an address of a
            // server or a token (`LintelConnectorsTests` checks that).
            dependencies: ["LintelKit"]
        ),
        .target(
            name: "DictationPlugin",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelSpeech",
                "LintelUI",
                // The cleanup provider (spec 2026-11-25-dictation-cleanup-levels, Phase 5): `ProviderFormatter` runs the
                // provider CLI only through `ProviderRunner`, which asks the plugin's authorization before every start.
                "LintelProviders",
                // The plugin owns dictation.sqlite and its migrator, like ClipboardPlugin owns clipboard.sqlite.
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .target(
            name: "MeetingsPlugin",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelAudio",
                "LintelSpeech",
                "LintelUI",
                // The notes provider (spec 2026-11-10-external-ai-providers): `ProviderNotesGenerator` runs the
                // provider CLI only through `ProviderRunner`, which asks the plugin's authorization before every start.
                "LintelProviders",
                // `FluidDiarizer` uses the offline diarizer directly (spec: Dependencies); models load only from
                // the folder `ModelManager` owns.
                .product(name: "FluidAudio", package: "FluidAudio"),
                // The plugin owns meetings.sqlite and its migrator, like ClipboardPlugin owns clipboard.sqlite.
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .target(
            name: "VoiceNotesPlugin",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelAudio",
                "LintelNotes",
                "LintelSpeech",
                "LintelUI",
                // The plugin owns voicenotes.sqlite and its migrator, like MeetingsPlugin owns meetings.sqlite.
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .target(
            name: "WindowsPlugin",
            // LintelPersistence for AtomicFile (state.json, layouts); no GRDB, no speech. Registered in
            // PluginRegistry in step 1.12 (off by default).
            dependencies: ["LintelKit", "LintelCore", "LintelPersistence", "LintelUI"]
        ),
        .target(
            name: "NotesPlugin",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelSpeech",
                "LintelUI",
                // The plugin owns notes.sqlite and its migrator, like MeetingsPlugin owns meetings.sqlite
                // (spec 2026-11-04-notes-workspace, 4.0).
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .executableTarget(
            name: "LintelApp",
            dependencies: [
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelUI",
                // The Models pane lists and removes models through `ModelManagers.shared` (spec A, R-A5).
                "LintelSpeech",
                // Behind `ConnectorHub`, the shell's `ActionConnectors`.
                "LintelConnectors",
                "AppsPlugin",
                "FilesPlugin",
                "ClipboardPlugin",
                "DictationPlugin",
                "MeetingsPlugin",
                "WindowsPlugin",
                "NotesPlugin",
                // In `PluginRegistry` only while the release flag is on (`VoiceNotesFlag`).
                "VoiceNotesPlugin",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // Shared fakes and waiting helpers for tests (clocks, latches, bounded waits). It imports Foundation,
        // Synchronization, Observation and Testing only, depends on no repository target, and no non-test target
        // may depend on it (`LintelTestSupportTests/PackageGraphTests`).
        .target(
            name: "LintelTestSupport",
            path: "Tests/LintelTestSupport"
        ),
        .testTarget(
            name: "LintelTestSupportTests",
            dependencies: ["LintelTestSupport"]
        ),
        // Windows for tests: never on a screen, never taking the keyboard from another app. It imports AppKit, which
        // is why it stands apart from `LintelTestSupport`. Only test targets may depend on it
        // (`LintelTestSupportTests/PackageGraphTests`).
        .target(
            name: "LintelTestWindows",
            path: "Tests/LintelTestWindows"
        ),
        .testTarget(
            name: "LintelKitTests",
            dependencies: ["LintelKit"]
        ),
        .testTarget(
            name: "LintelUITests",
            dependencies: ["LintelUI", "LintelTestSupport", "LintelTestWindows"]
        ),
        .testTarget(
            name: "LintelCoreTests",
            dependencies: ["LintelCore", "LintelKit"]
        ),
        .testTarget(
            name: "AppsPluginTests",
            dependencies: ["AppsPlugin", "LintelKit", "LintelCore", "LintelPersistence", "LintelTestSupport"]
        ),
        .testTarget(
            name: "FilesPluginTests",
            dependencies: ["FilesPlugin", "LintelKit", "LintelCore", "LintelPersistence", "LintelTestSupport"]
        ),
        .testTarget(
            name: "ClipboardPluginTests",
            dependencies: [
                "ClipboardPlugin",
                "LintelKit",
                "LintelCore",
                "LintelPersistence",
                "LintelTestSupport",
                .product(name: "GRDB", package: "GRDBCipher"),
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "DictationPluginTests",
            dependencies: [
                "DictationPlugin", "LintelSpeech", "LintelKit", "LintelCore", "LintelPersistence", "LintelTestSupport",
                // The provider measurement of the cleanup levels (spec 2026-11-25, Phase 4) runs chunks through
                // `ProviderRunner`; the plugin's own target depends on `LintelProviders` too (the provider source,
                // Phase 5). A fake `ProviderSystem` serves `ProviderFormatter` (a test builds its runner over it).
                "LintelProviders",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "GRDB", package: "GRDBCipher"),
                "LintelTestWindows",
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "MeetingsPluginTests",
            dependencies: [
                "MeetingsPlugin", "LintelAudio", "LintelSpeech", "LintelKit", "LintelPersistence", "LintelTestSupport",
                "LintelProviders",
                // The design gallery (spec 2026-11-23-swiftui-design-gallery): `GalleryRenderer` and the golden
                // comparison draw the plugin's scenes. DEBUG only; the tests do not run without it.
                "LintelUI",
                .product(name: "GRDB", package: "GRDBCipher"),
                "LintelTestWindows",
            ],
            // `Gallery/Goldens` holds the golden PNGs of the gallery pilot (about 15 MB): excluded, so SwiftPM neither
            // reports them as unhandled files nor copies them into the test bundle. The tests read the source tree.
            exclude: ["Gallery/Goldens"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "WindowsPluginTests",
            dependencies: ["WindowsPlugin", "LintelKit", "LintelPersistence", "LintelTestWindows"]
        ),
        .testTarget(
            name: "NotesPluginTests",
            // VoiceNotesPlugin (and LintelNotes, its words) only for the tests that put the real source under the real
            // Notes code.
            dependencies: [
                "NotesPlugin", "LintelKit", "LintelCore", "LintelPersistence", "LintelSpeech", "LintelUI",
                "LintelTestSupport", "VoiceNotesPlugin", "LintelNotes", .product(name: "GRDB", package: "GRDBCipher"),
                "LintelTestWindows",
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "LintelSpeechTests",
            dependencies: [
                "LintelSpeech", "LintelTestSupport",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "LintelProvidersTests",
            dependencies: ["LintelProviders", "LintelSpeech", "LintelTestSupport"]
        ),
        .testTarget(
            name: "LintelConnectorsTests",
            dependencies: ["LintelConnectors", "LintelKit", "LintelTestSupport"],
            // Read from the source tree.
            exclude: ["Golden"]
        ),
        .testTarget(
            name: "LintelPersistenceTests",
            dependencies: [
                "LintelPersistence",
                "LintelTestSupport",
                "LintelKit",
                "LintelCore",
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .testTarget(
            name: "LintelAudioTests",
            dependencies: [
                "LintelAudio",
                "LintelKit",
                "LintelPersistence",
                "LintelTestSupport",
            ]
        ),
        .testTarget(
            name: "LintelNotesTests",
            dependencies: ["LintelNotes"]
        ),
        .testTarget(
            name: "VoiceNotesPluginTests",
            dependencies: [
                "VoiceNotesPlugin", "LintelNotes", "LintelAudio", "LintelKit", "LintelPersistence", "LintelTestSupport",
                "LintelSpeech",
                .product(name: "GRDB", package: "GRDBCipher"),
            ]
        ),
        .testTarget(
            name: "LintelAppTests",
            dependencies: [
                "LintelApp", "LintelKit", "LintelUI", "LintelSpeech", "LintelProviders", "LintelConnectors",
                "LintelTestSupport", "LintelTestWindows",
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ],
    swiftLanguageModes: [.v6]
)
