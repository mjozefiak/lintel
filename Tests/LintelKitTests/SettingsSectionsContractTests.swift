import Foundation
import SwiftUI
import Testing

@testable import LintelKit

/// A plugin written before the settings pages: none of the new members.
private final class BeforeSettingsPages: LintelPlugin {
    static let manifest = PluginManifest(id: "before", displayName: "Before", symbolName: "star", order: 1)

    init(context: PluginContext) {}
}

private func section(_ id: String, page: SettingsPageID, group: SettingsPageGroupID) -> SettingsSection {
    SettingsSection(id: id, page: page, group: group, order: 0, rows: []) { AnyView(EmptyView()) }
}

private final class TwoSections: LintelPlugin {
    static let manifest = PluginManifest(id: "two", displayName: "Two", symbolName: "star", order: 1)

    init(context: PluginContext) {}

    func settingsSections() -> [SettingsSection] {
        [
            section("two.first", page: .models, group: .speech),
            section("two.second", page: .meetings, group: .keeping),
        ]
    }
}

private final class NamesItsHome: LintelPlugin {
    static let manifest = PluginManifest(id: "home", displayName: "Home", symbolName: "star", order: 1)

    init(context: PluginContext) {}

    func settingsSections() -> [SettingsSection] {
        [section("home.first", page: .models, group: .speech)]
    }

    var settingsHomePage: SettingsPlace? { SettingsPlace(page: .meetings, group: .afterMeeting) }
}

/// LIN-147, step 2A: the contract of the settings pages is additive.
@MainActor
@Suite struct SettingsSectionsContractTests {
    @Test func aPluginWithoutTheNewMembersGivesNoSectionsAndNoHome() {
        let plugin: any LintelPlugin = BeforeSettingsPages(context: TestContext.make())
        #expect(plugin.settingsSections().isEmpty)
        #expect(plugin.settingsHomePage == nil)
        #expect(plugin.settingsPane() == nil)
    }

    @Test func theHomeIsThePageOfTheFirstSectionUnlessNamed() {
        let two: any LintelPlugin = TwoSections(context: TestContext.make())
        #expect(two.settingsSections().map(\.id) == ["two.first", "two.second"])
        #expect(two.settingsHomePage == SettingsPlace(page: .models))
        let home: any LintelPlugin = NamesItsHome(context: TestContext.make())
        #expect(home.settingsHomePage == SettingsPlace(page: .meetings, group: .afterMeeting))
    }

    @Test func aSectionAndARowKeepTheirDefaults() {
        let plain = section("two.first", page: .models, group: .speech)
        #expect(plain.title == nil)
        #expect(!plain.isMore)
        #expect(plain.onShow == nil)
        #expect(plain.place == SettingsPlace(page: .models, group: .speech))
        #expect(SettingsRowInfo(id: "two.row", title: "Row").otherWords.isEmpty)
    }

    @Test func aCommandIsListedNowhereUnlessItSaysSo() {
        let old = PluginCommand(id: "old", title: "Old") {}
        #expect(old.shortcutPlace == .unlisted)
        let new = PluginCommand(id: "new", title: "New", shortcutPlace: .lessUsed)
        #expect(new.shortcutPlace == .lessUsed)
    }

    @Test func thePagesAreAnOpenSetWithTheirRawValues() {
        #expect(
            [
                SettingsPageID.dictation, .meetings, .actions, .models, .general, .addOns,
            ].map(\.rawValue) == ["dictation", "meetings", "actions", "models", "general", "addOns"])
        #expect(SettingsPageID(rawValue: "somethingNew").rawValue == "somethingNew")
    }

    @Test func aRouteCarriesAPlaceAndNoPlugin() {
        let part = SettingsPlace(page: .general, group: .permissions)
        let route = WorkspaceRoute.showSettings(part)
        #expect(route.kind == WorkspaceRoute.Kind.showSettingsPlace)
        #expect(route.id == "general/permissions")
        #expect(route.settingsPlace == part)
        #expect(WorkspaceRoute.showSettings(SettingsPlace(page: .actions)).settingsPlace?.group == nil)
        // Another kind carries no place, and a badly formed id names none.
        #expect(WorkspaceRoute.showActionsSettings("meetings").settingsPlace == nil)
        for id in ["", "/", "a/", "a/b/c"] {
            #expect(WorkspaceRoute(kind: WorkspaceRoute.Kind.showSettingsPlace, id: id).settingsPlace == nil)
        }
    }
}
