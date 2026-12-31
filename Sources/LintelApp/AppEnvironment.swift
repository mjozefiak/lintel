import AppKit
import Foundation
import LintelCore
import LintelKit
import LintelPersistence
import SwiftUI
import os

/// Where the app keeps its data and which port implementations plugins get. `live()` is the normal
/// app; QA mode (DEBUG builds only) swaps every piece that could touch the user's real data.
struct AppEnvironment {
    /// `~/Library/Application Support/Lintel` (0700), or a temporary root in QA mode.
    let dataRoot: URL
    /// `~/Library/Caches/Lintel`, or `Caches/` under the data root in QA mode. Rebuildable.
    let cachesRoot: URL
    /// Settings (`app.*`, `plugins.<id>.*`): `UserDefaults.standard` normally, in memory in QA mode.
    let settings: any SettingsStore
    let keychain: any KeychainClient
    let pasteboardName: NSPasteboard.Name?
    let usage: any UsageRecorder
    /// False in QA mode, so a QA run never takes the user's global shortcuts.
    let registersGlobalHotkeys: Bool
    /// QA mode only: the pasteboard access behaviour plugins see (`--qa-pasteboard-access`).
    var pasteboardAccess: PasteboardAccess?
    /// QA mode only: the Accessibility status plugins see (`--qa-accessibility`), instead of the system's.
    var accessibility: PermissionStatus?
    /// QA mode only: the Full Disk Access status plugins see (`--qa-full-disk-access`, default denied), so
    /// a QA run never probes a protected folder.
    var fullDiskAccess: PermissionStatus?
    /// False in QA mode: a paste is logged instead of posting a real Command-V to the tester's apps.
    var postsKeystrokes = true
    /// The client plugins read and move other apps' windows through (`PluginContext.windows`). The real
    /// Accessibility client in the app (`live()`); the default (no windows, unsupported) everywhere else, so tests
    /// and QA mode never touch the tester's windows.
    var windowClient: any WindowClient = NoWindowClient()
    /// The apps post-meeting actions go to (`PluginContext.connectors`). The user's mail app and calendar only in the
    /// app (`live()`); nothing connected everywhere else, and fakes in QA mode.
    var connectors: any ActionConnectors = NoConnectors()
    #if DEBUG
    /// QA mode only (`--qa-command-file`): where the QA command route reads its commands.
    var qaCommandFile: URL?
    var qaReplaysCommands = false
    #endif
    /// What the plugins of this app instance share (`PluginContext.services`).
    let services = AppPluginServices()
    /// Shared by every plugin's pasteboard client, so that Dictation knows what Notes or Meetings copied as Lintel's own.
    let lastPasteboardWrite = LastPasteboardWrite()
    /// Wakes every plugin's `speechLanguages.changes` stream after an update, so all contexts share one setting.
    let speechLanguageChanges = SpeechLanguageChangeHub()

    /// The shared language setting every plugin context gets (`PluginContext.speechLanguages`).
    var speechLanguages: HostSpeechLanguageSettings {
        HostSpeechLanguageSettings(store: settings, hub: speechLanguageChanges)
    }

    /// `Plugins/<id>/` under the data root.
    func storageDirectory(for id: PluginID) -> URL {
        dataRoot
            .appending(path: "Plugins", directoryHint: .isDirectory)
            .appending(path: id.rawValue, directoryHint: .isDirectory)
    }

    /// `Models/` under the data root: downloaded speech and language models shared by all plugins.
    var modelsDirectory: URL {
        dataRoot.appending(path: "Models", directoryHint: .isDirectory)
    }

    /// Creates `Models/` (0700) and moves the models of the previous layout into it. Runs at launch before any
    /// plugin activates, whether or not the plugin that owns the models is enabled.
    func prepareModelsDirectory(fileManager: FileManager = .default) {
        do {
            try Self.createPrivateDirectory(modelsDirectory, fileManager: fileManager)
        } catch {
            Logger(subsystem: "com.lintelapp", category: "app")
                .error("Cannot create Models: \(String(describing: error), privacy: .public)")
        }
        ModelsMigration(dataRoot: dataRoot, fileManager: fileManager).run()
    }

    /// `Plugins/<id>/` under the caches root.
    func cachesDirectory(for id: PluginID) -> URL {
        cachesRoot
            .appending(path: "Plugins", directoryHint: .isDirectory)
            .appending(path: id.rawValue, directoryHint: .isDirectory)
    }

    /// The permission states plugins and Settings → Permissions read (preflight only, never a prompt). In QA
    /// mode the overrides replace the system's answers.
    var permissionsReader: SystemPermissionsReader {
        SystemPermissionsReader(
            pasteboardName: pasteboardName,
            accessibilityOverride: accessibility,
            fullDiskAccessOverride: fullDiskAccess,
            pasteboardAccessOverride: pasteboardAccess
        )
    }

    /// - Parameters:
    ///   - resultsChanged: called by the plugin when its results change (see `PluginContext`).
    ///   - makeShortcutRecorder: the shell's recorder for one of the plugin's commands.
    ///   - claimEscapeKey: the shell's temporary Escape claim.
    ///   - openSettings: opens the plugin's own Settings pane.
    ///   - openModels: opens the Models pane, or the pane that shows the model (`MainWindowRouter`).
    ///   - availableCommands: the commands of the active plugins and the shell for the Notes palette.
    ///   - noteSources: the active plugins' note sources (`NoteSourcesRelay`).
    ///   - noteSourcesChanged: yields when a plugin was switched on or off, started or failed.
    ///   - noteSourcesState: whether the plugins behind `noteSources` run (`NoteSourcesRelay`).
    ///   - openNote: asks the main window's sections to show a note.
    ///   - keptNoteCopies, deleteKeptNoteCopies: what Notes keeps of a plugin's recordings and its removal
    ///     (`NoteSourcesRelay`, answered by the plugin that implements `keptNoteCopyCount`).
    ///   - liveRecorder: the first active plugin's live recording (`NoteSourcesRelay`).
    ///   - voiceRecorder: the first active plugin's voice recording (`NoteSourcesRelay`).
    ///   - actionSources: the active plugins' action sources (`NoteSourcesRelay`).
    ///   - setMenuBarAttention: the dot on the menu bar item (`StatusItemController.setActionsBadge`).
    ///   - openRoute: asks the main window's sections to handle a route, on the path of `openNote`.
    ///   - showLiveRecording: puts a closed main window on screen at the running recording (`NoteSourcesRelay`).
    ///   - activitySources: the active plugins' activity sources (`NoteSourcesRelay`).
    ///   - makeConnectedApps: the shell's "Connected apps" card of a Settings pane (`ConnectedAppsCard`).
    ///   - keptNoteCopiesAreUnreadable: whether Notes cannot look into its library now (`NoteSourcesRelay`).
    ///   - noteHistoryOffOwners: the active plugins whose history is off (`NoteSourcesRelay`).
    func makeContext(
        for manifest: PluginManifest,
        resultsChanged: @escaping @Sendable () -> Void = {},
        makeShortcutRecorder: @escaping @MainActor @Sendable (String) -> AnyView = { _ in AnyView(EmptyView()) },
        claimEscapeKey:
            @escaping @MainActor @Sendable (_ onEscape: @escaping @MainActor @Sendable () -> Void) ->
            EscapeKeyClaim = { _ in .inactive },
        openSettings: @escaping @MainActor @Sendable () -> Void = {},
        openModels: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
        setCommandShortcut: @escaping @MainActor @Sendable (String, KeyShortcut?) -> Void = { _, _ in },
        commandShortcut: @escaping @MainActor @Sendable (String) -> KeyShortcut? = { _ in nil },
        availableCommands: @escaping @MainActor @Sendable () -> [CommandInfo] = { [] },
        noteSources: @escaping @MainActor @Sendable () -> [any NoteSource] = { [] },
        noteSourcesChanged: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        noteSourcesState: @escaping @MainActor @Sendable () -> NoteSourcesState = { .complete },
        openNote: @escaping @MainActor @Sendable (NoteKey) -> Bool = { _ in false },
        keptNoteCopies: @escaping @MainActor @Sendable (PluginID) async -> Int = { _ in 0 },
        deleteKeptNoteCopies: @escaping @MainActor @Sendable (PluginID, Bool) async -> Bool = { _, _ in true },
        liveRecorder: @escaping @MainActor @Sendable () -> (any LiveRecorder)? = { nil },
        actionSources: @escaping @MainActor @Sendable () -> [any ActionSource] = { [] },
        setMenuBarAttention: @escaping @MainActor @Sendable (MenuBarAttention) -> Void = { _ in },
        openRoute: @escaping @MainActor @Sendable (WorkspaceRoute) -> Bool = { _ in false },
        voiceRecorder: @escaping @MainActor @Sendable () -> (any VoiceRecording)? = { nil },
        showLiveRecording: @escaping @MainActor @Sendable () -> Bool = { false },
        activitySources: @escaping @MainActor @Sendable () -> [any ActivitySource] = { [] },
        makeConnectedApps: @escaping @MainActor @Sendable (Bool) -> AnyView? = { _ in nil },
        keptNoteCopiesAreUnreadable: @escaping @MainActor @Sendable (PluginID) async -> Bool = { _ in false },
        noteHistoryOffOwners: @escaping @MainActor @Sendable () -> Set<PluginID> = { [] }
    ) -> PluginContext {
        PluginContext(
            storageDirectory: storageDirectory(for: manifest.id),
            settings: PluginSettings(pluginID: manifest.id, store: settings),
            usage: usage,
            logger: Logger(subsystem: "com.lintelapp", category: manifest.id.rawValue),
            keychain: keychain,
            pasteboard: SystemPasteboardClient(
                name: pasteboardName, accessOverride: pasteboardAccess, lastWrite: lastPasteboardWrite),
            events: postsKeystrokes ? SystemEventPoster() : LoggingEventPoster(),
            workspace: SystemWorkspaceClient(),
            permissions: permissionsReader,
            clock: ContinuousClock(),
            cachesDirectory: cachesDirectory(for: manifest.id),
            resultsChanged: resultsChanged,
            makeShortcutRecorder: makeShortcutRecorder,
            claimEscapeKey: claimEscapeKey,
            openSettings: openSettings,
            modelsDirectory: modelsDirectory,
            availableCommands: availableCommands,
            openModels: openModels,
            windows: windowClient,
            setCommandShortcut: setCommandShortcut,
            commandShortcut: commandShortcut,
            services: services,
            pluginID: manifest.id,
            noteSources: noteSources,
            noteSourcesChanged: noteSourcesChanged,
            noteSourcesState: noteSourcesState,
            openNote: openNote,
            keptNoteCopies: keptNoteCopies,
            deleteKeptNoteCopies: deleteKeptNoteCopies,
            liveRecorder: liveRecorder,
            speechLanguages: speechLanguages,
            actionSources: actionSources,
            connectors: connectors,
            setMenuBarAttention: setMenuBarAttention,
            releasedFeatures: VoiceNotesFlag.releasedFeatures().union(StartScreenFlag.releasedFeatures())
                .union(MeetingActionsFlag.releasedFeatures()),
            activitySources: activitySources,
            openRoute: openRoute,
            voiceRecorder: voiceRecorder,
            showLiveRecording: showLiveRecording,
            makeConnectedApps: makeConnectedApps,
            keptNoteCopiesAreUnreadable: keptNoteCopiesAreUnreadable,
            noteHistoryOffOwners: noteHistoryOffOwners
        )
    }

    static func live(fileManager: FileManager = .default) throws -> AppEnvironment {
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let caches = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        // Before anything creates the new folders: moves what the app kept under its previous name. It runs
        // before `prepareModelsDirectory`, which then moves the dictation models inside the new folder.
        LegacyDataMigration(fileManager: fileManager).run(supportDirectory: support, cachesDirectory: caches)
        let root = support.appending(path: "Lintel", directoryHint: .isDirectory)
        try createPrivateDirectory(root, fileManager: fileManager)
        let settings = UserDefaultsSettingsStore()
        pinPreviousPluginDefaults(dataRoot: root, settings: settings, fileManager: fileManager)
        let keychain = SystemKeychainClient()
        let environment = AppEnvironment(
            dataRoot: root,
            cachesRoot: caches.appending(path: "Lintel", directoryHint: .isDirectory),
            settings: settings,
            keychain: keychain,
            pasteboardName: nil,
            usage: openRanking(in: root),
            registersGlobalHotkeys: true,
            windowClient: AXWindowClient(),
            connectors: ConnectorHub.live(keychain: keychain, includesTrialApps: TrialConnectionsFlag.isOn)
        )
        environment.prepareModelsDirectory(fileManager: fileManager)
        return environment
    }

    #if DEBUG
    static func qa(_ options: QAOptions, fileManager: FileManager = .default) throws -> AppEnvironment {
        let root =
            options.dataRoot
            ?? fileManager.temporaryDirectory.appending(
                path: "lintel-qa-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
        try createPrivateDirectory(root, fileManager: fileManager)
        let fileHome = root.appending(path: "files-home", directoryHint: .isDirectory)
        try createPrivateDirectory(fileHome, fileManager: fileManager)
        var seeded = qaAudioSettings(
            qaHUDSettings(
                qaIdentitySettings(
                    qaNotesSettings(
                        qaAppActivitySettings(
                            qaFileIndexSettings(options.settings, emptyHome: fileHome.path),
                            activity: options.appActivity,
                            live: options.liveAppActivity
                        ),
                        fixtures: options.notesFixtures
                    )),
                hud: options.hud
            ),
            options: options
        )
        // A QA run never opens an open or save panel: they write their sizes into the real defaults domain.
        if seeded[QAOptions.windowsScriptedFilesKey] == nil { seeded[QAOptions.windowsScriptedFilesKey] = .bool(true) }
        let settings: any SettingsStore =
            options.persistentSettings
            ? QAFileSettingsStore(url: root.appending(path: QAFileSettingsStore.fileName), seeded: seeded)
            : InMemorySettingsStore(seeded)
        // In-memory settings are new on every run, so only a run that keeps them can be an install that ran before;
        // otherwise a second run on the same `--qa-data-root` would get the old defaults.
        pinPreviousPluginDefaults(
            dataRoot: root, settings: settings, fileManager: fileManager, settingsPersist: options.persistentSettings)
        let environment = AppEnvironment(
            dataRoot: root,
            cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
            settings: settings,
            keychain: options.persistentSettings
                ? QAFileKeychainClient(url: root.appending(path: QAFileKeychainClient.fileName))
                : InMemoryKeychainClient(),
            pasteboardName: NSPasteboard.Name("com.lintelapp.qa.\(ProcessInfo.processInfo.processIdentifier)"),
            usage: openRanking(in: root),
            registersGlobalHotkeys: false,
            pasteboardAccess: options.pasteboardAccess,
            accessibility: options.accessibility,
            fullDiskAccess: options.fullDiskAccess ?? .denied,
            postsKeystrokes: false
        )
        var qaEnvironment = environment
        // Never the real Accessibility client in QA mode unless the run asks for it (`--qa-real-windows`): else a fake
        // with fake windows, or the one that reports nothing.
        if options.realWindows {
            qaEnvironment.windowClient = AXWindowClient()
        } else {
            qaEnvironment.windowClient = options.fakeWindows ? QAWindowClient() : NoWindowClient()
        }
        // The fakes, unless the run asks for the real Mail and Calendar by their own argument.
        qaEnvironment.connectors =
            options.actionsLive
            ? ConnectorHub.live(
                keychain: environment.keychain, includesTrialApps: TrialConnectionsFlag.isOn,
                invitationsRoot: root.appending(path: "invitations", directoryHint: .isDirectory))
            : QAConnectorHub.make(
                dataRoot: root, keychain: environment.keychain, includesTrialApps: TrialConnectionsFlag.isOn,
                linear: options.linear, jira: options.jira, google: options.google)
        qaEnvironment.qaCommandFile = options.commandFile
        qaEnvironment.qaReplaysCommands = options.replaysCommands
        qaEnvironment.prepareModelsDirectory(fileManager: fileManager)
        return qaEnvironment
    }

    /// The file index in QA mode never sees the tester's folders: unless the run names a fake home
    /// (`plugins.files.qaHome`) and roots (`plugins.files.roots`), both point at an empty folder in the QA
    /// data root, so neither the home folder nor `/Applications` is ever scanned (`docs/qa.md`).
    static func qaFileIndexSettings(_ settings: [String: SettingValue], emptyHome: String) -> [String: SettingValue] {
        var result = settings
        let home: SettingValue = settings[QAOptions.filesHomeKey] ?? .string(emptyHome)
        result[QAOptions.filesHomeKey] = home
        if settings[QAOptions.filesRootsKey] == nil {
            result[QAOptions.filesRootsKey] = home
        }
        return result
    }

    /// `--qa-notes` turns on `plugins.notes.qaFixtures`, so the Notes section lists its fixture notes.
    static func qaNotesSettings(_ settings: [String: SettingValue], fixtures: Bool) -> [String: SettingValue] {
        var result = settings
        if fixtures { result[QAOptions.notesFixturesKey] = .bool(true) }
        return result
    }

    /// QA mode never shows the tester's account name or a path from their home folder (issue #222): unless the run
    /// sets them, "Your name" suggests an invented name and "Choose File…" of the notes provider answers with an
    /// invented path outside every home folder, without opening a file panel.
    static let qaAccountName = "Ada Example"
    static let qaProviderBinaryPath = "/opt/lintel-qa/bin/claude"
    static func qaIdentitySettings(_ settings: [String: SettingValue]) -> [String: SettingValue] {
        var result = settings
        if result[QAOptions.meetingsAccountNameKey] == nil {
            result[QAOptions.meetingsAccountNameKey] = .string(qaAccountName)
        }
        if result[QAOptions.meetingsProviderBinaryKey] == nil {
            result[QAOptions.meetingsProviderBinaryKey] = .string(qaProviderBinaryPath)
        }
        return result
    }

    /// A QA run never records the tester's microphone or taps the system audio: meetings, voice notes and dictation
    /// get WAV files (`--qa-meeting-mic-wav`, `--qa-meeting-system-wav`, `--qa-voice-wav`) or silence, and the
    /// permission as granted. These keys are forced: a `--qa-setting` cannot turn the switches off. `LintelMain` also makes the real audio objects throw
    /// (`RealAudioGuard`).
    static func qaAudioSettings(_ settings: [String: SettingValue], options: QAOptions) -> [String: SettingValue] {
        var result = settings
        result[QAOptions.meetingsAudioKey] = .bool(true)
        result[QAOptions.dictationAudioKey] = .bool(true)
        result[QAOptions.voiceAudioKey] = .bool(true)
        // Always written (the flag, else this run's `--qa-setting`, else empty): with `--qa-persistent-settings` a
        // path of an earlier run would otherwise stay in the settings file and play again.
        let paths: [(String, URL?)] = [
            (QAOptions.meetingsMicWAVKey, options.meetingMicWAV),
            (QAOptions.meetingsSystemWAVKey, options.meetingSystemWAV),
            (QAOptions.meetingsSpoolDirectoryKey, options.meetingSpoolDirectory),
            (QAOptions.voiceMicWAVKey, options.voiceWAV),
        ]
        for (key, url) in paths {
            result[key] = url.map { .string($0.path) } ?? settings[key] ?? .string("")
        }
        return result
    }

    /// `--qa-hud dictation:<state>` / `meeting:<state>` switches the plugin on and gives it the state to draw
    /// (`plugins.<id>.qaHUD`); the plugin shows its HUD view in a QA panel, without microphone or permissions.
    static func qaHUDSettings(_ settings: [String: SettingValue], hud: QAHUDRequest?) -> [String: SettingValue] {
        guard let hud else { return settings }
        var result = settings
        result["plugins.\(hud.pluginID).enabled"] = .bool(true)
        result["plugins.\(hud.pluginID).qaHUD"] = .string(hud.state)
        return result
    }

    /// App suggestions in QA mode never learn from the tester's real activity: unless the run passes
    /// `--qa-activity-live`, `plugins.apps.qaLiveActivity` is `false`, so the tracker and the Spotlight
    /// seed do not start. `--qa-activity` entries become `plugins.apps.qaActivity`, which the plugin writes
    /// into its empty QA store (`docs/qa.md`). The shell never reads `activity.json` itself.
    static func qaAppActivitySettings(
        _ settings: [String: SettingValue], activity: [String], live: Bool
    ) -> [String: SettingValue] {
        var result = settings
        if !activity.isEmpty {
            result[QAOptions.appsActivityKey] = .string(activity.joined(separator: ","))
        }
        if live {
            result[QAOptions.appsLiveActivityKey] = .bool(true)
        } else if result[QAOptions.appsLiveActivityKey] == nil {
            result[QAOptions.appsLiveActivityKey] = .bool(false)
        }
        return result
    }
    #endif

    /// Runs `PluginDefaultsMigration` and `NotesDefaultMigration` before `openRanking` creates `ranking.sqlite` (the
    /// sign of an earlier launch) and before the host reads any `plugins.<id>.enabled` or a plugin reads its settings.
    /// Whether the install ran before is decided once, before either step writes its marker, so a new install's
    /// first launch is never taken for an old one because #251's step has just marked it. `settingsPersist` is false
    /// only for a QA run with in-memory settings, which is always a new install.
    static func pinPreviousPluginDefaults(
        dataRoot: URL, settings: any SettingsStore, fileManager: FileManager, settingsPersist: Bool = true
    ) {
        let existing =
            settingsPersist
            && (PluginDefaultsMigration.isExistingInstall(
                dataRoot: dataRoot, settings: settings, fileManager: fileManager)
                || settings.value(forKey: PluginDefaultsMigration.migratedKey) != nil)
        PluginDefaultsMigration.run(settings: settings, isExistingInstall: existing)
        NotesDefaultMigration.run(settings: settings, isExistingInstall: existing)
        // Not tied to "ran before": the old language keys exist only where the user picked a language.
        SpeechLanguageMigration.run(settings: settings)
    }

    /// `ranking.sqlite` at the data root. If it cannot be opened, ranking falls back to memory for this
    /// session instead of stopping the app.
    static func openRanking(in root: URL) -> any UsageRecorder {
        do {
            return try UsageRepository.open(
                at: root.appending(path: UsageRepository.fileName),
                halfLife: Ranker.frecencyHalfLife
            )
        } catch {
            Logger(subsystem: "com.lintelapp", category: "app")
                .error("Cannot open ranking.sqlite: \(String(describing: error), privacy: .private)")
            return InMemoryUsageRecorder()
        }
    }

    /// Creates a directory with mode 0700 (and tightens an existing one).
    static func createPrivateDirectory(_ url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
