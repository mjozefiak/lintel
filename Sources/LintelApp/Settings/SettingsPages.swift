import LintelKit

extension SettingsPageID {
    /// "Shortcuts": the shell's own page. No plugin gives it sections; its rows come from the plugins' commands.
    static let shortcuts = SettingsPageID(rawValue: "shortcuts")
}

/// The pages of Settings as data (spec `2026-12-23-settings-welcome`, "The pages" and "Links and stored ids"): made
/// from the plugins' sections and the shell's own. Pure, and no plugin id stands in it. Nothing draws from it until
/// the pages replace the panes.
struct SettingsPages {
    /// What a plugin gives (`PluginHost.settingsPagesPlugins()`), whether it is on or not.
    struct Plugin {
        let id: String
        var order = 0
        var sections: [SettingsSection] = []
        var home: SettingsPlace?
        var hasPane = false
        var canBeDisabled = true
    }

    /// One card of a page, or what the page draws in its place.
    struct Group {
        let id: SettingsPageGroupID
        let sections: [SettingsSection]
    }

    struct Page {
        let id: SettingsPageID
        let groups: [Group]
    }

    /// A row of "Add-ons": its pane as a sub-page, or only its switch.
    struct AddOn: Equatable {
        let id: String
        let hasPage: Bool
    }

    /// Where a stored id or a link leads.
    enum Destination: Equatable {
        case page(SettingsPlace)
        /// The sub-page of an add-on, by the plugin's id.
        case addOn(String)
    }

    /// The pages in their order, in the sidebar's blocks: a hairline stands between the first two, and "Add-ons" is
    /// at the bottom.
    private static let blocks: [[SettingsPageID]] = [
        [.dictation, .meetings, .actions], [.models, .shortcuts, .general], [.addOns],
    ]

    /// The groups in their order on a page; a group that is not here follows them, by its name.
    private static let groupOrder: [SettingsPageGroupID] = [
        .dictate, .vocabulary, .history, .recording, .afterMeeting, .keeping, .input, .speech, .textModel,
        .permissions, .yourData, .eraseData, .updates,
    ]

    /// The id `app.mainWindow.settingsPane` holds for "Add-ons": the pane it replaces.
    private static let addOnsStoredID = "features"

    /// The ids of panes that are no page's name (`app.mainWindow.settingsPane`, `--qa-settings`,
    /// `PluginContext.openSettings`).
    private static let oldPanes: [String: SettingsPlace] = [
        "permissions": SettingsPlace(page: .general, group: .permissions),
        "advanced": SettingsPlace(page: .general, group: .updates),
        addOnsStoredID: SettingsPlace(page: .addOns),
    ]

    /// Only the pages that have something to show.
    let pages: [Page]
    let addOns: [AddOn]
    private let plugins: [Plugin]

    /// - Parameter shell: the sections the shell itself gives.
    init(plugins: [Plugin], shell: [SettingsSection] = []) {
        self.plugins = plugins
        addOns =
            plugins
            .filter { $0.sections.isEmpty && ($0.hasPane || $0.canBeDisabled) }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
            .map { AddOn(id: $0.id, hasPage: $0.hasPane) }
        let all = shell + plugins.flatMap(\.sections)
        let byPage = Dictionary(grouping: all) { Self.shown($0.page) }
        let hasAddOns = !addOns.isEmpty
        pages = Self.blocks.joined().compactMap { id in
            let sections = byPage[id] ?? []
            guard !sections.isEmpty || (id == .addOns && hasAddOns) else { return nil }
            return Page(id: id, groups: Self.groups(of: sections))
        }
    }

    /// The sidebar's rows, block by block; a block with no page is left out.
    var sidebar: [[SettingsPageID]] {
        Self.blocks.map { $0.filter(exists) }.filter { !$0.isEmpty }
    }

    func page(_ id: SettingsPageID) -> Page? {
        pages.first { $0.id == id }
    }

    /// The page `id` with its work: of each plugin the `onShow` of its first section there that has one, in the
    /// order of the page.
    func shownPage(_ id: SettingsPageID) -> SettingsPageWork.Page {
        var seen: Set<String> = []
        var work: [SettingsPageWork.PluginWork] = []
        for section in (page(id)?.groups ?? []).flatMap(\.sections) {
            guard let onShow = section.onShow,
                let plugin = plugins.first(where: { $0.sections.contains { $0.id == section.id } })?.id,
                seen.insert(plugin).inserted
            else { continue }
            work.append(SettingsPageWork.PluginWork(plugin: plugin, onShow: onShow))
        }
        return SettingsPageWork.Page(id: id, work: work)
    }

    /// The id the window stores for a page.
    static func storedID(of page: SettingsPageID) -> String {
        page == .addOns ? addOnsStoredID : page.rawValue
    }

    /// Where a stored id or a link leads, or `nil` for an id that leads nowhere: a link then opens General, and a
    /// stored one the first section of the window, as today.
    func destination(for id: String) -> Destination? {
        if let plugin = plugins.first(where: { $0.id == id }) {
            guard let first = plugin.sections.first else { return plugin.hasPane ? .addOn(id) : nil }
            // A home on a page that does not exist gives way to the page of the first section.
            if let home = plugin.home, exists(Self.shown(home.page)) {
                return .page(SettingsPlace(page: Self.shown(home.page), group: home.group))
            }
            return .page(SettingsPlace(page: Self.shown(first.page)))
        }
        if let place = Self.oldPanes[id] {
            return exists(place.page) ? .page(place) : nil
        }
        let page = SettingsPageID(rawValue: id)
        // `addOns` is no stored id: the window stores that page as `features`.
        return page != .addOns && exists(page) ? .page(SettingsPlace(page: page)) : nil
    }

    private func exists(_ id: SettingsPageID) -> Bool {
        pages.contains { $0.id == id }
    }

    /// A page the shell does not know puts its sections under "Add-ons".
    private static func shown(_ page: SettingsPageID) -> SettingsPageID {
        blocks.joined().contains(page) ? page : .addOns
    }

    private static func groups(of sections: [SettingsSection]) -> [Group] {
        func place(_ group: SettingsPageGroupID) -> (Int, String) {
            (groupOrder.firstIndex(of: group) ?? groupOrder.count, group.rawValue)
        }
        return Dictionary(grouping: sections, by: \.group)
            .sorted { place($0.key) < place($1.key) }
            .map { Group(id: $0.key, sections: $0.value.sorted { ($0.order, $0.id) < ($1.order, $1.id) }) }
    }
}
