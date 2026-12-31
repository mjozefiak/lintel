import AppKit
import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI
import Testing

@testable import DictationPlugin

/// The model card of the welcome window's Dictation step at the largest text: buttons that do not fit side by side
/// stand one under the other, each in one line (LIN-147). `swift test` has no string catalog, so the real card is
/// drawn in English and the Polish words are measured from the catalog's file.
@MainActor
struct WelcomeModelCardTests {
    private struct Authorizer: MicrophoneAuthorizer {
        func status() -> MicrophoneAccess { .notDetermined }
        func requestAccess() async -> Bool { false }
    }

    /// What a row of the step's card has for its controls.
    private static let row = WelcomeLayout.width - 2 * WelcomeLayout.contentInset - 2 * SettingsLayout.rowInset

    private static let package = ModelPackage(
        id: "rig-model", title: "Rig model", license: "MIT", attribution: "Made up for tests",
        sources: [
            ModelSource(
                repository: "test/rig", revision: "rev", into: "",
                files: [ModelFile(path: "weights.bin", size: 11, sha256: "00")])
        ])

    private static func size(_ view: some View) -> CGSize {
        NSHostingView(rootView: view.buttonStyle(LintelSecondaryButtonStyle()).lintelTextSize(.extraLarge)).fittingSize
    }

    private static func button(_ title: String) -> some View {
        Button(action: {}, label: { Text(verbatim: title) })
    }

    @Test func buttonsOfTheRealCardStandOneUnderTheOtherEachInOneLine() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lintel-card-\(UUID().uuidString)")
        let card = SpeechModelCard(
            model: DictationSettingsModel(
                package: Self.package, manager: ModelManager(directory: folder),
                settings: DictationSettings(
                    PluginSettings(pluginID: DictationPlugin.manifest.id, store: MemorySettingsStore()),
                    offersFull: true),
                authorizer: Authorizer(), listDevices: { [] }, pickFolder: { nil }, openURL: { _ in }))
        let size = ByteCountFormatter.string(fromByteCount: Int64(Self.package.totalBytes), countStyle: .file)
        let titles = ["Download (≈ \(size) from huggingface.co)", "Choose Folder…"]
        let buttons = ForEach(titles, id: \.self) { Self.button($0) }
        // Room for each button alone, not for the two side by side.
        let narrow = (titles.map { Self.size(Self.button($0)).width }.max() ?? 0) + 4
        #expect(Self.size(HStack { buttons }).width > narrow)

        let grows =
            Self.size(card.frame(width: narrow)).height - Self.size(card.frame(width: 1000)).height
        let expected =
            Self.size(VStack(alignment: .leading) { buttons }).height - Self.size(HStack { buttons }).height
        // A button whose words break into two lines would make the card taller still.
        #expect(abs(grows - expected) < 0.5, "\(grows) instead of \(expected)")
    }

    @Test func everyButtonOfTheCardInPolishFitsARowAtTheLargestText() throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        func polish(_ key: String) -> String {
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            let unit = (localizations?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            // A key that is gone from the catalog shows as too wide a name, never as a short English one.
            return unit?["value"] as? String ?? String(repeating: "brak tłumaczenia ", count: 20)
        }
        let size = ByteCountFormatter.string(
            fromByteCount: Int64(ModelCatalog.parakeetUltra.totalBytes), countStyle: .file)
        let titles =
            [polish("Download (≈ %@ from huggingface.co)").replacingOccurrences(of: "%@", with: size)]
            + ["Choose Folder…", "Use Downloaded Model", "Remove Model", "Cancel"].map(polish)
        for title in titles {
            let width = Self.size(Self.button(title)).width
            #expect(width <= Self.row, "\(title): \(width) of \(Self.row)")
        }
    }
}
