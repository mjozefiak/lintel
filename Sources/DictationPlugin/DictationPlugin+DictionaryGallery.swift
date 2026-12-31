#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the dictation dictionary (the Vocabulary section of Dictation's settings), the REAL `VocabularySection`
/// over invented terms in a temporary folder. Nothing of the user's vocabulary is read.
@MainActor enum DictionaryGallery {
    static var scene: GalleryScene {
        GalleryScene(
            id: "dictation.dictionary", title: "Settings → Dictation → Vocabulary",
            states: [
                state(
                    "terms", "The terms with their variants, Edit and Delete as round buttons, Add Term… under them."),
                state("adding", "The form for a new term: the two fields, the first with the keyboard."),
                state("damaged-file", "The notice of a damaged file, with its two buttons."),
            ])
    }

    private static func state(_ id: String, _ summary: String) -> GalleryState {
        let width = SettingsLayout.formColumnWidth + 2 * SettingsLayout.formSideMargin
        return GalleryState(id: id, summary: summary, presentation: .window(width: width)) {
            AnyView(DictionaryPane(model: model(id)))
        }
    }

    private static func model(_ id: String) -> VocabularyPanelModel {
        // Its own for every process: CI draws both languages side by side, and each would delete the other's file.
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "lintel-gallery-dictionary-\(ProcessInfo.processInfo.processIdentifier)-\(id)",
            directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = VocabularyStore(directory: directory)
        if id == "damaged-file" {
            try? Data("{ not a vocabulary".utf8).write(to: directory.appending(path: VocabularyStore.fileName))
            store.load()
        } else {
            try? store.save([
                .init(term: "AuthService", aliases: ["auth service", "ałt serwis"]),
                .init(term: "gRPC", aliases: ["gie er pe ce"]),
                .init(term: "PostgreSQL", aliases: ["postgres", "post gres ku el"]),
            ])
        }
        let settings = DictationSettings(
            PluginSettings(pluginID: DictationPlugin.manifest.id, store: GallerySettingsStore([:])), offersFull: true)
        let model = VocabularyPanelModel(store: store, settings: settings)
        model.announce = { _ in }
        if id == "adding" { model.beginAdding() }
        return model
    }

    private struct DictionaryPane: View {
        let model: VocabularyPanelModel

        var body: some View {
            // The pane's own container, as in Settings: no page sets a form style of its own.
            SettingsPane { VocabularySection(model: model) }
                .settingsColumn()
        }
    }
}
#endif
