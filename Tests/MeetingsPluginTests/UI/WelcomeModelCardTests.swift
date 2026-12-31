import AppKit
import LintelSpeech
import LintelUI
import SwiftUI
import Testing

@testable import MeetingsPlugin

/// The model cards of the welcome window's Meetings step at the largest text: buttons that do not fit side by side
/// stand one under the other, each in one line (LIN-147). `swift test` has no string catalog, so the real card is
/// drawn in English and the Polish words are measured from the catalog's file.
@MainActor
struct WelcomeModelCardTests {
    /// What a row of the step's card has for its controls.
    private static let row = WelcomeLayout.width - 2 * WelcomeLayout.contentInset - 2 * SettingsLayout.rowInset

    private static func size(_ view: some View) -> CGSize {
        NSHostingView(rootView: view.buttonStyle(LintelSecondaryButtonStyle()).lintelTextSize(.extraLarge)).fittingSize
    }

    private static func button(_ title: String) -> some View {
        Button(action: {}, label: { Text(verbatim: title) })
    }

    @Test func buttonsOfARealCardStandOneUnderTheOtherEachInOneLine() throws {
        let rig = try ModelRig()
        let card = MeetingsModelCard(
            card: MeetingsModelCardModel(
                package: rig.package, manager: rig.manager, usage: MeetingsModelUsage { _ in false },
                customFolder: { nil }, setCustomFolder: { _ in }, pickFolder: { nil }))
        let size = ByteCountFormatter.string(fromByteCount: Int64(rig.package.totalBytes), countStyle: .file)
        let titles = ["Download (≈ \(size) from huggingface.co)", "Choose Folder…"]
        let buttons = ForEach(titles, id: \.self) { Self.button($0) }
        // Room for each button alone, not for the two side by side.
        let narrow = (titles.map { Self.size(Self.button($0)).width }.max() ?? 0) + 4
        try #require(Self.size(HStack { buttons }).width > narrow)

        let grows =
            Self.size(card.frame(width: narrow)).height - Self.size(card.frame(width: 1000)).height
        let expected =
            Self.size(VStack(alignment: .leading) { buttons }).height - Self.size(HStack { buttons }).height
        // A button whose words break into two lines would make the card taller still.
        #expect(abs(grows - expected) < 0.5, "\(grows) instead of \(expected)")
    }

    @Test func everyButtonOfTheCardsInPolishFitsARowAtTheLargestText() throws {
        let polish = try Self.polish()
        let sizes = [ModelCatalog.parakeetUltra, ModelCatalog.whisperLargeV3Turbo, ModelCatalog.diarizationCommunity1]
            .map { ByteCountFormatter.string(fromByteCount: Int64($0.totalBytes), countStyle: .file) }
        let download = polish("Download (≈ %@ from huggingface.co)")
        let titles =
            sizes.map { download.replacingOccurrences(of: "%@", with: $0) }
            + ["Choose Folder…", "Use Downloaded Model", "Remove Model", "Cancel"].map(polish)
        for title in titles {
            let width = Self.size(Self.button(title)).width
            #expect(width <= Self.row, "\(title): \(width) of \(Self.row)")
        }
    }

    private static func polish() throws -> (String) -> String {
        let data = try Data(contentsOf: TestPaths.repoRoot.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        return { key in
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            let unit = (localizations?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            // A key that is gone from the catalog shows as too wide a name, never as a short English one.
            return unit?["value"] as? String ?? String(repeating: "brak tłumaczenia ", count: 20)
        }
    }
}
