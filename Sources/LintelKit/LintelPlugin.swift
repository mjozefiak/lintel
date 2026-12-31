import Foundation
import SwiftUI

/// Static description of a plugin.
public struct PluginManifest: Sendable {
    /// Stable identifier; it appears in item keys, paths and settings keys, so it never changes.
    public let id: PluginID
    /// The feature's name in Settings (sidebar, pane title, Features) and wherever the shell names the feature.
    public let displayName: LocalizedStringResource
    /// SF Symbol for the plugin's results section and settings pane.
    public let symbolName: String
    /// Order of result sections and settings panes; lower comes first.
    public let order: Int
    public let defaultEnabled: Bool
    /// Whether the user may switch the plugin off. When `false` the host treats it as always enabled and
    /// ignores a stored `false`. Added with the main window; defaults to `true`.
    public let canBeDisabled: Bool
    /// The Settings sidebar group of the plugin's pane. Added with the main window; defaults to `.lintel`.
    public let settingsGroup: SettingsGroup
    /// One line that says what the feature does, under its name in Settings → Features ("Find files by name.").
    /// Added with the main window; defaults to `nil` (the row shows the name only).
    public let summary: LocalizedStringResource?
    /// The heading of the plugin's results in the launcher (its sections, the kind in Recently Used) when it should
    /// differ from `displayName` ("Applications" for Apps). Added with the main window; defaults to `nil`, which
    /// means `displayName`. Read it through `resultsTitle`.
    public let sectionTitle: LocalizedStringResource?

    public init(
        id: PluginID,
        displayName: LocalizedStringResource,
        symbolName: String,
        order: Int,
        defaultEnabled: Bool = true,
        canBeDisabled: Bool = true,
        settingsGroup: SettingsGroup = .lintel,
        summary: LocalizedStringResource? = nil,
        sectionTitle: LocalizedStringResource? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.order = order
        self.defaultEnabled = defaultEnabled
        self.canBeDisabled = canBeDisabled
        self.settingsGroup = settingsGroup
        self.summary = summary
        self.sectionTitle = sectionTitle
    }

    /// The launcher's heading for the plugin's results: `sectionTitle`, else `displayName`.
    public var resultsTitle: LocalizedStringResource { sectionTitle ?? displayName }
}

/// A feature of Lintel, compiled into the app and registered in `PluginRegistry`.
///
/// The host creates the plugin with its context, calls `activate()` when the plugin is enabled and
/// `deactivate()` when it is disabled or the app quits. Every contribution has an empty default, so a
/// small plugin implements only what it needs. Plugin code reports problems by throwing and never
/// traps (`fatalError`, `try!`, force unwrapping): all plugins share one process.
///
/// This protocol is a protected contract: changes are additive only and every new requirement gets a
/// default below (`BACKWARD_COMPATIBILITY.md` section 1).
@MainActor
public protocol LintelPlugin: AnyObject {
    static var manifest: PluginManifest { get }

    init(context: PluginContext)

    /// Starts watchers, opens databases, runs migrations. Throwing moves only this plugin to `failed`.
    func activate() async throws

    /// Stops watchers and closes databases. Must be idempotent.
    func deactivate() async

    /// Stops taking sound in (microphone, system audio) and writes out what was recorded; nothing else. When the app
    /// quits (also at logout, restart and update) the host calls it for every plugin at once, before any is
    /// deactivated, and waits only briefly: it must not wait for a model, a network or another plugin. Idempotent;
    /// the default does nothing.
    func stopCapture() async

    var searchSources: [any SearchSource] { get }
    /// Global shortcuts and menu bar items.
    var commands: [PluginCommand] { get }
    /// Commands that are only in the menu bar menu, and only while they make sense ("Cancel Dictation"): read on the
    /// main actor each time the menu opens. They get no shortcut, no row in Settings and no place in the command
    /// palette. A requirement with a default, so a plugin written before it compiles unchanged; the default has none.
    var menuOnlyCommands: [PluginCommand] { get }
    var panelModes: [PanelMode] { get }
    var onboardingSteps: [OnboardingStep] { get }
    var requiredPermissions: Set<Permission> { get }
    /// The plugin's Settings pane. It may be called while the plugin is inactive or `failed`, so it must not
    /// open stores, start work or download: it reads only settings and the read-only model install state.
    func settingsPane() -> AnyView?
    /// The parts of the plugin's settings that the pages of Settings are made of (spec `2026-12-23-settings-welcome`);
    /// the default gives none, and the plugin's `settingsPane()` is then the page of an add-on. The rule of
    /// `settingsPane()` holds: it may be called while the plugin is inactive or `failed`, so it opens no store and no
    /// Keychain item, starts nothing and downloads nothing.
    func settingsSections() -> [SettingsSection]
    /// Where a link to the plugin leads, and where its switch stands. The default is the page of the first section,
    /// `nil` without sections. The same rule as `settingsSections()`.
    var settingsHomePage: SettingsPlace? { get }
    /// Lines shown above the search results (progress, a missing permission). Added in Phase 3; the
    /// default shows nothing.
    var searchStatus: [SearchStatus] { get }
    /// Suggestions for the empty search panel. Added with app suggestions; the default suggests nothing.
    var suggestionSources: [any SuggestionSource] { get }
    /// A control shown under `permission`'s row in Settings → Permissions, for example a "Test" button for a
    /// permission whose state cannot be read. Added with meeting notes; the default shows nothing.
    func permissionAccessory(for permission: Permission) -> AnyView?
    /// Why the plugin needs `permission`, in plain words for the onboarding Access step ("So your words appear
    /// where your cursor is."). `nil` (the default) lets the shell show its generic reason. Added with the
    /// first-run onboarding (spec `2026-11-24-first-run-onboarding`, step 3.1); a requirement with a default, so
    /// a plugin written before it compiles unchanged.
    func permissionReason(for permission: Permission) -> LocalizedStringResource?
    /// Sections of the main window's Workspace mode. Added with the main window; the default adds none.
    var workspaceSections: [WorkspaceSection] { get }
    /// The banner of the plugin's Settings pane, read only while the plugin is active. Added with the main
    /// window; the default `nil` lets the shell derive the banner from the host state and the permissions.
    var settingsStatus: SettingsStatus? { get }
    /// Whether the plugin is recording or processing something a quit would lose, read on the main actor by the
    /// shell to hold back the relaunch of an update. It is read in every state but `failed`, also after
    /// `deactivate()` (work that outlives a switch-off counts), so it must be safe to read before activation and
    /// after deactivation. `.recording` wins over `.processing`. Added with the update flow; the default `nil`
    /// means never busy.
    var busyReason: BusyReason? { get }
    /// The downloadable models the plugin uses, for the Models pane. Added with the main window; the default
    /// uses none.
    var modelUsage: [ModelUsage] { get }
    /// The recorded notes this plugin owns, read by the Notes section (`NoteSource`). Added with the Notes
    /// workspace; the default has none.
    var noteSources: [any NoteSource] { get }
    /// `true` while the plugin is on but keeps no history, so it hands out no note source: the Notes section then
    /// says that the history is off, not the plugin. A change comes with a change of `noteSources`. Added with the
    /// switched-off dictation history; the default is `false`.
    var noteHistoryIsOff: Bool { get }
    /// The Recently deleted of the stores this plugin owns that are not note sources (the clipboard, Notes' own
    /// manual notes), read by the Recently deleted view. Added with the notes explorer; the default has none.
    var trashSources: [any TrashSource] { get }
    /// The plugin's live recording, shown and driven from the main window (Meetings). The shell hands the first
    /// active plugin's recorder to the Notes section, which logs a second one once. Added with the notes
    /// explorer; the default has none.
    var liveRecorder: (any LiveRecorder)? { get }
    /// The recording of voice notes, for the Record button of the Notes section. Added with voice notes; the default
    /// has none.
    var voiceRecorder: (any VoiceRecording)? { get }
    /// The actions this plugin found in its recordings, read by the Notes section (`ActionSource`). Added with
    /// post-meeting actions; the default has none.
    var actionSources: [any ActionSource] { get }
    /// The plugin's numbers per day, read by the Start screen (`ActivitySource`); `nil` while the plugin counts
    /// nothing. Added with the dictation numbers; the default has none.
    var activitySource: (any ActivitySource)? { get }
    /// Notes only (step 4.6): how many copies of `owner`'s recordings the plugin keeps because the user edited or
    /// commented on them, so that Clear Library, Clear History, Erase Data and Delete in the owner can say so.
    /// Added with the Notes workspace; the default is 0.
    func keptNoteCopyCount(ofOwner owner: PluginID) async -> Int
    /// Notes only (step 4.6): deletes those copies, after the owner's own deletion succeeded and the user ticked
    /// "Also delete kept copies". `ownerErased` is true after Erase Data, when the owner can no longer be asked
    /// which recordings are gone. Returns `false` when something could not be deleted. The default deletes
    /// nothing and returns `true`.
    ///
    /// Both are owner-scoped: an implementation counts and deletes only copies of `owner`, and a second implementer
    /// must scope by owner the same way.
    func deleteKeptNoteCopies(ofOwner owner: PluginID, ownerErased: Bool) async -> Bool

    /// Notes only: whether the plugin keeps a library it cannot look into now (a Keychain that refuses, a file
    /// that does not open). `keptNoteCopyCount` answers 0 then, which does not mean "none". The default is `false`.
    func keptNoteCopiesAreUnreadable(ofOwner owner: PluginID) async -> Bool

    /// Puts right what an earlier run left half done (for example puts back what the plugin moved), before
    /// the plugin is activated and whether or not it is enabled. The host runs it once per launch for every
    /// registered type, bounded to 5 seconds and in parallel with the other plugins, and again on app
    /// activation and on a permission change while it answers `.deferred`. It receives the plugin's context
    /// but no instance, and runs off the main actor. The default does nothing.
    nonisolated static func recoverAtLaunch(context: PluginContext) async -> RecoveryOutcome

    /// Offers a file the user opened with Lintel (double-clicked, or dropped on the Dock icon) to the plugin.
    /// Returns `true` when the plugin took it. The host asks the registered plugins in order until one does;
    /// an inactive plugin may be asked too, so it must only show a message then and start no work. Added with
    /// the layout library (`.lintellayouts`); the default takes nothing.
    func handleOpenedFile(_ url: URL) async -> Bool

    /// The app is quitting. Called first, before any step of the shutdown and before `deactivate()`, which may come
    /// much later: from now on the plugin starts nothing that leaves the Mac. It must return at once. Added with
    /// post-meeting actions (a countdown must not end while the app stops); the default does nothing.
    func prepareForQuit()

    /// Removes data the plugin keeps outside its storage directory (for example a Keychain item).
    /// "Erase Data" calls `deactivate()`, then this method, and then the host deletes the whole
    /// `Plugins/<id>/` directory, so the default only needs to do nothing.
    func eraseData() async throws
}

extension LintelPlugin {
    public nonisolated static func recoverAtLaunch(context: PluginContext) async -> RecoveryOutcome { .done }
    public func handleOpenedFile(_ url: URL) async -> Bool { false }
    public func activate() async throws {}
    public func deactivate() async {}
    public func prepareForQuit() {}
    public func stopCapture() async {}
    public var searchSources: [any SearchSource] { [] }
    public var commands: [PluginCommand] { [] }
    public var menuOnlyCommands: [PluginCommand] { [] }
    public var panelModes: [PanelMode] { [] }
    public var onboardingSteps: [OnboardingStep] { [] }
    public var requiredPermissions: Set<Permission> { [] }
    public func settingsPane() -> AnyView? { nil }
    public func settingsSections() -> [SettingsSection] { [] }
    public var settingsHomePage: SettingsPlace? {
        settingsSections().first.map { SettingsPlace(page: $0.page) }
    }
    public var searchStatus: [SearchStatus] { [] }
    public var suggestionSources: [any SuggestionSource] { [] }
    public func permissionAccessory(for permission: Permission) -> AnyView? { nil }
    public func permissionReason(for permission: Permission) -> LocalizedStringResource? { nil }
    public var workspaceSections: [WorkspaceSection] { [] }
    public var settingsStatus: SettingsStatus? { nil }
    public var busyReason: BusyReason? { nil }
    public var modelUsage: [ModelUsage] { [] }
    public var noteSources: [any NoteSource] { [] }
    public var noteHistoryIsOff: Bool { false }
    public var trashSources: [any TrashSource] { [] }
    public var liveRecorder: (any LiveRecorder)? { nil }
    public var voiceRecorder: (any VoiceRecording)? { nil }
    public var actionSources: [any ActionSource] { [] }
    public var activitySource: (any ActivitySource)? { nil }
    public func keptNoteCopyCount(ofOwner owner: PluginID) async -> Int { 0 }
    public func deleteKeptNoteCopies(ofOwner owner: PluginID, ownerErased: Bool) async -> Bool { true }
    public func keptNoteCopiesAreUnreadable(ofOwner owner: PluginID) async -> Bool { false }
    public func eraseData() async throws {}
}
