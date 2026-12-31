import Foundation
import SwiftUI

/// A command with an optional global shortcut and an optional menu bar item (for example
/// "Clipboard History" on Command-Shift-V).
public struct PluginCommand: Identifiable, Sendable {
    public let id: String
    public let title: LocalizedStringResource
    public let symbolName: String?
    public let defaultShortcut: KeyShortcut?
    /// The shortcut the shell registers instead when `defaultShortcut` cannot be used the one time it applies it
    /// (a symbolic hot key holds it, or the system refuses the registration). `nil` (the default) leaves the
    /// command without a shortcut in that case. Added with the first-run onboarding (spec
    /// `2026-11-24-first-run-onboarding`, step 4.2), so a plugin can declare ⌥ Space with the ⌃⌥D fallback.
    public let fallbackShortcut: KeyShortcut?
    /// Whether the command appears in the menu bar menu.
    public let showsInMenu: Bool
    /// Where the page "Shortcuts" of Settings lists the command (spec `2026-12-23-settings-welcome`); the default
    /// lists it nowhere. Nothing reads it until that page exists.
    public let shortcutPlace: ShortcutPlace
    /// When set, the shell opens (or, when it is already open, closes) the panel in this plugin panel mode
    /// instead of calling `run`. Added in Phase 1, so a plugin can bind a global shortcut to its own mode.
    public let panelMode: PanelModeID?
    /// When set, the shortcut delivers both its key-down and its key-up here, synchronously and in order,
    /// instead of calling `run` (the menu still calls `run`). Added with dictation, so a plugin can tell a
    /// tap from a hold; the default is `nil`.
    public let onKeyEvent: (@MainActor @Sendable (KeyPhase) -> Void)?
    public let run: @MainActor @Sendable () async -> Void

    public init(
        id: String,
        title: LocalizedStringResource,
        symbolName: String? = nil,
        defaultShortcut: KeyShortcut? = nil,
        fallbackShortcut: KeyShortcut? = nil,
        showsInMenu: Bool = true,
        panelMode: PanelModeID? = nil,
        run: @escaping @MainActor @Sendable () async -> Void = {},
        onKeyEvent: (@MainActor @Sendable (KeyPhase) -> Void)? = nil,
        shortcutPlace: ShortcutPlace = .unlisted
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.defaultShortcut = defaultShortcut
        self.fallbackShortcut = fallbackShortcut
        self.showsInMenu = showsInMenu
        self.panelMode = panelMode
        self.onKeyEvent = onKeyEvent
        self.run = run
        self.shortcutPlace = shortcutPlace
    }
}

/// Where the page "Shortcuts" lists a command (`PluginCommand.shortcutPlace`).
public enum ShortcutPlace: Hashable, Sendable {
    /// Among the shortcuts that are always shown.
    case main
    /// Under "Less used".
    case lessUsed
    /// The command has its page: "Shortcuts" shows one row with a link to it, as for window layouts.
    case ownPage
    /// Not listed.
    case unlisted
}

/// The two halves of a global shortcut press.
public enum KeyPhase: Hashable, Sendable {
    case down
    case up
}

/// A filter of a list panel mode, chosen with Command-1 to Command-9 in the order given (for example the
/// clipboard's type filter). Added in Phase 2.
public struct PanelModeFilter: Identifiable, Sendable {
    public let id: String
    public let title: LocalizedStringResource
    public let symbolName: String

    public init(id: String, title: LocalizedStringResource, symbolName: String) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
    }
}

/// The results of a list panel mode. Unlike a `SearchSource`, a mode source answers alone, receives the
/// mode's filter, and its order is kept as is: the shell does not rank it and never reads or writes
/// `ranking.sqlite` for it. Added in Phase 2.
public protocol PanelModeSource: Sendable {
    /// Runs off the main actor and reacts to `Task` cancellation, like `SearchSource.search`.
    func search(_ query: NormalizedQuery, filter: PanelModeFilter.ID?, limit: Int) async throws -> [Candidate]

    /// Actions for a candidate: the first one runs on Return, the second on Command-Return, any other by
    /// its shortcut.
    func actions(for candidate: Candidate) -> [ResultAction]
}

extension PanelModeSource {
    public func actions(for candidate: Candidate) -> [ResultAction] { [] }
}

/// A custom panel mode with its own view (for example the clipboard list with a preview).
///
/// Two kinds exist. A **view mode** (`source == nil`) shows `makeView()` below the search field and
/// handles everything itself. A **list mode** (Phase 2) gives a `source`: the shell then draws the
/// search field, a result list driven by the keyboard table, the selected candidate's preview beside
/// it, the filters and the action footer, and `makeView()` becomes the status area above the list
/// (banners; an `EmptyView` when there is nothing to say).
public struct PanelMode: Identifiable, Sendable {
    public let id: PanelModeID
    public let title: LocalizedStringResource
    public let symbolName: String
    public let makeView: @MainActor @Sendable () -> AnyView
    /// The list mode's results. `nil` for a view mode. Added in Phase 2.
    public let source: (any PanelModeSource)?
    /// The list mode's filters, chosen with Command-1… in this order. Added in Phase 2.
    public let filters: [PanelModeFilter]
    /// The preview of the selected candidate, beside the list. Added in Phase 2.
    public let makePreview: (@MainActor @Sendable (Candidate) -> AnyView)?
    /// Shown instead of the list when an empty query (with no filter) finds nothing. Added in Phase 2.
    public let makeEmptyView: (@MainActor @Sendable () -> AnyView)?
    /// Called each time the panel opens in this mode, before the first search. Added in Phase 2.
    public let willOpen: (@MainActor @Sendable () -> Void)?

    public init(
        id: PanelModeID,
        title: LocalizedStringResource,
        symbolName: String,
        makeView: @escaping @MainActor @Sendable () -> AnyView
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.makeView = makeView
        self.source = nil
        self.filters = []
        self.makePreview = nil
        self.makeEmptyView = nil
        self.willOpen = nil
    }

    /// A list mode (added in Phase 2).
    public init(
        id: PanelModeID,
        title: LocalizedStringResource,
        symbolName: String,
        source: any PanelModeSource,
        filters: [PanelModeFilter] = [],
        makeStatus: @escaping @MainActor @Sendable () -> AnyView = { AnyView(EmptyView()) },
        makePreview: (@MainActor @Sendable (Candidate) -> AnyView)? = nil,
        makeEmptyView: (@MainActor @Sendable () -> AnyView)? = nil,
        willOpen: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.makeView = makeStatus
        self.source = source
        self.filters = filters
        self.makePreview = makePreview
        self.makeEmptyView = makeEmptyView
        self.willOpen = willOpen
    }

    /// Whether the shell draws the list (`source` is set).
    public var isListMode: Bool { source != nil }
}

/// What a first-launch step serves: one goal of the first-run onboarding ("Type what I say", "Write my meeting
/// notes"). An open set: a release may add a goal and never removes or renames one, and the shell compares goals
/// by raw value only (`BACKWARD_COMPATIBILITY.md` section 1). Added with the first-run onboarding (spec
/// `2026-11-24-first-run-onboarding`, step 3.1).
public struct OnboardingGoal: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }

    /// "Type what I say": dictation.
    public static let dictation: OnboardingGoal = "dictation"
    /// "Write my meeting notes": recording a meeting and writing its notes.
    public static let meetingNotes: OnboardingGoal = "meetingNotes"
}

/// One skippable first-launch step contributed by a plugin.
public struct OnboardingStep: Identifiable, Sendable {
    public let id: String
    public let title: LocalizedStringResource
    public let symbolName: String
    /// The explanatory line the welcome screen shows under the step's heading (prototype `shell-welcome-*`), so
    /// `makeView` draws only the step's controls. `nil` (the default) shows no line: the view brings its own
    /// text. Added with the welcome screen's single column (PR #52, step 6.6f).
    public let text: LocalizedStringResource?
    /// The goal this step serves, which decides for whom it is shown on the onboarding goal page. `nil` (the
    /// default) means every goal, like a step written before goals existed. Added with the first-run onboarding
    /// (step 3.1).
    public let goal: OnboardingGoal?
    /// The step's primary button when it should not follow the shell's own wording ("Next: <next step>"). `nil`
    /// (the default) lets the shell name the next step. Added with the first-run onboarding (step 3.1).
    public let primaryActionTitle: LocalizedStringResource?
    public let makeView: @MainActor @Sendable () -> AnyView

    public init(
        id: String,
        title: LocalizedStringResource,
        symbolName: String,
        text: LocalizedStringResource? = nil,
        goal: OnboardingGoal? = nil,
        primaryActionTitle: LocalizedStringResource? = nil,
        makeView: @escaping @MainActor @Sendable () -> AnyView
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.text = text
        self.goal = goal
        self.primaryActionTitle = primaryActionTitle
        self.makeView = makeView
    }
}

/// A system permission a plugin needs.
public enum Permission: String, Hashable, Sendable, CaseIterable {
    /// Accessibility, needed to post Command-V into the previous app.
    case accessibility
    /// Full Disk Access, needed to index protected folders without TCC prompts.
    case fullDiskAccess
    /// Reading the general pasteboard (pasteboard privacy, `NSPasteboard.accessBehavior`).
    case pasteboard
    /// Recording from the microphone. Added with dictation.
    case microphone
    /// Recording the system's audio output (a Core Audio process tap, "System Audio Recording" in
    /// Privacy & Security). macOS offers no way to read this permission's state, so `PermissionsReader`
    /// always answers `PermissionStatus.notDetermined` for it and a plugin finds out only when the tap
    /// fails to start. Added with meeting notes.
    case systemAudioRecording

    /// Whether `PermissionsReader` can read the permission's state. `false` for `.systemAudioRecording`, whose
    /// state macOS does not report. Added with the main window.
    public var isReadable: Bool { self != .systemAudioRecording }
}

/// What the host knows about a permission.
public enum PermissionStatus: Hashable, Sendable {
    case granted
    case denied
    /// The system has not asked yet, asks every time, or (`Permission.systemAudioRecording`) the state
    /// cannot be read at all. It is never a denial: nothing may block on it.
    case notDetermined
}

/// A line the panel shows above the search results while a plugin has something to say about them, for
/// example indexing progress or a missing permission. The panel asks for it on every search, so a plugin
/// calls `PluginContext.resultsChanged` when it changes. Added in Phase 3.
public struct SearchStatus: Identifiable, Sendable {
    public enum Style: Hashable, Sendable {
        /// Work in progress: an indeterminate progress bar beside the message.
        case progress
        /// Information with optional actions.
        case notice
    }

    public let id: String
    public let symbolName: String
    public let message: LocalizedStringResource
    public let style: Style
    public let actions: [SearchStatusAction]

    public init(
        id: String,
        symbolName: String,
        message: LocalizedStringResource,
        style: Style = .notice,
        actions: [SearchStatusAction] = []
    ) {
        self.id = id
        self.symbolName = symbolName
        self.message = message
        self.style = style
        self.actions = actions
    }
}

/// A button on a `SearchStatus` line. Added in Phase 3.
public struct SearchStatusAction: Identifiable, Sendable {
    public enum Kind: Sendable {
        /// Runs the closure; the panel stays open.
        case run(@MainActor @Sendable () -> Void)
        /// Hides the panel and opens the plugin's Settings pane.
        case openSettings
    }

    public let id: String
    public let title: LocalizedStringResource
    public let kind: Kind

    public init(id: String, title: LocalizedStringResource, kind: Kind) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}
