import Foundation
import LintelKit
import Testing

@testable import LintelApp

/// The registry and the default global shortcuts of every registered plugin (a protected contract, see
/// BACKWARD_COMPATIBILITY.md §5): two defaults must never collide, and the shell's own must stay free.
@MainActor
@Suite struct DefaultShortcutTests {
    private func registeredCommands(
        _ plugins: [any LintelPlugin.Type] = PluginRegistry.all
    ) throws -> [(plugin: PluginID, command: PluginCommand)] {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost(plugins)
        return host.entries.flatMap { entry in entry.plugin.commands.map { (entry.manifest.id, $0) } }
    }

    @Test func theRegistryContainsMeetingsOnce() {
        let ids = PluginRegistry.all.map { $0.manifest.id }
        #expect(ids.filter { $0 == "meetings" }.count == 1)
        #expect(ids == ["apps", "files", "clipboard", "dictation", "meetings", "notes", "windows"])
    }

    @Test func meetingsIsOnForANewInstallAndStaysOffForAnOldOneThatNeverTurnedItOn() throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        #expect(env.makeHost(PluginRegistry.all).isEnabled("meetings"))
        let old = try TestEnvironment()
        defer { old.tearDown() }
        PluginDefaultsMigration.run(settings: old.settings, isExistingInstall: true)
        // An old install keeps Meetings off, so ⌃⌥M stays free for other apps there.
        #expect(old.makeHost(PluginRegistry.all).isEnabled("meetings") == false)
        #expect(try registeredCommands().contains { $0.command.id == "meetings.record" })
    }

    /// With voice notes' release flag on too, so that ⌃⌥N is checked before the release.
    @Test(arguments: [false, true]) func everyDefaultShortcutIsUnique(voiceNotes: Bool) throws {
        var owners: [HotkeyShortcut: String] = [
            .commandSpace: "shell main (preferred)",
            .controlOptionSpace: "shell main (fallback)",
        ]
        let commands = try registeredCommands(PluginRegistry.plugins(voiceNotes: voiceNotes))
        #expect(commands.contains { $0.command.id == "voicenotes.record" } == voiceNotes)
        let defaults = commands.compactMap { entry -> (String, HotkeyShortcut)? in
            guard let shortcut = entry.command.defaultShortcut else { return nil }
            let mapped = HotkeyShortcut(shortcut)
            #expect(mapped != nil, "\(entry.command.id) uses a key Lintel cannot map")
            return mapped.map { (entry.command.id, $0) }
        }
        #expect(!defaults.isEmpty)
        for (id, shortcut) in defaults {
            let previous = owners.updateValue(id, forKey: shortcut)
            #expect(previous == nil, "\(id) collides with \(previous ?? "?") on \(shortcut.displayString)")
        }
    }

    @Test func theKnownDefaultsAreStable() throws {
        let commands = try registeredCommands()
        func shortcut(of id: String) -> String? {
            commands.first { $0.command.id == id }?.command.defaultShortcut
                .flatMap(HotkeyShortcut.init)?.displayString
        }
        // Owner decision 7 of the onboarding spec: ⌥ Space for a command whose default was never applied.
        #expect(shortcut(of: "dictation.record") == "⌥Space")
        #expect(shortcut(of: "clipboard.history") == "⇧⌘V")
        #expect(shortcut(of: "meetings.record") == "⌃⌥M")
        #expect(shortcut(of: "windows.workspace.1") == "⌥1")
        #expect(shortcut(of: "windows.moveToWorkspace.9") == "⌥⇧9")
        #expect(shortcut(of: "windows.workspace.back") == "⌥⇥")
        #expect(shortcut(of: "windows.focus.left") == "⌥H")
        #expect(shortcut(of: "windows.focus.right") == "⌥L")
        #expect(shortcut(of: "windows.move.down") == "⌥⇧J")
        #expect(shortcut(of: "windows.resize.grow") == "⌥=")
        #expect(shortcut(of: "windows.resize.shrink") == "⌥-")
        // ⌥/ cycles the layout kind (registered with the zones phase).
        #expect(shortcut(of: "windows.toggleLayout") == "⌥/")
        #expect(shortcut(of: "windows.zones.zone.1") == nil)
    }

    /// A declared fallback is registered when its default is taken, so it must be as free as a default: it may not
    /// collide with another command's default, another command's fallback, or the shell's own shortcuts.
    @Test func everyDeclaredFallbackShortcutIsUnique() throws {
        var owners: [HotkeyShortcut: String] = [
            .commandSpace: "shell main (preferred)",
            .controlOptionSpace: "shell main (fallback)",
        ]
        let commands = try registeredCommands()
        for entry in commands {
            guard let mapped = entry.command.defaultShortcut.flatMap(HotkeyShortcut.init) else { continue }
            let previous = owners.updateValue(entry.command.id, forKey: mapped)
            #expect(previous == nil, "\(entry.command.id) collides with \(previous ?? "?") on \(mapped.displayString)")
        }
        var fallbacks = 0
        for entry in commands {
            guard let fallback = entry.command.fallbackShortcut else { continue }
            fallbacks += 1
            guard let mapped = HotkeyShortcut(fallback) else {
                Issue.record("\(entry.command.id) declares a fallback Lintel cannot map")
                continue
            }
            let previous = owners.updateValue("\(entry.command.id) (fallback)", forKey: mapped)
            #expect(
                previous == nil,
                "\(entry.command.id)'s fallback \(mapped.displayString) collides with \(previous ?? "?")")
        }
        #expect(fallbacks > 0, "no command declares a fallback, so this test checks nothing")
        let dictation = commands.first { $0.command.id == "dictation.record" }?.command
        #expect(dictation?.fallbackShortcut == KeyShortcut(key: "d", modifiers: [.control, .option]))
    }

    @Test func theMeetingCommandsAppearInTheMenuAndTheLibraryHasNoShortcut() throws {
        let commands = try registeredCommands().filter { $0.plugin == "meetings" }.map(\.command)
        let record = try #require(commands.first { $0.id == "meetings.record" })
        #expect(record.showsInMenu)
        #expect(record.panelMode == nil)
        let library = try #require(commands.first { $0.id == "meetings.library" })
        #expect(library.showsInMenu)
        #expect(library.panelMode == "meetings.library")
        #expect(library.defaultShortcut == nil)
    }
}
