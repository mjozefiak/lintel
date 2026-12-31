import Foundation
import SwiftUI
import os

/// A plugin's settings: keys under the `plugins.<id>.` prefix in the host's `SettingsStore`
/// (`UserDefaults` in the app).
public struct PluginSettings: Sendable {
    public let pluginID: PluginID
    private let store: any SettingsStore

    public init(pluginID: PluginID, store: any SettingsStore) {
        self.pluginID = pluginID
        self.store = store
    }

    /// `plugins.<id>.`
    public var prefix: String { "plugins.\(pluginID.rawValue)." }

    /// The full settings key for a plugin-local name.
    public func key(_ name: String) -> String { prefix + name }

    public func bool(_ name: String, default fallback: Bool) -> Bool {
        guard case .bool(let value) = store.value(forKey: key(name)) else { return fallback }
        return value
    }

    public func integer(_ name: String, default fallback: Int) -> Int {
        guard case .integer(let value) = store.value(forKey: key(name)) else { return fallback }
        return value
    }

    public func string(_ name: String) -> String? {
        guard case .string(let value) = store.value(forKey: key(name)) else { return nil }
        return value
    }

    public func stringArray(_ name: String) -> [String]? {
        guard case .stringArray(let value) = store.value(forKey: key(name)) else { return nil }
        return value
    }

    public func set(_ value: Bool, for name: String) {
        store.setValue(.bool(value), forKey: key(name))
    }

    public func set(_ value: Int, for name: String) {
        store.setValue(.integer(value), forKey: key(name))
    }

    public func set(_ value: String, for name: String) {
        store.setValue(.string(value), forKey: key(name))
    }

    public func set(_ value: [String], for name: String) {
        store.setValue(.stringArray(value), forKey: key(name))
    }

    public func removeValue(for name: String) {
        store.setValue(nil, forKey: key(name))
    }
}

/// A hold on the Escape key, returned by `PluginContext.claimEscapeKey`. While `isActive`, the host
/// registers a global Escape shortcut that swallows the key and calls the plugin's handler; `release()`
/// gives the key back. Added with dictation.
public struct EscapeKeyClaim: Sendable {
    /// Whether Escape is really claimed. False for the empty claim, a second claim while one is held, and a
    /// registration another app blocked, so the UI shows "✕ cancels" instead of "Esc cancels".
    public let isActive: Bool
    private let onRelease: @MainActor @Sendable () -> Void

    public init(isActive: Bool, release: @escaping @MainActor @Sendable () -> Void = {}) {
        self.isActive = isActive
        self.onRelease = release
    }

    /// A claim that holds nothing.
    public static let inactive = EscapeKeyClaim(isActive: false)

    /// Gives Escape back. Safe to call more than once.
    @MainActor public func release() {
        onRelease()
    }
}

/// Everything a plugin receives from the host. Plugins never reach for globals
/// (`NSPasteboard.general`, `NSWorkspace.shared`, the real Keychain) directly.
public struct PluginContext: Sendable {
    /// `Application Support/Lintel/Plugins/<id>/`, created by the host with mode 0700.
    public let storageDirectory: URL
    public let settings: PluginSettings
    /// Ranking signals in `ranking.sqlite`, keys `<id>:<key>`.
    public let usage: any UsageRecorder
    /// `subsystem = com.lintelapp`, `category = <id>`.
    public let logger: Logger
    public let keychain: any KeychainClient
    public let pasteboard: any PasteboardClient
    public let events: any EventPoster
    public let workspace: any WorkspaceClient
    public let permissions: any PermissionsReader
    public let clock: any Clock<Duration>
    /// Rebuildable caches (`~/Library/Caches/Lintel/Plugins/<id>/`), created lazily by the plugin.
    /// Defaults to `Caches/` inside the storage directory. Added in Phase 1.
    public let cachesDirectory: URL
    /// Tells the host that the plugin's results changed (its index finished loading, a new item arrived),
    /// so an open panel searches again. Callable from any thread; the host coalesces calls. Added in
    /// Phase 1; defaults to doing nothing.
    public let resultsChanged: @Sendable () -> Void
    /// Builds the shell's shortcut recorder for one of this plugin's commands (by `PluginCommand.id`), so
    /// a settings pane can let the user change the command's global shortcut. Added in Phase 2; the
    /// default shows nothing.
    public let makeShortcutRecorder: @MainActor @Sendable (_ commandID: String) -> AnyView
    /// Claims the Escape key for a short session (dictation). Only one claim exists at a time; a second one
    /// returns an inactive claim. Added with dictation; the default claims nothing.
    public let claimEscapeKey:
        @MainActor @Sendable (_ onEscape: @escaping @MainActor @Sendable () -> Void) -> EscapeKeyClaim
    /// Opens this plugin's own pane in Settings, for example from a message that points the user there.
    /// Added with dictation; the default does nothing.
    public let openSettings: @MainActor @Sendable () -> Void
    /// `Application Support/Lintel/Models/`, created by the host with mode 0700: downloaded speech and language
    /// models (`speech/`, `llm/`), shared by every plugin that needs one and not removed by Erase Data. Added
    /// with the meeting notes spec; defaults to `Models/` inside the storage directory.
    public let modelsDirectory: URL
    /// The commands of the active plugins for a command palette: commands with `onKeyEvent` are left out, and a
    /// `panelMode` command opens the launcher panel in that mode. Added with the main window; defaults to none.
    public let availableCommands: @MainActor @Sendable () -> [CommandInfo]
    /// Opens the Models pane of Settings, scrolled to the package's row when it is given. Added with the main
    /// window; the default does nothing.
    public let openModels: @MainActor @Sendable (_ packageID: String?) -> Void
    /// Reads and moves other applications' windows (Accessibility). The default
    /// client reports no windows and no displays and is `unsupported`.
    public let windows: any WindowClient
    /// Sets (or, with `nil`, clears) the global shortcut of one of this plugin's commands, as if the user had
    /// recorded it, so a pane can offer one row per family of numbered commands. The default does nothing.
    public let setCommandShortcut: @MainActor @Sendable (_ commandID: String, _ shortcut: KeyShortcut?) -> Void
    /// The shortcut a command has right now (the user's, or its default); `nil` when none. Added with window
    /// management; the default answers `nil`.
    public let commandShortcut: @MainActor @Sendable (_ commandID: String) -> KeyShortcut?
    /// The plugin this context belongs to (the host builds one context per plugin). Defaults to the settings' id.
    public let pluginID: PluginID
    /// Values the plugins of this app instance share (see `PluginServices`); `UnsharedPluginServices` by default.
    public let services: any PluginServices
    /// The note sources of the ACTIVE plugins, for the Notes section. The shell drops (and logs once) a source
    /// whose `pluginID` differs from its plugin's `manifest.id`, and any later source of the same `PluginID`.
    /// Added with the Notes workspace; the default has none.
    public let noteSources: @MainActor @Sendable () -> [any NoteSource]
    /// One stream per call that yields when the set of note sources changes (a plugin switched on or off) or when
    /// `noteSourcesState` may have changed (a plugin started or failed).
    /// Added with the Notes workspace; the default finishes at once.
    public let noteSourcesChanged: @Sendable () -> AsyncStream<Void>
    /// Whether the plugins behind `noteSources` are all running; see `NoteSourcesState` for what `complete` does not
    /// promise. `noteSourcesChanged` yields when the answer changes. Added with the Start screen; the default is
    /// `complete`.
    public let noteSourcesState: @MainActor @Sendable () -> NoteSourcesState
    /// Asks the shell to show a note in the Notes section. Returns `true` only when a section handled it.
    /// Added with the Notes workspace; the default returns `false`.
    public let openNote: @MainActor @Sendable (NoteKey) -> Bool
    /// Asks the shell to show one thing inside a workspace section (`WorkspaceRoute`). Returns `true` only when a
    /// section handled it; nothing changes on screen otherwise. Added with the Start screen; the default returns
    /// `false`.
    public let openRoute: @MainActor @Sendable (WorkspaceRoute) -> Bool
    /// How many copies of the plugin's own recordings Notes keeps because the user edited or commented on them
    /// (the "N copies in Notes are kept" of Clear and Erase). Added with the Notes workspace; the default is 0.
    public let keptNoteCopies: @MainActor @Sendable (_ owner: PluginID) async -> Int
    /// Deletes those copies. Call it only AFTER the plugin's own deletion succeeded and only when the user ticked
    /// "Also delete kept copies"; `ownerErased` is true after Erase Data. Returns `false` when something could not
    /// be deleted. Added with the Notes workspace; the default deletes nothing and returns `true`.
    public let deleteKeptNoteCopies: @MainActor @Sendable (_ owner: PluginID, _ ownerErased: Bool) async -> Bool
    /// Whether Notes cannot look into its library now, so that 0 copies does not mean "none"
    /// (`LintelPlugin.keptNoteCopiesAreUnreadable`). The default is `false`.
    public let keptNoteCopiesAreUnreadable: @MainActor @Sendable (_ owner: PluginID) async -> Bool
    /// The Recently deleted of the ACTIVE plugins' stores that are not note sources (`TrashSource`), for the
    /// Recently deleted view and the shell's counts. Added with the notes explorer; the default has none.
    public let trashSources: @MainActor @Sendable () -> [any TrashSource]
    /// The first active plugin's live recording (`LiveRecorder`), for the Notes section's Record button. The shell
    /// logs a second one once. Added with the notes explorer; the default has none.
    public let liveRecorder: @MainActor @Sendable () -> (any LiveRecorder)?
    /// The languages the user speaks, one setting shared by Dictation and Meetings (spec
    /// `2026-11-23-automatic-language-detection`). Added with automatic language detection; the default is
    /// `FixedSpeechLanguageSettings(.automatic, ["en"])`.
    public let speechLanguages: any SpeechLanguageSettings
    /// The action sources of the ACTIVE plugins, for the Notes section. The shell drops a source whose `pluginID`
    /// differs from its plugin's `manifest.id`, like `noteSources`. `noteSourcesChanged`
    /// yields when this set changed too. Added with post-meeting actions; the default has none.
    public let actionSources: @MainActor @Sendable () -> [any ActionSource]
    /// The connected apps that carry out an approved action. Added with post-meeting actions; the default has none
    /// connected (`NoConnectors`).
    public let connectors: any ActionConnectors
    /// Points the menu bar item at waiting actions, or stops it. Added with post-meeting actions; the default does
    /// nothing.
    public let setMenuBarAttention: @MainActor @Sendable (MenuBarAttention) -> Void
    /// The features behind a release flag that are on in this build, by name (`voicenotes`). A plugin shows nothing
    /// of a feature that is not here. Added with voice notes; the default has none.
    public let releasedFeatures: Set<String>
    /// The first active plugin's voice recording, for the Record button of the Notes section. Added with voice notes;
    /// the default has none.
    public let voiceRecorder: @MainActor @Sendable () -> (any VoiceRecording)?
    /// The numbers per day of the ACTIVE plugins, for the Start screen. Added with the dictation numbers; the default
    /// has none.
    public let activitySources: @MainActor @Sendable () -> [any ActivitySource]
    /// Asks the shell to put a closed main window on screen at the running recording, without activating Lintel or
    /// taking the keyboard. For a recording started from outside the window. A window that is open, minimised or
    /// hidden stays as it is. `true` when it put the window up; the default does nothing and answers `false`.
    public let showLiveRecording: @MainActor @Sendable () -> Bool
    /// Builds the shell's "Connected apps" card (the apps an approved action goes to): a whole section of a Settings
    /// pane, for the pane that holds the actions settings. `isActive` is `false` while the plugin is off: the card then
    /// reads nothing. Added with the Linear account screen; the default answers `nil`, and the pane draws nothing.
    public let makeConnectedApps: @MainActor @Sendable (_ isActive: Bool) -> AnyView?
    /// The ACTIVE plugins whose history is off (`LintelPlugin.noteHistoryIsOff`), for the Notes section's empty
    /// states. A change is told by `noteSourcesChanged`. The default has none.
    public let noteHistoryOffOwners: @MainActor @Sendable () -> Set<PluginID>

    public init(
        storageDirectory: URL,
        settings: PluginSettings,
        usage: any UsageRecorder,
        logger: Logger,
        keychain: any KeychainClient,
        pasteboard: any PasteboardClient,
        events: any EventPoster,
        workspace: any WorkspaceClient,
        permissions: any PermissionsReader,
        clock: any Clock<Duration>,
        cachesDirectory: URL? = nil,
        resultsChanged: @escaping @Sendable () -> Void = {},
        makeShortcutRecorder: @escaping @MainActor @Sendable (_ commandID: String) -> AnyView = { _ in
            AnyView(EmptyView())
        },
        claimEscapeKey:
            @escaping @MainActor @Sendable (_ onEscape: @escaping @MainActor @Sendable () -> Void) ->
            EscapeKeyClaim = { _ in .inactive },
        openSettings: @escaping @MainActor @Sendable () -> Void = {},
        modelsDirectory: URL? = nil,
        availableCommands: @escaping @MainActor @Sendable () -> [CommandInfo] = { [] },
        openModels: @escaping @MainActor @Sendable (_ packageID: String?) -> Void = { _ in },
        windows: any WindowClient = NoWindowClient(),
        setCommandShortcut: @escaping @MainActor @Sendable (_ commandID: String, _ shortcut: KeyShortcut?) -> Void = {
            _, _ in
        },
        commandShortcut: @escaping @MainActor @Sendable (_ commandID: String) -> KeyShortcut? = { _ in nil },
        services: any PluginServices = UnsharedPluginServices(),
        pluginID: PluginID? = nil,
        noteSources: @escaping @MainActor @Sendable () -> [any NoteSource] = { [] },
        noteSourcesChanged: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        noteSourcesState: @escaping @MainActor @Sendable () -> NoteSourcesState = { .complete },
        openNote: @escaping @MainActor @Sendable (NoteKey) -> Bool = { _ in false },
        keptNoteCopies: @escaping @MainActor @Sendable (_ owner: PluginID) async -> Int = { _ in 0 },
        deleteKeptNoteCopies: @escaping @MainActor @Sendable (_ owner: PluginID, _ ownerErased: Bool) async -> Bool = {
            _, _ in true
        },
        trashSources: @escaping @MainActor @Sendable () -> [any TrashSource] = { [] },
        liveRecorder: @escaping @MainActor @Sendable () -> (any LiveRecorder)? = { nil },
        speechLanguages: any SpeechLanguageSettings = FixedSpeechLanguageSettings(.automatic, ["en"]),
        actionSources: @escaping @MainActor @Sendable () -> [any ActionSource] = { [] },
        connectors: any ActionConnectors = NoConnectors(),
        setMenuBarAttention: @escaping @MainActor @Sendable (MenuBarAttention) -> Void = { _ in },
        releasedFeatures: Set<String> = [],
        activitySources: @escaping @MainActor @Sendable () -> [any ActivitySource] = { [] },
        openRoute: @escaping @MainActor @Sendable (WorkspaceRoute) -> Bool = { _ in false },
        voiceRecorder: @escaping @MainActor @Sendable () -> (any VoiceRecording)? = { nil },
        showLiveRecording: @escaping @MainActor @Sendable () -> Bool = { false },
        makeConnectedApps: @escaping @MainActor @Sendable (_ isActive: Bool) -> AnyView? = { _ in nil },
        keptNoteCopiesAreUnreadable: @escaping @MainActor @Sendable (_ owner: PluginID) async -> Bool = { _ in false },
        noteHistoryOffOwners: @escaping @MainActor @Sendable () -> Set<PluginID> = { [] }
    ) {
        self.storageDirectory = storageDirectory
        self.settings = settings
        self.usage = usage
        self.logger = logger
        self.keychain = keychain
        self.pasteboard = pasteboard
        self.events = events
        self.workspace = workspace
        self.permissions = permissions
        self.clock = clock
        self.cachesDirectory =
            cachesDirectory ?? storageDirectory.appending(path: "Caches", directoryHint: .isDirectory)
        self.resultsChanged = resultsChanged
        self.makeShortcutRecorder = makeShortcutRecorder
        self.claimEscapeKey = claimEscapeKey
        self.openSettings = openSettings
        self.modelsDirectory =
            modelsDirectory ?? storageDirectory.appending(path: "Models", directoryHint: .isDirectory)
        self.availableCommands = availableCommands
        self.openModels = openModels
        self.windows = windows
        self.setCommandShortcut = setCommandShortcut
        self.commandShortcut = commandShortcut
        self.services = services
        self.pluginID = pluginID ?? settings.pluginID
        self.noteSources = noteSources
        self.noteSourcesChanged = noteSourcesChanged
        self.noteSourcesState = noteSourcesState
        self.openNote = openNote
        self.keptNoteCopies = keptNoteCopies
        self.deleteKeptNoteCopies = deleteKeptNoteCopies
        self.keptNoteCopiesAreUnreadable = keptNoteCopiesAreUnreadable
        self.noteHistoryOffOwners = noteHistoryOffOwners
        self.trashSources = trashSources
        self.liveRecorder = liveRecorder
        self.speechLanguages = speechLanguages
        self.actionSources = actionSources
        self.connectors = connectors
        self.setMenuBarAttention = setMenuBarAttention
        self.releasedFeatures = releasedFeatures
        self.activitySources = activitySources
        self.openRoute = openRoute
        self.voiceRecorder = voiceRecorder
        self.showLiveRecording = showLiveRecording
        self.makeConnectedApps = makeConnectedApps
    }
}
