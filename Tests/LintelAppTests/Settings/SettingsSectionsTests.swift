import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp

/// The sections the real plugins give (LIN-147, step 2A): no row of a pane is lost or doubled between the pane and
/// its sections, every setting is named for search, and the pages made of them are the ones the specification names.
@MainActor
@Suite("Settings sections", .serialized)
struct SettingsSectionsTests {
    nonisolated static let split = ["dictation", "meetings", "notes"]

    /// Rows of a split pane that no section draws: the system audio test stands with its permission
    /// (`permissionAccessory`).
    static let onNoSection: Set<String> = ["meetings.systemAudio"]

    private struct Plugin {
        let env: TestEnvironment
        let pane: AnyView
        let sections: [SettingsSection]
    }

    /// The inactive real plugin `id` with the settings of `state`.
    private func plugin(_ id: String, _ state: String) throws -> Plugin {
        let env = try TestEnvironment()
        for (key, value) in SettingsRowStates.all[state] ?? [:] {
            env.settings.setValue(value, forKey: key)
        }
        let host = env.makeHost(PluginRegistry.all)
        let pane = try #require(host.settingsPanes().first { $0.id == id }).view
        let entry = try #require(host.entries.first { $0.manifest.id.rawValue == id })
        return Plugin(env: env, pane: pane, sections: entry.plugin.settingsSections())
    }

    /// What stands first in a section drawn alone, so that one which draws nothing in this state is still read.
    private static let marker = "lintel-probe"

    /// Everything a person reads or presses in a view with its folds open, each name as often as it stands there.
    private func names(of view: some View) async -> [String] {
        var last: [String] = []
        var same = 0
        let read = await PaneAccessibility.read(view, height: 2_600, opensFolds: true) { read in
            same = read.names == last ? same + 1 : 0
            last = read.names
            return !read.names.isEmpty && same >= 3
        }
        return read.names.filter { $0 != Self.marker }
    }

    private struct Drawn {
        let pane: [String]
        let sections: [(id: String, rows: [SettingsRowInfo], names: [String])]
    }

    /// Both tests read the same windows, and each window is read once: reading one holds the main actor, which the
    /// whole test run shares.
    private static var read: [String: Drawn] = [:]

    private func drawn(_ id: String, _ state: String) async throws -> Drawn {
        if let drawn = Self.read["\(id)/\(state)"] { return drawn }
        let plugin = try plugin(id, state)
        defer { plugin.env.tearDown() }
        let pane = await names(of: plugin.pane)
        var sections: [(id: String, rows: [SettingsRowInfo], names: [String])] = []
        for section in plugin.sections {
            let alone = SettingsPane {
                Text(verbatim: Self.marker)
                section.makeView()
            }
            sections.append((section.id, section.rows, await names(of: alone)))
        }
        let drawn = Drawn(pane: pane, sections: sections)
        Self.read["\(id)/\(state)"] = drawn
        return drawn
    }

    /// What `names` holds more often than `other`.
    private func extra(_ names: [String], over other: [String]) -> [String] {
        var left = other.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return names.filter { name in
            guard let count = left[name], count > 0 else { return true }
            left[name] = count - 1
            return false
        }
    }

    /// The pane's own headings, footers and fold, and the one row no section has.
    private static let paneOnly: Set<String> = [
        "Basics", "Advanced", "History", "Privacy and data", "Data", "Speaker names",
    ]
    private static let systemAudioNames: Set<String> = ["Test System Audio", "Test (system audio)"]
    /// The Actions card of Meetings stays on today's pane and has no section yet (`settingsSections()`): its names,
    /// each as often as it stands there, so that any other name only the pane has still fails.
    private static let cardWithoutSection: [String: [String]] = [
        "meetings": [
            "Actions", "Find actions after each meeting", "Find actions after each meeting",
            "Lintel prepares emails and events from what was agreed. Lintel carries out none of them until you "
                + "approve it. Tasks stay in your notes. Needs notes.",
        ]
    ]

    @Test(arguments: split)
    func thePaneHasTheRowsOfItsSections(_ id: String) async throws {
        for state in SettingsRowStates.all.keys.sorted() {
            let page = try await drawn(id, state)
            // A section drawn alone brings no "Data" or fold heading; only the rows are compared.
            let drawn = page.sections.flatMap(\.names).filter { !Self.paneOnly.contains($0) }
            let expected = page.pane.filter {
                !Self.paneOnly.contains($0) && !Self.systemAudioNames.contains($0)
            }
            let onlyOnPane = extra(expected, over: drawn)
            let card = Self.cardWithoutSection[id] ?? []
            #expect(extra(onlyOnPane, over: card) == [], "\(id), \(state): only on the pane")
            #expect(extra(card, over: onlyOnPane) == [], "\(id), \(state): gone from the Actions card")
            #expect(extra(drawn, over: expected) == [], "\(id), \(state): only in a section")
        }
    }

    /// Each listed row of a split pane is drawn by exactly one section, and that section names it.
    @Test(arguments: split)
    func everySectionRowIsNamed(_ id: String) async throws {
        for state in SettingsRowStates.all.keys.sorted() {
            let page = try await drawn(id, state)
            let listed = (SettingsRowList.panes[id] ?? []).filter {
                ($0.states?.contains(state) ?? true) && !Self.onNoSection.contains($0.id)
            }
            for row in listed {
                let owners = page.sections.filter { section in section.rows.contains { $0.id == row.id } }
                #expect(owners.map(\.id).count == 1, "\(row.id) is named by \(owners.map(\.id))")
                for owner in owners {
                    let info = owner.rows.first { $0.id == row.id }
                    #expect(info.map { String(localized: $0.title) } == row.title, "\(row.id)")
                    #expect(row.isShown(by: owner.names), "\(row.id), \(state): \(owner.names)")
                }
            }
        }
    }

    @Test func theRealPluginsMakeTheSpecifiedPages() throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let given = env.makeHost(PluginRegistry.all).settingsPagesPlugins()
        let sections = given.flatMap(\.sections)
        #expect(Set(sections.map(\.id)).count == sections.count)
        let rows = sections.flatMap(\.rows)
        #expect(Set(rows.map(\.id)).count == rows.count)
        for plugin in given {
            #expect(plugin.sections.allSatisfy { $0.id.hasPrefix("\(plugin.id).") }, "\(plugin.id)")
            #expect(
                plugin.sections.flatMap(\.rows).allSatisfy { $0.id.hasPrefix("\(plugin.id).") }, "\(plugin.id)")
        }

        let pages = SettingsPages(plugins: given)
        #expect(pages.pages.map(\.id) == [.dictation, .meetings, .models, .general, .addOns])
        #expect(pages.addOns.map(\.id) == ["apps", "files", "clipboard", "windows"])
        #expect(pages.destination(for: "dictation") == .page(SettingsPlace(page: .dictation)))
        #expect(pages.destination(for: "meetings") == .page(SettingsPlace(page: .meetings)))
        #expect(
            pages.destination(for: "notes") == .page(SettingsPlace(page: .meetings, group: .afterMeeting)))
        #expect(pages.destination(for: "apps") == .addOn("apps"))

        func ids(_ page: SettingsPageID, more: Bool) -> [String] {
            (pages.page(page)?.groups ?? []).flatMap(\.sections).filter { $0.isMore == more }.map(\.id)
        }
        // The specification's table "Where today's settings go".
        #expect(
            ids(.dictation, more: false)
                == [
                    "dictation.shortcut", "dictation.tidyUp", "dictation.vocabulary", "dictation.history",
                    // With the Start screen, released 2026-12-28.
                    "dictation.numbers",
                ])
        #expect(ids(.dictation, more: true) == ["dictation.historyLimit", "dictation.restoreClipboard"])
        #expect(
            ids(.meetings, more: false) == [
                "meetings.shortcut", "meetings.suggest", "meetings.yourName", "meetings.writeNotes",
                "meetings.retention", "meetings.keepRecordings",
            ])
        #expect(
            ids(.meetings, more: true) == [
                "meetings.reminder", "meetings.names", "meetings.suggestionApps", "notes.wrapLines",
                "meetings.diagnostics",
            ])
        #expect(
            ids(.models, more: false) == [
                "dictation.inputDevice", "meetings.inputDevice", "dictation.languages", "meetings.languages",
                "dictation.speechModel", "meetings.speechModel", "dictation.textModel", "meetings.notesWriter",
                "notes.model",
            ])
        #expect(
            ids(.general, more: false)
                == ["notes.export", "notes.erase", "dictation.clearHistory", "meetings.erase"])
    }
}
