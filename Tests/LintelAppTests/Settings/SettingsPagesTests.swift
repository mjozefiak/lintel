import Foundation
import LintelKit
import SwiftUI
import Testing

@testable import LintelApp

private func section(
    _ id: String, _ page: SettingsPageID, _ group: SettingsPageGroupID, order: Int = 0,
    onShow: (@MainActor @Sendable () async -> Void)? = nil
) -> SettingsSection {
    SettingsSection(id: id, page: page, group: group, order: order, rows: [], onShow: onShow) {
        AnyView(EmptyView())
    }
}

/// Invented plugins that give what the real ones will, so the test knows the model without them.
private let plugins: [SettingsPages.Plugin] = [
    .init(
        id: "apps", order: 10, hasPane: true),
    .init(id: "files", order: 20, hasPane: true),
    .init(id: "clipboard", order: 30, hasPane: true),
    .init(
        id: "dictation", order: 40,
        sections: [
            section("dictation.shortcut", .dictation, .dictate),
            section("dictation.speech", .models, .speech),
        ], hasPane: true),
    .init(
        id: "meetings", order: 50,
        sections: [
            section("meetings.shortcut", .meetings, .recording),
            section("meetings.writeNotes", .meetings, .afterMeeting),
        ], hasPane: true),
    .init(
        id: "notes", order: 5,
        sections: [
            section("notes.model", .models, .textModel),
            section("notes.wrap", .meetings, .afterMeeting, order: 1),
            section("notes.erase", .general, .eraseData),
        ], home: SettingsPlace(page: .meetings, group: .afterMeeting), hasPane: true, canBeDisabled: false),
    .init(id: "windows", order: 60, hasPane: true),
]

private let shell = [
    section("shell.login", .general, .dictate),
    section("shell.permissions", .general, .permissions),
    section("shell.updates", .general, .updates),
]

private let pages = SettingsPages(plugins: plugins, shell: shell)

@Suite struct SettingsPagesTests {
    /// Every id a pane had (`app.mainWindow.settingsPane`, `--qa-settings`, `PluginContext.openSettings`) leads to a
    /// page and a place.
    @Test(arguments: [
        ("general", SettingsPages.Destination.page(SettingsPlace(page: .general))),
        ("features", .page(SettingsPlace(page: .addOns))),
        ("permissions", .page(SettingsPlace(page: .general, group: .permissions))),
        ("advanced", .page(SettingsPlace(page: .general, group: .updates))),
        ("models", .page(SettingsPlace(page: .models))),
        ("apps", .addOn("apps")),
        ("files", .addOn("files")),
        ("clipboard", .addOn("clipboard")),
        ("windows", .addOn("windows")),
        ("dictation", .page(SettingsPlace(page: .dictation))),
        ("meetings", .page(SettingsPlace(page: .meetings))),
        ("notes", .page(SettingsPlace(page: .meetings, group: .afterMeeting))),
    ])
    func everyKnownIDHasItsPage(_ id: String, _ destination: SettingsPages.Destination) {
        #expect(pages.destination(for: id) == destination)
    }

    @Test func anUnknownIDAndAnUnknownPage() {
        #expect(pages.destination(for: "nothing") == nil)
        #expect(pages.destination(for: "") == nil)
        // The contract's name of "Add-ons" is not what the window stores.
        #expect(pages.destination(for: "addOns") == nil)
        #expect(SettingsPages.storedID(of: .addOns) == "features")
        #expect(SettingsPages.storedID(of: .meetings) == "meetings")

        // A page the shell does not know puts its sections under "Add-ons", and so does a link to its plugin.
        let other = SettingsPages(plugins: [
            .init(id: "later", sections: [section("later.row", SettingsPageID(rawValue: "later"), .dictate)])
        ])
        #expect(other.pages.map(\.id) == [.addOns])
        #expect(other.page(.addOns)?.groups.flatMap(\.sections).map(\.id) == ["later.row"])
        #expect(other.destination(for: "later") == .page(SettingsPlace(page: .addOns)))
    }

    @Test func aPageWithoutSectionsDoesNotExist() {
        #expect(pages.pages.map(\.id) == [.dictation, .meetings, .models, .general, .addOns])
        // No section of Actions, so no page and no link to it; "Shortcuts" appears with the shell's section.
        #expect(pages.page(.actions) == nil)
        #expect(pages.destination(for: "actions") == nil)
        #expect(pages.sidebar == [[.dictation, .meetings], [.models, .general], [.addOns]])
        let all = SettingsPages(
            plugins: plugins + [.init(id: "later", sections: [section("later.row", .actions, .dictate)])],
            shell: shell + [section("shell.shortcuts", .shortcuts, .dictate)])
        #expect(all.sidebar == [[.dictation, .meetings, .actions], [.models, .shortcuts, .general], [.addOns]])
        #expect(SettingsPages(plugins: []).sidebar.isEmpty)
    }

    /// A home on a page that does not exist gives way to the page of the first section.
    @Test func aHomeOnAMissingPageGivesWayToTheFirstSection() {
        let lost = SettingsPages(plugins: [
            .init(
                id: "lost", sections: [section("lost.row", .models, .speech)],
                home: SettingsPlace(page: .actions, group: .dictate))
        ])
        #expect(lost.destination(for: "lost") == .page(SettingsPlace(page: .models)))
    }

    @Test func addOnsListsThePluginsWithoutSections() {
        #expect(
            pages.addOns.map(\.id) == ["apps", "files", "clipboard", "windows"])
        #expect(pages.addOns.allSatisfy { $0.hasPage })
        let bare = SettingsPages(plugins: [
            .init(id: "switchOnly", order: 2),
            .init(id: "nothing", order: 1, canBeDisabled: false),
            .init(id: "fixed", order: 3, hasPane: true, canBeDisabled: false),
        ])
        #expect(
            bare.addOns == [.init(id: "switchOnly", hasPage: false), .init(id: "fixed", hasPage: true)])
        #expect(bare.pages.map(\.id) == [.addOns])
        // A switch alone is no page to open.
        #expect(bare.destination(for: "switchOnly") == nil)
    }

    @Test func theOrderDoesNotDependOnTheOrderOfPlugins() {
        let tied = [
            SettingsPages.Plugin(id: "b", sections: [section("b.row", .general, .yourData)]),
            SettingsPages.Plugin(id: "a", sections: [section("a.row", .general, .yourData)]),
        ]
        for list in [plugins + tied, (plugins + tied).reversed()] {
            let model = SettingsPages(plugins: list, shell: shell)
            #expect(model.addOns.map(\.id) == ["apps", "files", "clipboard", "windows"])
            #expect(
                model.page(.general)?.groups.map(\.id) == [.dictate, .permissions, .yourData, .eraseData, .updates])
            #expect(
                model.page(.general)?.groups.first { $0.id == .yourData }?.sections.map(\.id) == ["a.row", "b.row"])
            #expect(
                model.page(.meetings)?.groups.first { $0.id == .afterMeeting }?.sections.map(\.id)
                    == ["meetings.writeNotes", "notes.wrap"])
        }
    }

    /// The model is made of what the plugins give: no plugin id stands in its code.
    @MainActor @Test func noPluginIDStandsInTheModel() throws {
        let settings = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/LintelApp/Settings")
        let ids = Set(PluginRegistry.all.map { $0.manifest.id.rawValue }).union(["voicenotes"])
        #expect(ids.count > 5)
        for file in ["SettingsPages.swift", "SettingsPageWork.swift"] {
            let source = try String(contentsOf: settings.appending(path: file), encoding: .utf8)
            for id in ids {
                #expect(!source.contains("\"\(id)\""), "\(file) names the plugin \(id)")
            }
        }
    }
}
