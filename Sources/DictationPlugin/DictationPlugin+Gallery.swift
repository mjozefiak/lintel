#if DEBUG
import LintelKit
import LintelProviders
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scenes of `DictationPlugin` (spec `2026-11-25-dictation-cleanup-levels`, Phase 1). The
/// scene draws the real `TidyUpRow` (the popup, the help line and the example of the chosen value) on the settings
/// template, over a fixed choice. Nothing starts: no server probe, no model, no file. The sentences are invented.
extension DictationPlugin: GalleryProviding {
    public static var galleryScenes: [GalleryScene] {
        [
            TidyUpGallery.scene, TidySourceGallery.scene, ServerModelGallery.scene, HUDPillGallery.scene,
            DictationWelcomeGallery.scene, DictionaryGallery.scene, TurnOffHistoryGallery.scene,
        ]
    }
}

/// The question asked when a history with entries is switched off: the real `TurnOffHistorySheet`.
@MainActor enum TurnOffHistoryGallery {
    static var scene: GalleryScene {
        GalleryScene(
            id: "dictation.history-off", title: "Settings → Dictation → Keep a history, switched off", states: states)
    }

    private static func state(
        _ id: String, _ summary: String, entries: Int, days: Int, keptCopies: Int = 0, copiesUnreadable: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .sheet(width: 380)) {
            AnyView(
                TurnOffHistorySheet(
                    entries: entries, days: days, keptCopies: keptCopies, copiesUnreadable: copiesUnreadable,
                    keep: {}, delete: {}, cancel: {}))
        }
    }

    static var states: [GalleryState] {
        [
            state("entries", "Keep, delete or cancel, one under the other.", entries: 12, days: 30),
            state("one-entry", "One entry, kept for one day.", entries: 1, days: 1),
            state(
                "with-copies", "Notes keeps copies whatever is chosen; no checkbox.", entries: 5, days: 90,
                keptCopies: 2),
            state(
                "notes-locked", "Notes cannot be opened: the sentence in place of the number.", entries: 5, days: 90,
                copiesUnreadable: true),
        ]
    }
}

/// The line above the launcher's results before a switched-off history first deletes (`DictationHistoryNotice`): the
/// real texts and buttons, over a made-up number and date.
extension DictationPlugin: GallerySearchStatusProviding {
    public static var gallerySearchStatuses: [GallerySearchStatus] {
        // Noon on 2 January in the zone of the machine that draws it, so the day is the same everywhere.
        let date =
            Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 12))
            ?? Date(timeIntervalSince1970: 1_798_891_200)
        return [("one", 1), ("few", 3), ("many", 128)].map { id, count in
            GallerySearchStatus(
                id: id,
                summary:
                    "Dictation history switched off: the line above the results before \(count) old entries are deleted.",
                status: DictationHistoryNotice(count: count, date: date).status(openSettings: {}, dismiss: {}))
        }
    }
}

/// The invented server of the states, written once (`ExternalLinksPrivacyTests` lists every address in the code).
private let galleryServerAddress = "http://127.0.0.1:11434"

/// The pane a state draws: only the row of "Tidy up my text", like in Settings → Dictation → Basics.
private struct TidyUpGalleryPane: View {
    @State var choice: FormattingSettingsModel.TidyChoice
    /// The line "Works best with the Recommended assistant." (Full on the smallest built-in model).
    var showsSmallModelHint = false
    /// The host dims the pane of a plugin that is off and makes it inactive (`SettingsHost.bodyOpacity`).
    var dimmed = false

    var body: some View {
        SettingsPane {
            Section {
                TidyUpRow(
                    choice: $choice, choices: FormattingSettingsModel.TidyChoice.allCases,
                    showsSmallModelHint: showsSmallModelHint)
            }
        }
        .settingsColumn()
        .opacity(dimmed ? 0.5 : 1)
        .disabled(dimmed)
    }
}

@MainActor enum TidyUpGallery {
    private static let window = GalleryPresentation.window(width: SettingsLayout.mainColumnWidth)

    static var scene: GalleryScene {
        GalleryScene(id: "dictation.tidy-up", title: "Settings → Dictation → Tidy up my text", states: states)
    }

    private static func state(
        _ id: String, _ summary: String, _ choice: FormattingSettingsModel.TidyChoice, dimmed: Bool = false,
        smallModelHint: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: window) {
            AnyView(TidyUpGalleryPane(choice: choice, showsSmallModelHint: smallModelHint, dimmed: dimmed))
        }
    }

    static var states: [GalleryState] {
        [
            state("off", "Off: the text is pasted as spoken; the help line and no example.", .off),
            state(
                "light", "Light: removes “um” and “uh”, never changes a word; the example shows a filler going.",
                .light),
            state(
                "standard",
                "Standard: also keeps only the corrections and makes lists; the example shows a correction.",
                .standard),
            state(
                "full",
                "Full: also lays out emails and long texts and smooths the style; the example shows a message in paragraphs.",
                .full),
            state(
                "full-small-model",
                "Full on the smallest built-in model: the extra line “Works best with the Recommended assistant.”.",
                .full, smallModelHint: true),
            state(
                "standard-dimmed",
                "Dictation is off: the row dimmed and inactive, as every row of a plugin that is switched off.",
                .standard, dimmed: true),
        ]
    }
}

/// The pane a source state draws: the two rows of "Tidy up my text" and "Tidy up with" and, with Claude chosen, what
/// belongs to it. The model is built over an in-memory store with no probe: the state is set by hand.
private struct TidySourceGalleryPane: View {
    @State var formatting: FormattingSettingsModel
    var offered: Set<DictationSettings.CleanupLevel> = ProviderLevels.offered

    var body: some View {
        SettingsPane {
            Section {
                TidyUpRow(choice: $formatting.choice, choices: formatting.choices, showsSmallModelHint: false)
                TidySourceRows(formatting: formatting, offered: offered)
            }
        }
        .settingsColumn()
    }
}

/// Spec `2026-11-25-dictation-cleanup-levels`, Phase 5: Settings → Dictation → "Tidy up with" for every source at the
/// levels that use a model, the provider's states (ready, signed out, not installed, checking), the heavier model's note,
/// and the line that says what runs instead when a level is not served by the provider.
@MainActor enum TidySourceGallery {
    private static let window = GalleryPresentation.window(width: SettingsLayout.mainColumnWidth)

    static var scene: GalleryScene {
        GalleryScene(
            id: "dictation.tidy-source", title: "Settings → Dictation → Tidy up with", states: states)
    }

    private static func model(
        level: String, source: String, providerModel: String? = nil, server: Bool = false,
        check: FormattingSettingsModel.ProviderCheck, builtInInstalled: Bool = true
    ) -> FormattingSettingsModel {
        var values: [String: SettingValue] = [
            "plugins.dictation.mode": .string("cleanup"), "plugins.dictation.cleanupLevel": .string(level),
            "plugins.dictation.llmSource": .string(source),
        ]
        if source == "provider" {
            values["plugins.dictation.provider"] = .string("claude-code")
            values["plugins.dictation.providerModel"] = .string(providerModel ?? "sonnet")
        }
        if server {
            values["plugins.dictation.llmEndpoint"] = .string(galleryServerAddress)
            values["plugins.dictation.llmModel"] = .string("qwen")
        }
        let settings = DictationSettings(
            PluginSettings(pluginID: DictationPlugin.manifest.id, store: GallerySettingsStore(values)),
            offersFull: true)
        let model = FormattingSettingsModel(
            settings: settings, transport: GalleryTransport(),
            llmModels: ModelManager(
                directory: FileManager.default.temporaryDirectory.appending(
                    path: "lintel-gallery-dictation-models", directoryHint: .isDirectory)),
            providerStatus: { _ in ProviderStatusReport(status: .ready, version: nil) })
        model.galleryShow(
            providerCheck: check, version: check == .known(.ready) ? "2.1.329" : nil,
            builtInInstalled: builtInInstalled)
        return model
    }

    private static func state(
        _ id: String, _ summary: String, offered: Set<DictationSettings.CleanupLevel> = ProviderLevels.offered,
        _ make: @escaping @MainActor () -> FormattingSettingsModel
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: window) {
            AnyView(TidySourceGalleryPane(formatting: make(), offered: offered))
        }
    }

    static var states: [GalleryState] {
        [
            state(
                "this-mac-standard",
                "This Mac at Standard, Claude ready: the menu lists This Mac, My server and Claude."
            ) { model(level: "standard", source: "builtIn", check: .known(.ready)) },
            state(
                "my-server-no-provider",
                "My server at Standard: the menu lists This Mac, My server and Claude, and “Add a provider…” is disabled."
            ) { model(level: "standard", source: "server", server: true, check: .known(.notInstalled)) },
            state(
                "claude-standard",
                "Claude at Standard: the model menu, the fixed sentence about what is sent, the status line."
            ) { model(level: "standard", source: "provider", check: .known(.ready)) },
            state(
                "claude-full", "Claude at Full: the same rows; Full is offered on Claude."
            ) { model(level: "full", source: "provider", check: .known(.ready)) },
            state(
                "claude-heavier-model",
                "Claude with Opus: the note that the model is slower and uses more of the plan."
            ) { model(level: "standard", source: "provider", providerModel: "opus", check: .known(.ready)) },
            state(
                "claude-signed-out",
                "Claude chosen but signed out: the status line says how to sign in, with Check Again."
            ) { model(level: "standard", source: "provider", check: .known(.notSignedIn)) },
            state(
                "claude-not-installed", "Claude chosen but not installed: the status line, with Check Again."
            ) { model(level: "standard", source: "provider", check: .known(.notInstalled)) },
            state(
                "claude-checking",
                "Claude chosen while the check runs: a small progress indicator in place of the button."
            ) { model(level: "standard", source: "provider", check: .checking) },
            state(
                "claude-full-falls-back-to-this-mac",
                "If Claude did not serve Full: the line says Full runs on this Mac (the mechanism, not today's constant).",
                offered: [.standard]
            ) { model(level: "full", source: "provider", check: .known(.ready), builtInInstalled: true) },
            state(
                "claude-full-falls-back-to-nothing",
                "If Claude did not serve Full and nothing local is set up: the line says the text is pasted untidied.",
                offered: [.standard]
            ) { model(level: "full", source: "provider", check: .known(.ready), builtInInstalled: false) },
        ]
    }
}

/// The pane a server state draws: "Tidy up my text", "Tidy up with" and the rows of the user's own server.
private struct ServerModelGalleryPane: View {
    @State var formatting: FormattingSettingsModel

    var body: some View {
        SettingsPane {
            Section {
                TidyUpRow(choice: $formatting.choice, choices: formatting.choices, showsSmallModelHint: false)
                TidySourceRows(formatting: formatting)
                ServerModelRows(formatting: formatting)
            }
        }
        .settingsColumn()
    }
}

/// Settings → Dictation, "My server": the line under the chosen model, for each thing Lintel can know about where the
/// model runs. The server and the model names are invented.
@MainActor enum ServerModelGallery {
    private static let window = GalleryPresentation.window(width: SettingsLayout.mainColumnWidth)

    static var scene: GalleryScene {
        GalleryScene(
            id: "dictation.server-model", title: "Settings → Dictation → My server, where the model runs",
            states: states)
    }

    /// The server lists `name`; it is chosen unless `chosen` is `false`.
    private static func model(
        _ name: String, _ locality: ModelLocality, chosen: Bool = true
    ) -> FormattingSettingsModel {
        let address = galleryServerAddress
        var values: [String: SettingValue] = [
            "plugins.dictation.mode": .string("cleanup"), "plugins.dictation.cleanupLevel": .string("standard"),
            "plugins.dictation.llmSource": .string("server"), "plugins.dictation.llmEndpoint": .string(address),
        ]
        if chosen { values["plugins.dictation.llmModel"] = .string(name) }
        let settings = DictationSettings(
            PluginSettings(pluginID: DictationPlugin.manifest.id, store: GallerySettingsStore(values)),
            offersFull: true)
        let model = FormattingSettingsModel(
            settings: settings, transport: GalleryTransport(),
            llmModels: ModelManager(
                directory: FileManager.default.temporaryDirectory.appending(
                    path: "lintel-gallery-dictation-models", directoryHint: .isDirectory)),
            providerStatus: { _ in ProviderStatusReport(status: .notInstalled, version: nil) })
        if let url = URL(string: address) {
            let server = LLMEndpoint(baseURL: url, name: "Ollama", models: [name], localities: [name: locality])
            model.galleryShow(server: server, model: chosen ? name : nil)
        }
        return model
    }

    private static func state(
        _ id: String, _ summary: String, _ name: String, _ locality: ModelLocality
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: window) {
            AnyView(ServerModelGalleryPane(formatting: model(name, locality)))
        }
    }

    static var states: [GalleryState] {
        [
            state(
                "on-this-mac", "The model is a file on this Mac: no line under the model.",
                "example-mini:4b", .onThisMac),
            state(
                "elsewhere", "The model runs outside this Mac: the warning line under the model, in amber.",
                "example-large:120b-cloud", .elsewhere),
            state(
                "unknown", "The server does not say where the model runs: the grey line under the model.",
                "example-model", .unknown),
            GalleryState(
                id: "no-model",
                summary: "No model chosen yet: the menu is empty, with the line that says to choose one.",
                presentation: window
            ) { AnyView(ServerModelGalleryPane(formatting: model("example-model", .unknown, chosen: false))) },
        ]
    }
}

/// The gallery never reaches a server: an answer that nothing asks for.
private struct GalleryTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw TransportError.notLoopback }
}
#endif
