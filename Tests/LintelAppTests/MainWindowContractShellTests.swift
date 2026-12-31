import AppKit
import Foundation
import LintelKit
import LintelSpeech
import LintelTestWindows
import SwiftUI
import Synchronization
import Testing

@testable import LintelApp

/// A keychain that counts every call and stores nothing.
nonisolated final class CountingKeychain: KeychainClient {
    private let calls = Mutex(0)

    var callCount: Int { calls.withLock { $0 } }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        calls.withLock { $0 += 1 }
        throw KeychainError.itemNotFound
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        calls.withLock { $0 += 1 }
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        calls.withLock { $0 += 1 }
        throw KeychainError.itemNotFound
    }
}

/// Always enabled: the user cannot switch it off.
final class PinnedPlugin: LintelPlugin {
    static let manifest = PluginManifest(
        id: "pinned", displayName: "Pinned", symbolName: "pin", order: 1, defaultEnabled: false,
        canBeDisabled: false)

    init(context: PluginContext) {}
}

/// Has a Settings pane, to check which host lists it while it is off.
final class PanePlugin: LintelPlugin {
    static let manifest = PluginManifest(
        id: "pane", displayName: "Pane", symbolName: "gear", order: 2, defaultEnabled: false)

    init(context: PluginContext) {}

    func settingsPane() -> AnyView? { AnyView(Text(verbatim: "Pane")) }
}

/// Spec `2026-11-04-lintel-main-window`, step 1.1: `canBeDisabled`, the panes of inactive plugins and the
/// `settingsPane()` rule.
@Suite struct MainWindowContractShellTests {
    let env: TestEnvironment

    init() throws {
        env = try TestEnvironment()
    }

    @Test func aPluginThatCannotBeDisabledIgnoresAStoredFalse() async {
        defer { env.tearDown() }
        env.settings.setValue(.bool(false), forKey: "plugins.pinned.enabled")
        let host = env.makeHost([PinnedPlugin.self])

        #expect(host.isEnabled("pinned"))
        await host.start()
        #expect(host.state(of: "pinned")?.isActive == true)

        await host.setEnabled(false, for: "pinned")
        #expect(host.state(of: "pinned")?.isActive == true)
        #expect(host.isEnabled("pinned"))
        // The no-op writes nothing: the stored value stays as it was.
        #expect(env.settings.value(forKey: "plugins.pinned.enabled") == .bool(false))
    }

    @Test func thePanesOfInactivePluginsAreListedDimmed() async {
        defer { env.tearDown() }
        let host = env.makeHost([PanePlugin.self])
        await host.start()

        let panes = host.settingsPanes()
        #expect(panes.map(\.id) == ["pane"])
        #expect(panes.first?.isActive == false)

        await host.setEnabled(true, for: "pane")
        #expect(host.settingsPanes().map(\.id) == ["pane"])
        #expect(host.settingsPanes().first?.isActive == true)
    }
}

/// Every registered plugin: its Settings pane can be built and drawn while the plugin is off without touching
/// the Keychain or its `Plugins/<id>/` folder (`BACKWARD_COMPATIBILITY.md` section 1).
@Suite struct InactiveSettingsPaneTests {
    nonisolated static let pluginIDs = ["apps", "files", "clipboard", "dictation", "meetings", "notes", "windows"]

    @Test func theListCoversEveryRegisteredPlugin() {
        let registered = PluginRegistry.all.map { $0.manifest.id.rawValue }.sorted()
        #expect(registered == Self.pluginIDs.sorted())
    }

    @Test func registeredPluginsUseTheNewDefaultsAndTheirGroups() throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost(PluginRegistry.all)
        let groups = Dictionary(uniqueKeysWithValues: host.entries.map { ($0.manifest.id, $0.manifest.settingsGroup) })
        #expect(groups["apps"] == .search)
        #expect(groups["files"] == .search)
        #expect(groups["clipboard"] == .search)
        #expect(groups["dictation"] == .voice)
        #expect(groups["meetings"] == .voice)
        #expect(groups["windows"] == .lintel)
        // Owner decision 6.6b: the one-line descriptions of prototype `set-features`, word for word.
        let summaries = Dictionary(
            uniqueKeysWithValues: host.entries.map {
                ($0.manifest.id, $0.manifest.summary.map { String(localized: $0) })
            })
        #expect(summaries["apps"] == "Find and open apps.")
        #expect(summaries["files"] == "Find files by name.")
        #expect(summaries["clipboard"] == "Paste from history.")
        #expect(summaries["dictation"] == "Speak instead of typing.")
        #expect(summaries["meetings"] == "Record meetings, keep notes.")
        // Owner decision 6.6d: the Settings names of prototype `set-*` (sidebar and pane titles); the launcher keeps
        // its headings through `resultsTitle`.
        #expect(
            host.entries.map { String(localized: $0.manifest.displayName) } == [
                "Notes", "Apps", "Files", "Clipboard", "Dictation", "Meetings", "Window Management",
            ])
        let results = Dictionary(
            uniqueKeysWithValues: host.entries.map { ($0.manifest.id, String(localized: $0.manifest.resultsTitle)) })
        #expect(results["apps"] == "Applications")
        #expect(results["files"] == "Files")
        #expect(results["clipboard"] == "Clipboard History")
        #expect(results["dictation"] == "Dictation")
        #expect(results["meetings"] == "Meetings")
        #expect(results["notes"] == "Notes")
        #expect(
            host.settingsPanes().map(\.title) == [
                "Notes", "Apps", "Files", "Clipboard", "Dictation", "Meetings", "Window Management",
            ])
        for entry in host.entries {
            let plugin = entry.plugin
            let sections = plugin.workspaceSections.count
            let hasStatus = plugin.settingsStatus != nil
            let kinds = plugin.modelUsage.map(\.kind)
            // Notes (step 7.1) is the one plugin that cannot be switched off and the one with workspace sections: Start
            // (released 2026-12-28) and Notes.
            #expect(entry.manifest.canBeDisabled == (entry.manifest.id != "notes"))
            #expect(sections == (entry.manifest.id == "notes" ? 2 : 0))
            // Step 4.3: Files always has a banner ("Indexing hasn’t started" before the first scan); step 5.1:
            // Dictation too (the speech model, the microphone, else Ready); step 5.2: Meetings too.
            #expect(hasStatus == ["files", "dictation", "meetings", "windows"].contains(entry.manifest.id))
            // Step 3.2: the voice plugins declare their models; the others none.
            switch entry.manifest.id {
            case "dictation": #expect(kinds == [.speech, .llm])
            case "meetings":
                // The shipped plugin on this Mac: the actions model stands first exactly where this Mac can run it.
                let actions = LLMModelCatalog.actionsModel
                let runsActions = ProcessInfo.processInfo.physicalMemory >= actions.minimumMemoryBytes
                #expect(kinds == (runsActions ? [.llm] : []) + [.speech, .diarization, .llm])
                #expect(
                    plugin.modelUsage.map { $0.packageID == actions.id }
                        == (runsActions ? [true] : []) + [false, false, false])
            case "notes": #expect(kinds == [.llm])
            default: #expect(kinds.isEmpty)
            }
        }
    }

    /// The real plugin `id` in a host that is never started, so it is inactive, over counted and empty stores.
    private struct Inactive {
        let root: URL
        let keychain: CountingKeychain
        let environment: AppEnvironment
        let host: PluginHost

        @MainActor init(_ id: String) throws {
            QuietMeetings.install()
            let name = "lintel-inactive-pane-\(UUID().uuidString)"
            root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
            try AppEnvironment.createPrivateDirectory(root, fileManager: .default)
            keychain = CountingKeychain()
            let environment = AppEnvironment(
                dataRoot: root,
                cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
                settings: InMemorySettingsStore(),
                keychain: keychain,
                pasteboardName: NSPasteboard.Name(name),
                usage: InMemoryUsageRecorder(),
                registersGlobalHotkeys: false,
                fullDiskAccess: .denied
            )
            self.environment = environment
            let types = PluginRegistry.all.filter { $0.manifest.id.rawValue == id }
            try #require(types.count == 1)
            host = PluginHost(
                pluginTypes: types,
                makeContext: { environment.makeContext(for: $0) },
                settings: environment.settings
            )
        }

        /// No Keychain item read or written, no plugin folder and nothing downloaded.
        @MainActor func expectUntouched(_ id: String, _ what: String) {
            #expect(keychain.callCount == 0, "\(what)")
            let storage = environment.storageDirectory(for: PluginID(rawValue: id))
            #expect(!FileManager.default.fileExists(atPath: storage.path), "\(what)")
            let models = FileManager.default.enumerator(atPath: environment.modelsDirectory.path)?.allObjects ?? []
            #expect(models.compactMap { $0 as? String }.filter { $0.contains(".") } == [], "\(what)")
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// Draws a view in a real (off-screen) window, so `.task` and `.onAppear` run as they do on screen.
    private func draw(_ view: some View) async throws {
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 800), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.show()
        defer { window.close() }
        for _ in 0..<30 { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// LIN-147: the sections are built and drawn for a plugin that is off, each on its own.
    @Test(arguments: pluginIDs)
    func sectionsOfAnInactivePluginTouchNoStore(_ id: String) async throws {
        let inactive = try Inactive(id)
        defer { inactive.remove() }
        let entry = try #require(inactive.host.entries.first)
        let sections = entry.plugin.settingsSections()
        _ = entry.plugin.settingsHomePage
        _ = inactive.host.settingsPagesPlugins()
        inactive.expectUntouched(id, "building the sections")
        #expect(sections.isEmpty == !["dictation", "meetings", "notes"].contains(id))
        for section in sections {
            try await draw(Form { section.makeView() }.formStyle(.grouped))
            inactive.expectUntouched(id, section.id)
        }
    }

    @Test(arguments: pluginIDs)
    func paneOfAnInactivePluginTouchesNoStore(_ id: String) async throws {
        let inactive = try Inactive(id)
        defer { inactive.remove() }
        let host = inactive.host
        // As for a disabled plugin in the main window.
        let panes = host.settingsPanes()
        try #require(panes.count == 1)
        #expect(panes[0].isActive == false)

        try await draw(panes[0].view)
        inactive.expectUntouched(id, "the pane")
    }
}
