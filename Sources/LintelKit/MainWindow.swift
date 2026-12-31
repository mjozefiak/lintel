import Foundation
import SwiftUI

// Contract additions for the main window and the redesigned Settings (spec
// `.ai/specs/2026-11-04-lintel-main-window.md`, ADR 0008). All of them are additive: every contribution that uses
// them has an empty default, so a plugin written before them compiles unchanged.
//
// The notes explorer (spec `.ai/specs/2026-11-24-notes-explorer-main-window.md`, phase 1.1) adds the section's own
// sidebar block (`WorkspaceSidebar`, `WorkspaceSection.sidebar`, default `nil`: one default row) and the route values
// `showDictionary` and `showRecentlyDeleted` (`WorkspaceRoute`, no type change).

/// A request to show one thing inside a workspace section, for example kind `openNote` with a note key.
public struct WorkspaceRoute: Hashable, Sendable {
    public let kind: String
    public let id: String

    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }

    /// The kinds the shell itself routes, besides a section's own. A section handles the kinds it knows and
    /// answers `false` for the rest.
    public enum Kind {
        /// Shows a note in the Notes section; the id is a note key's raw value (`<plugin id>:<id>`).
        public static let openNote = "openNote"
        /// Shows the Dictionary page (Settings → Dictation's pointer row).
        public static let showDictionary = "showDictionary"
        /// Shows the Recently deleted view (the sidebar row and the Settings → Privacy & data pointer row).
        public static let showRecentlyDeleted = "showRecentlyDeleted"
        /// Shows the Actions inbox; the id is an action key's raw value, or empty for the inbox alone.
        public static let showActions = "showActions"
        /// Shows a plugin's Settings pane at its Actions card; the id is the plugin id. The card marks itself with
        /// this kind (`lintelSettingsAnchor` in `LintelUI`).
        public static let showActionsSettings = "showActionsSettings"
        /// Shows the running recording where a section draws it; the id is empty. The shell hands it to the
        /// sections before it puts a closed window on screen (`PluginContext.showLiveRecording`).
        public static let showLiveRecording = "showLiveRecording"
        /// Shows where a connected app's account is set up; the id is the connector's id. "Connect" and "Sign In
        /// Again" of an action card send it; while nothing takes it, the caller opens Settings.
        public static let showConnectedApp = "showConnectedApp"
    }

    /// The route that opens the Dictionary page; the id is empty.
    public static let showDictionary = WorkspaceRoute(kind: Kind.showDictionary, id: "")
    /// The route that shows the running recording; the id is empty.
    public static let showLiveRecording = WorkspaceRoute(kind: Kind.showLiveRecording, id: "")
    /// The route that opens the Recently deleted view; the id is empty.
    public static let showRecentlyDeleted = WorkspaceRoute(kind: Kind.showRecentlyDeleted, id: "")
    /// The route that opens a plugin's Settings pane at its Actions card.
    public static func showActionsSettings(_ plugin: PluginID) -> WorkspaceRoute {
        WorkspaceRoute(kind: Kind.showActionsSettings, id: plugin.rawValue)
    }
    /// The route that shows where a connected app's account is set up.
    public static func showConnectedApp(_ connector: ConnectorID) -> WorkspaceRoute {
        WorkspaceRoute(kind: Kind.showConnectedApp, id: connector.rawValue)
    }
    /// The route that opens the Actions inbox, with that action's card open when a key is given.
    public static func showActions(_ key: ActionKey?) -> WorkspaceRoute {
        WorkspaceRoute(kind: Kind.showActions, id: key?.rawValue ?? "")
    }
}

/// What the shell tells a section's sidebar block each time it draws it.
///
/// A value, not an observable object: the shell calls `WorkspaceSidebar.makeView` from the body that reads the
/// window's selection, so the block gets a fresh context on every render and `isSelected` is always current. A
/// block that needs state of its own (which collection is highlighted) keeps it in its own `@Observable` model that
/// the closure captures; the context only says whether the shell shows this section. New fields (a count, keyboard
/// focus) can be added later without changing the `makeView` signature.
public struct WorkspaceSidebarContext: Sendable {
    /// `true` while the shell shows this section's page. A block turns its own highlight off when it is `false`
    /// (the user opened another section's row, such as the Dictionary).
    public let isSelected: Bool
    /// Asks the shell to select this section, so a row of the block is a way into it.
    public let activate: @MainActor @Sendable () -> Void

    public init(isSelected: Bool, activate: @escaping @MainActor @Sendable () -> Void) {
        self.isSelected = isSelected
        self.activate = activate
    }
}

/// The part of the main window's sidebar a section draws itself instead of one row (the notes explorer's
/// collections, and later its folders). The shell stacks the active sections' blocks in `order` and draws one row
/// with the section's `title` and `symbolName` for a section that contributes none (the Dictionary).
public struct WorkspaceSidebar: Sendable {
    /// The section's block, built from the context of this render (see `WorkspaceSidebarContext`).
    public let makeView: @MainActor @Sendable (_ context: WorkspaceSidebarContext) -> AnyView

    public init(makeView: @escaping @MainActor @Sendable (_ context: WorkspaceSidebarContext) -> AnyView) {
        self.makeView = makeView
    }
}

/// A command shown in a menu or a command palette. Unlike `PluginCommand`, it has no global shortcut of its own:
/// `shortcut` is only the key equivalent shown next to the menu item.
public struct CommandInfo: Sendable {
    public let title: LocalizedStringResource
    public let shortcut: KeyShortcut?
    /// Menu validation and palette: a disabled command is shown greyed out.
    public let isEnabled: @MainActor @Sendable () -> Bool
    public let run: @MainActor @Sendable () -> Void

    public init(
        title: LocalizedStringResource,
        shortcut: KeyShortcut? = nil,
        isEnabled: @escaping @MainActor @Sendable () -> Bool = { true },
        run: @escaping @MainActor @Sendable () -> Void
    ) {
        self.title = title
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.run = run
    }
}

/// A section of the main window's Workspace mode (for example Notes). The section draws its left column and
/// content and owns its status bar; the shell owns the title bar.
public struct WorkspaceSection: Identifiable, Sendable {
    /// Stable, for example `notes`; stored in `app.mainWindow.section`.
    public let id: String
    public let title: LocalizedStringResource
    public let symbolName: String
    /// Order of the sections; lower comes first.
    public let order: Int
    public let makeView: @MainActor @Sendable () -> AnyView
    /// Shows what a route points at; `true` when the section handled it.
    public let handleRoute: @MainActor @Sendable (WorkspaceRoute) -> Bool
    /// Called before a mode switch or the window closes, so the section can flush what it holds.
    public let willHide: @MainActor @Sendable () async -> Void
    /// Command-W in Workspace mode: `true` when the section closed something itself (a tab); otherwise the
    /// window closes after `willHide`.
    public let handleClose: @MainActor @Sendable () -> Bool
    /// The section menu's items (new note, palette, hide content).
    public let menuItems: [CommandInfo]
    /// The section's own block of the main window's sidebar; `nil` draws one row with `title` and `symbolName`.
    /// Added with the notes explorer; defaults to `nil`.
    public let sidebar: WorkspaceSidebar?
    /// `true` while the section fills the whole window (a note open in the full window): the shell leaves its
    /// sidebar out until it is `false` again. The shell asks it while it draws the window, so a closure that reads
    /// an `@Observable` value redraws the window when that value changes. Added with the notes explorer's phase
    /// 3b; defaults to `{ false }` (the sidebar is always shown).
    public let hidesSidebar: @MainActor @Sendable () -> Bool

    public init(
        id: String,
        title: LocalizedStringResource,
        symbolName: String,
        order: Int,
        sidebar: WorkspaceSidebar? = nil,
        makeView: @escaping @MainActor @Sendable () -> AnyView,
        handleRoute: @escaping @MainActor @Sendable (WorkspaceRoute) -> Bool = { _ in false },
        willHide: @escaping @MainActor @Sendable () async -> Void = {},
        handleClose: @escaping @MainActor @Sendable () -> Bool = { false },
        menuItems: [CommandInfo] = [],
        hidesSidebar: @escaping @MainActor @Sendable () -> Bool = { false }
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.order = order
        self.sidebar = sidebar
        self.makeView = makeView
        self.handleRoute = handleRoute
        self.willHide = willHide
        self.handleClose = handleClose
        self.menuItems = menuItems
        self.hidesSidebar = hidesSidebar
    }
}

/// A button on a plugin's Settings banner. The shell runs it and then reads the status again.
public struct SettingsStatusAction: Sendable {
    public enum Destination: Sendable {
        /// Opens the Models pane, scrolled to the package's row when it is known.
        case models(packageID: String?)
        /// The permission's page in System Settings.
        case systemSettings(Permission)
        /// Turns the plugin on; on a `failed` plugin this runs activation again ("Try Again"), on an active
        /// plugin it does nothing.
        case enablePlugin
        /// An action inside the plugin itself (Try Again on a locked key, Start Indexing); never navigation.
        case plugin(id: String, perform: @MainActor @Sendable () async -> Void)
    }

    public let title: LocalizedStringResource
    public let destination: Destination

    public init(title: LocalizedStringResource, destination: Destination) {
        self.title = title
        self.destination = destination
    }
}

/// The banner of a plugin's Settings pane.
public struct SettingsStatus: Sendable {
    public enum Level: Hashable, Sendable {
        case ok
        case attention
        case error
        case neutral
    }

    public let level: Level
    public let title: LocalizedStringResource
    public let detail: LocalizedStringResource?
    /// At most two are shown (the shell ignores the rest); the first one is the primary button.
    public let fix: [SettingsStatusAction]
    /// Permissions the plugin works without on purpose (Files: Full Disk Access); the shell leaves them out
    /// when it compares the status with the permission states.
    public let acknowledgedPermissions: Set<Permission>

    public init(
        level: Level,
        title: LocalizedStringResource,
        detail: LocalizedStringResource? = nil,
        fix: [SettingsStatusAction] = [],
        acknowledgedPermissions: Set<Permission> = []
    ) {
        self.level = level
        self.title = title
        self.detail = detail
        self.fix = fix
        self.acknowledgedPermissions = acknowledgedPermissions
    }
}

/// An error from `LintelPlugin.activate()` that brings its own Settings banner. The host marks the plugin `failed`
/// as for any error, but shows this status (level, title, detail, buttons) instead of the generic "This feature
/// couldn't start" one, for a failure that has an accurate, specific explanation (Window Management's safe mode).
/// The status carries its own buttons: it must offer Try Again itself (`.enablePlugin`) when starting again is the
/// way out. Additive: an error that does not conform keeps the generic banner, with its Try Again button.
public protocol PluginFailureStatus: Error {
    var failureStatus: SettingsStatus { get }
}

/// The kind of a downloadable model. An open set: a new kind is a new static value.
public struct ModelKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let speech = ModelKind(rawValue: "speech")
    public static let llm = ModelKind(rawValue: "llm")
    public static let diarization = ModelKind(rawValue: "diarization")
}

/// One model a plugin uses, shown as a "used by" chip in the Models pane.
public struct ModelUsage: Sendable {
    /// The package id in the model catalog; an unknown id is ignored by the Models pane.
    public let packageID: String
    public let kind: ModelKind
    /// What the plugin uses it for, for example "Transcription".
    public let role: LocalizedStringResource
    public let isRequired: Bool
    public let isSelected: Bool
    /// "Choose Folder…": the plugin writes its own folder key. `nil` when the plugin offers no folder choice.
    public let chooseFolder: (@MainActor @Sendable (URL?) -> Void)?
    /// The folder the user chose for this model ("Choose Folder…"), which the plugin loads it from instead of the
    /// downloaded copy; `nil` when it uses the download. The Models pane shows that folder's state. Added after the
    /// main window shipped in PR #52 (owner decision); defaults to `nil`.
    public let customFolder: URL?
    /// The plugin's own "in use" check (a recording, a notes run, a loaded runtime).
    public let isInUse: @MainActor @Sendable () async -> Bool
    /// Holds off new work that needs the model while it is being removed; returns the release.
    public let reserveRemoval: @MainActor @Sendable () -> @MainActor @Sendable () -> Void

    public init(
        packageID: String,
        kind: ModelKind,
        role: LocalizedStringResource,
        isRequired: Bool,
        isSelected: Bool,
        chooseFolder: (@MainActor @Sendable (URL?) -> Void)? = nil,
        customFolder: URL? = nil,
        isInUse: @escaping @MainActor @Sendable () async -> Bool = { false },
        reserveRemoval: @escaping @MainActor @Sendable () -> @MainActor @Sendable () -> Void = { {} }
    ) {
        self.packageID = packageID
        self.kind = kind
        self.role = role
        self.isRequired = isRequired
        self.isSelected = isSelected
        self.chooseFolder = chooseFolder
        self.customFolder = customFolder
        self.isInUse = isInUse
        self.reserveRemoval = reserveRemoval
    }
}

/// The Settings sidebar group a plugin's pane is listed in. An open set: a new group is a new static value.
public struct SettingsGroup: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let lintel = SettingsGroup(rawValue: "lintel")
    public static let search = SettingsGroup(rawValue: "search")
    public static let voice = SettingsGroup(rawValue: "voice")
}

/// A question the shell asks before it runs a destructive `ResultAction` (for example "Press ⌃X again").
public struct ActionConfirmation: Sendable {
    public let prompt: LocalizedStringResource

    public init(prompt: LocalizedStringResource) {
        self.prompt = prompt
    }
}
