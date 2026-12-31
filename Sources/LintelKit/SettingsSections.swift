import Foundation
import SwiftUI

/// A page of Settings (spec `2026-12-23-settings-welcome`, "The pages"). An open set like `SettingsGroup`: a new page
/// is a new static value, and a page the shell does not know puts its sections under Add-ons.
public struct SettingsPageID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let dictation = SettingsPageID(rawValue: "dictation")
    public static let meetings = SettingsPageID(rawValue: "meetings")
    public static let actions = SettingsPageID(rawValue: "actions")
    /// "Voice & models".
    public static let models = SettingsPageID(rawValue: "models")
    /// "General & privacy".
    public static let general = SettingsPageID(rawValue: "general")
    /// "Add-ons". The window stores this page as `features` (the id of the pane it replaces): the two are different
    /// things, this one says where a section belongs, `features` is what `app.mainWindow.settingsPane` holds.
    public static let addOns = SettingsPageID(rawValue: "addOns")
}

/// A group of a Settings page: the sections that name it make one card, or what the page draws in its place (the
/// sub-page of the vocabulary, the sheet of "Erase Data…"). An open set; a group the page does not know is a card of
/// its own. A raw value holds no `/` (a route carries it next to the page's).
public struct SettingsPageGroupID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Dictation: the shortcut and how the text is tidied.
    public static let dictate = SettingsPageGroupID(rawValue: "dictate")
    /// Dictation: the history.
    public static let history = SettingsPageGroupID(rawValue: "history")
    /// Dictation: the vocabulary, a sub-page.
    public static let vocabulary = SettingsPageGroupID(rawValue: "vocabulary")
    /// Meetings & notes: recording.
    public static let recording = SettingsPageGroupID(rawValue: "recording")
    /// Meetings & notes: after the meeting.
    public static let afterMeeting = SettingsPageGroupID(rawValue: "afterMeeting")
    /// Meetings & notes: what is kept.
    public static let keeping = SettingsPageGroupID(rawValue: "keeping")
    /// Voice & models: the microphone and the languages.
    public static let input = SettingsPageGroupID(rawValue: "input")
    /// Voice & models: the speech models.
    public static let speech = SettingsPageGroupID(rawValue: "speech")
    /// Voice & models: the text models.
    public static let textModel = SettingsPageGroupID(rawValue: "textModel")
    /// General & privacy: the permissions.
    public static let permissions = SettingsPageGroupID(rawValue: "permissions")
    /// General & privacy: export and erasing.
    public static let yourData = SettingsPageGroupID(rawValue: "yourData")
    /// General & privacy: the lines of the "Erase Data…" sheet.
    public static let eraseData = SettingsPageGroupID(rawValue: "eraseData")
    /// General & privacy: updates.
    public static let updates = SettingsPageGroupID(rawValue: "updates")
}

/// A place in Settings: a page and, when it is a part of the page, its group.
public struct SettingsPlace: Hashable, Sendable {
    public let page: SettingsPageID
    public let group: SettingsPageGroupID?

    public init(page: SettingsPageID, group: SettingsPageGroupID? = nil) {
        self.page = page
        self.group = group
    }
}

/// One setting of a section, as search names it.
public struct SettingsRowInfo: Identifiable, Sendable {
    /// Unique over all plugins, so it starts with the plugin's id (`dictation.shortcut`). Not stored anywhere.
    public let id: String
    /// The row's title as it is shown.
    public let title: LocalizedStringResource
    /// Other words a person may search for.
    public let otherWords: [LocalizedStringResource]

    public init(id: String, title: LocalizedStringResource, otherWords: [LocalizedStringResource] = []) {
        self.id = id
        self.title = title
        self.otherWords = otherWords
    }
}

/// A part of a Settings page that a plugin gives (`LintelPlugin.settingsSections()`).
///
/// `makeView` draws **rows only**, without a `Section`, a heading or a card: the page draws the card, the title and
/// "More options", because one card can hold rows of two plugins. A section with its own cards (the vocabulary) says
/// so by having a group the page draws as it is.
///
/// Building a section is free of effects: it may happen while the plugin is inactive or `failed`, so it opens no store
/// and no Keychain item, starts nothing and downloads nothing, like `settingsPane()`. So does drawing `makeView` of an
/// inactive plugin.
public struct SettingsSection: Identifiable, Sendable {
    /// Unique over all plugins, so it starts with the plugin's id (`dictation.shortcut`). Not stored anywhere.
    public let id: String
    public let page: SettingsPageID
    public let group: SettingsPageGroupID
    /// The place inside the group, lower first. Equal orders are decided by `id`, so a page never depends on the order
    /// of the plugins.
    public let order: Int
    /// A heading for the section's card, or `nil` when the page names the group itself.
    public let title: LocalizedStringResource?
    /// Under "More options".
    public let isMore: Bool
    /// Every setting the view can show, also the ones it shows only in some states.
    public let rows: [SettingsRowInfo]
    /// The work a shown page starts, or `nil`. All sections of one plugin give the same work (the plugin's whole
    /// refresh): a page runs one of them, once for each time it is opened, and only while the plugin is active. It is
    /// cancelled when the page is left.
    public let onShow: (@MainActor @Sendable () async -> Void)?
    public let makeView: @MainActor @Sendable () -> AnyView

    public init(
        id: String,
        page: SettingsPageID,
        group: SettingsPageGroupID,
        order: Int,
        title: LocalizedStringResource? = nil,
        isMore: Bool = false,
        rows: [SettingsRowInfo],
        onShow: (@MainActor @Sendable () async -> Void)? = nil,
        makeView: @escaping @MainActor @Sendable () -> AnyView
    ) {
        self.id = id
        self.page = page
        self.group = group
        self.order = order
        self.title = title
        self.isMore = isMore
        self.rows = rows
        self.onShow = onShow
        self.makeView = makeView
    }

    public var place: SettingsPlace { SettingsPlace(page: page, group: group) }
}

extension WorkspaceRoute.Kind {
    /// Opens Settings at a place (`WorkspaceRoute.showSettings`), so a caller names no plugin. Nothing sends or handles
    /// it until the pages exist.
    public static let showSettingsPlace = "showSettingsPlace"
}

extension WorkspaceRoute {
    /// Opens Settings at `place`.
    public static func showSettings(_ place: SettingsPlace) -> WorkspaceRoute {
        let id = [place.page.rawValue, place.group?.rawValue].compactMap { $0 }.joined(separator: "/")
        return WorkspaceRoute(kind: Kind.showSettingsPlace, id: id)
    }

    /// The place of a `showSettingsPlace` route; `nil` for every other route and for an id that is not `page` or
    /// `page/group`.
    public var settingsPlace: SettingsPlace? {
        guard kind == Kind.showSettingsPlace else { return nil }
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return SettingsPlace(
            page: SettingsPageID(rawValue: parts[0]),
            group: parts.count == 2 ? SettingsPageGroupID(rawValue: parts[1]) : nil)
    }
}
