import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp

/// Every setting of today's panes (spec `2026-12-23-settings-welcome`, risk "A setting is lost in the move"),
/// recorded on the panes before the pages replace them: step 2B has to find each row on a page, and a row it merges
/// is named here.
///
/// A row is a name of this list and the title a person reads. Today's rows carry no accessibility identifier, so the
/// name stands in for one; for the rows of Dictation, Meetings and Notes it is the id their section declares
/// (`SettingsRowInfo`).
struct ListedRow: Sendable {
    let id: String
    let title: String
    /// The setting states in which the row shows; `nil` for all of them.
    let states: Set<String>?

    init(_ id: String, _ title: String, in states: Set<String>? = nil) {
        self.id = id
        self.title = title
        self.states = states
    }

    /// A row's title is a name of its own, or the start of a name that reads title and value together.
    func isShown(by names: [String]) -> Bool {
        names.contains { $0 == title || $0.hasPrefix(title + ",") }
    }
}

/// The stored settings the panes are drawn in. Between them: each feature's choices that show or hide rows, and each
/// writer of the notes and of the tidied dictation.
enum SettingsRowStates {
    static let all: [String: [String: SettingValue]] = [
        "defaults": [:],
        "server": [
            "plugins.dictation.mode": .string("cleanup"),
            "plugins.dictation.cleanupLevel": .string("standard"),
            "plugins.dictation.llmSource": .string("server"),
            "plugins.dictation.llmEndpoint": .string("http://127.0.0.1:11434"),
            "plugins.dictation.llmModel": .string("qwen"),
            "plugins.dictation.historyEnabled": .bool(false),
            "plugins.meetings.suggestMeetings": .bool(true),
            "plugins.meetings.keepAudio": .bool(true),
            "plugins.meetings.suggestMutedBundleIDs": .stringArray(["com.example.muted"]),
            "plugins.meetings.suggestExtraBundleIDs": .stringArray(["com.example.extra"]),
            "plugins.meetings.notesProvider": .string("claude-code"),
            "plugins.meetings.notesProviderModel": .string("sonnet"),
        ],
        "builtIn": [
            "plugins.dictation.mode": .string("cleanup"),
            "plugins.dictation.llmSource": .string("builtIn"),
            "plugins.meetings.notesEnabled": .bool(false),
        ],
        "provider": [
            "plugins.dictation.mode": .string("cleanup"),
            "plugins.dictation.llmSource": .string("provider"),
            "plugins.dictation.provider": .string("claude-code"),
            "plugins.dictation.providerModel": .string("sonnet"),
        ],
    ]
}

/// The rows of the plugins' panes, by pane.
enum SettingsRowList {
    static let panes: [String: [ListedRow]] = [
        "apps": [
            .init("apps.suggest", "Suggest apps"),
            .init("apps.hiddenSuggestions", "Hidden suggestions"),
            .init("apps.spotlight", "Find apps with Spotlight"),
            .init("apps.folders", "Searched folders"),
            .init("apps.usageHistory", "Usage history"),
        ],
        "files": [
            .init("files.folders", "Folders to index"),
            .init("files.icloud", "Include iCloud Drive"),
            .init("files.searchedFolders", "Searched folders"),
            .init("files.exclusions", "Exclusions"),
            .init("files.hidden", "Include hidden files"),
            .init("files.index", "Index"),
        ],
        "clipboard": [
            .init("clipboard.keepHistory", "Keep clipboard history"),
            .init("clipboard.retention", "Keep for"),
            .init("clipboard.maximum", "At most"),
            .init("clipboard.shortcut", "Shortcut"),
            .init("clipboard.ignoredApps", "Ignored apps"),
            .init("clipboard.clearHistory", "History"),
        ],
        "windows": [
            .init("windows.workspaces", "Workspaces"),
            .init("windows.defaultLayout", "Default layout"),
            .init("windows.layouts", "Layouts"),
            .init("windows.zonesLandscape", "Zones on landscape displays"),
            .init("windows.zonesPortrait", "Zones on portrait displays"),
            .init("windows.innerGap", "Space between windows"),
            .init("windows.outerGap", "Space around windows"),
            .init("windows.strip", "Show menu bar strip"),
            .init("windows.followFocus", "Jump to a window’s workspace"),
            .init("windows.switchNumber", "Show a number after switching"),
            .init("windows.stripShows", "Strip shows"),
            .init("windows.goToWorkspace", "Go to workspace"),
            .init("windows.moveToWorkspace", "Move window to workspace"),
            .init("windows.focusWindow", "Focus window"),
            .init("windows.moveWindow", "Move window"),
            .init("windows.resizeWindow", "Resize window"),
            .init("windows.layoutSlots", "Layout slots"),
            .init("windows.perWorkspace", "Per-workspace layout"),
            .init("windows.floatingApps", "Floating apps"),
            .init("windows.restoreAll", "Restore all windows"),
            .init("windows.resetState", "Reset state…"),
            .init("windows.diagnostics", "Copy diagnostics"),
        ],
        "dictation": [
            .init("dictation.shortcut", "Dictate"),
            .init("dictation.speechModel", "Speech model"),
            .init("dictation.languages", "Languages"),
            .init("dictation.tidyUp", "Tidy up my text"),
            .init("dictation.tidySource", "Tidy up with", in: ["server", "builtIn", "provider"]),
            .init("dictation.textModel", "Model", in: ["builtIn", "provider"]),
            .init("dictation.serverAddress", "Address", in: ["server"]),
            .init("dictation.tryIt", "Try it", in: ["server"]),
            .init("dictation.vocabulary", "Use vocabulary"),
            .init("dictation.inputDevice", "Input device"),
            .init("dictation.restoreClipboard", "Restore the clipboard after pasting"),
            .init("dictation.keepHistory", "Keep a history"),
            .init("dictation.retention", "Keep for"),
            .init("dictation.maximumEntries", "At most"),
            .init("dictation.clearHistory", "Clear History…"),
        ],
        "meetings": [
            .init("meetings.shortcut", "Record meeting"),
            .init("meetings.writeNotes", "Write notes after each meeting"),
            .init("meetings.notesWriter", "Notes are written by", in: ["defaults", "server", "provider"]),
            .init("meetings.notesModel", "Model", in: ["defaults", "server", "provider"]),
            .init("meetings.notesStatus", "Status", in: ["server"]),
            .init("meetings.notesTry", "Try it", in: ["server"]),
            .init("meetings.speechModel", "Speech model"),
            .init("meetings.languages", "Languages"),
            .init("meetings.retention", "Keep meetings for"),
            .init("meetings.yourName", "Your name"),
            .init("meetings.namesFromConversation", "From the conversation"),
            .init("meetings.inputDevice", "Input device"),
            .init("meetings.suggest", "Suggest recording when a meeting starts"),
            .init("meetings.mutedApps", "Apps you muted", in: ["server"]),
            .init("meetings.addedApps", "Other apps that count as meetings", in: ["server"]),
            .init("meetings.systemAudio", "Test System Audio"),
            .init("meetings.diagnostics", "Capture diagnostics"),
            .init("meetings.reminder", "Remind me to say I am recording"),
            .init("meetings.clearLibrary", "Library"),
            .init("meetings.temporaryRecordings", "Temporary recordings"),
            .init("meetings.keepRecordings", "Keep recordings"),
            .init("meetings.keptRecordings", "Kept recordings", in: ["server"]),
        ],
        "notes": [
            .init("notes.model", "Notes model"),
            .init("notes.wrapLines", "Wrap lines"),
            .init("notes.export", "Export"),
            .init("notes.erase", "Erase Data"),
        ],
    ]

    static let general: [ListedRow] = [
        .init("general.launcherShortcut", "Launcher shortcut"),
        .init("general.openAtLogin", "Open at login"),
        .init("general.dockIcon", "Show icon in the Dock"),
        .init("general.textSize", "Text size"),
        .init("general.checkAutomatically", "Check for updates automatically"),
        .init("general.betaVersions", "Include beta versions"),
        .init("general.installAutomatically", "Download and install updates automatically"),
        .init("general.checkNow", "Check for updates now"),
    ]

    static let features: [ListedRow] = [
        .init("features.apps", "Apps"),
        .init("features.files", "Files"),
        .init("features.clipboard", "Clipboard"),
        .init("features.dictation", "Dictation"),
        .init("features.meetings", "Meetings"),
        .init("features.windows", "Window Management"),
        .init("features.notes", "Notes"),
        .init("features.erase.apps", "Erase Data of Apps…"),
        .init("features.erase.files", "Erase Data of Files…"),
        .init("features.erase.clipboard", "Erase Data of Clipboard…"),
        .init("features.erase.dictation", "Erase Data of Dictation…"),
        .init("features.erase.meetings", "Erase Data of Meetings…"),
        .init("features.erase.windows", "Erase Data of Window Management…"),
        .init("features.erase.notes", "Erase Data of Notes…"),
    ]

    /// With features on: the order of their results (drawn with invented features).
    static let resultOrder: [ListedRow] = [
        .init("features.resultOrder", "Result order"),
        .init("features.restoreOrder", "Restore Default Order"),
    ]

    static let permissions: [ListedRow] = [
        .init("permissions.accessibility", "Accessibility"),
        .init("permissions.microphone", "Microphone"),
        .init("permissions.systemAudio", "System audio recording"),
        .init("permissions.fullDiskAccess", "Full Disk Access"),
        .init("permissions.clipboard", "Clipboard Access"),
        .init("permissions.checkAgain", "Check Again"),
    ]

    static let advanced: [ListedRow] = [
        .init("advanced.resetRanking", "Reset Ranking"),
        .init("advanced.welcome", "Welcome"),
        .init("advanced.about", "About Lintel"),
    ]

    static let models: [ListedRow] = [
        .init("models.parakeet", "Parakeet Ultra"),
        .init("models.whisper", "Whisper large-v3-turbo"),
        .init("models.speakers", "Speaker separation"),
        .init("models.qwenSmall", "Qwen3 4B Instruct 2507"),
        .init("models.qwenLarge", "Qwen3 30B-A3B Instruct 2507"),
        .init("models.chooseFolder", "Choose Folder…"),
        .init("models.storage", "Storage"),
    ]
}

@MainActor
@Suite("Settings row list", .serialized)
struct SettingsRowListTests {
    /// The pane with its folds open shows every row listed for the state.
    private func expect(
        _ rows: [ListedRow], on pane: some View, state: String = "defaults", _ name: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let shown = rows.filter { $0.states?.contains(state) ?? true }
        let read = await PaneAccessibility.read(pane, height: 2_600, opensFolds: true) { read in
            shown.allSatisfy { $0.isShown(by: read.names) }
        }
        let missing = shown.filter { !$0.isShown(by: read.names) }.map(\.id)
        #expect(missing == [], "\(name), \(state): \(read.names)", sourceLocation: sourceLocation)
    }

    @Test func thePluginPanesShowTheirRowsInEveryState() async throws {
        for (state, values) in SettingsRowStates.all.sorted(by: { $0.key < $1.key }) {
            let env = try TestEnvironment()
            defer { env.tearDown() }
            for (key, value) in values {
                env.settings.setValue(value, forKey: key)
            }
            let panes = env.makeHost(PluginRegistry.all).settingsPanes()
            // Every pane of the list exists, and no pane is left out of it (voice notes is behind a release flag).
            let ids = Set(panes.map(\.id)).subtracting(["voicenotes"])
            #expect(ids == Set(SettingsRowList.panes.keys))
            for pane in panes where ids.contains(pane.id) {
                await expect(SettingsRowList.panes[pane.id] ?? [], on: pane.view, state: state, pane.id)
            }
        }
    }

    @Test func theShellPanesShowTheirRows() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost(PluginRegistry.all)
        let settings = AppSettings(store: env.settings)
        let controller = UpdateController(
            facts: UpdaterStartPolicyTests.facts(), settings: InMemorySettingsStore(),
            runningVersion: "0.1.0-beta.1", makeChecker: { UpdateControllerTests.FakeChecker() })
        controller.startIfAllowed()
        await expect(
            SettingsRowList.general,
            on: GeneralPane(
                hotkeys: HotkeyService(
                    registrar: InMemoryHotkeyRegistrar(), settings: env.settings, readOccupied: { [] }),
                settings: settings, launchAtLogin: InMemoryLaunchAtLogin(),
                updates: UpdatesSettingsModel(version: "0.1.0-beta.1", build: "7", controller: controller)),
            "general")
        await expect(SettingsRowList.features, on: FeaturesPane(host: host, settings: settings) {}, "features")
        for granted in [true, false] {
            let reader = FakePermissionsReader()
            reader.answers =
                granted
                ? [.accessibility: .granted, .microphone: .granted, .fullDiskAccess: .granted, .pasteboard: .granted]
                : [.accessibility: .denied, .microphone: .notDetermined]
            await expect(
                SettingsRowList.permissions,
                on: PermissionsPane(model: PermissionsModel(host: host, reader: reader) { _ in }),
                "permissions granted \(granted)")
        }
        await expect(
            SettingsRowList.advanced,
            on: AdvancedPane(controls: AdvancedControls(usage: InMemoryUsageRecorder(), version: "1.0") {}),
            "advanced")
        let models = ModelsPaneModel(
            inventory: SharedModelInventory(modelsDirectory: env.environment.modelsDirectory),
            usages: { AppCoordinator.modelUsages(host) }, pickFolder: { nil },
            modelsDirectory: env.environment.modelsDirectory, revealInFinder: { _ in })
        await expect(SettingsRowList.models, on: ModelsPane(model: models), "models")
    }

    @Test func theResultOrderShowsWithFeaturesOn() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost([PlainFeaturePlugin.self, OtherFeaturePlugin.self, ThirdFeaturePlugin.self])
        await host.start()
        await expect(
            SettingsRowList.resultOrder, on: FeaturesPane(host: host, settings: AppSettings(store: env.settings)) {},
            "features on")
    }

    @Test func noNameIsListedTwice() {
        let all =
            SettingsRowList.panes.values.flatMap { $0 } + SettingsRowList.general + SettingsRowList.features
            + SettingsRowList.resultOrder + SettingsRowList.permissions + SettingsRowList.advanced
            + SettingsRowList.models
        #expect(Set(all.map(\.id)).count == all.count)
    }
}
