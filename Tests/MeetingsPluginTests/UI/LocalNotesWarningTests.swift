import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// What "Notes are written by" says under the model while a model on this Mac writes the notes.
@MainActor
@Suite("Meetings: what a model on this Mac misses in notes", .timeLimit(.minutes(5)))
struct LocalNotesWarningTests {
    nonisolated static let small = [
        "The model on this Mac misses many tasks, and some points may not match what was said. Check the notes before you use them.",
        "Model na tym Macu pomija wiele zadań, a część punktów może nie zgadzać się z rozmową. Sprawdź notatki przed użyciem.",
    ]
    nonisolated static let large = [
        "Some points may not match what was said. Check the notes before you use them.",
        "Część punktów może nie zgadzać się z rozmową. Sprawdź notatki przed użyciem.",
    ]

    private func line(_ model: LLMModel, isLocal: Bool = true) -> String? {
        NotesWrittenByRows.localModelWarning(isLocal: isLocal, model: model)?.key
    }

    @Test("each model of the menu has the sentence measured for it, and there are two")
    func byModel() {
        #expect(LLMModelCatalog.all.map(\.id) == [LLMModelCatalog.qwen3Small.id, LLMModelCatalog.qwen3Large.id])
        #expect(line(LLMModelCatalog.qwen3Small) == Self.small[0])
        #expect(line(LLMModelCatalog.qwen3Large) == Self.large[0])
    }

    @Test("nothing while a provider writes, and nothing made up for another model")
    func elsewhere() {
        for model in LLMModelCatalog.all { #expect(line(model, isLocal: false) == nil) }
        #expect(line(LLMModelCatalog.actionsModel) == nil)
    }

    @Test("the card draws it last, from the model of the row above")
    func theCardDrawsIt() throws {
        let source = try String(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "../../../Sources/MeetingsPlugin/Notes/ProviderChoiceViews.swift"),
            encoding: .utf8)
        let rows = try #require(source.range(of: "struct NotesWrittenByRows: View {"))
        let body = source[rows.upperBound...]
        let drawn = try #require(body.range(of: "localModelWarning(isLocal: provider.isLocal, model: notes.model)"))
        let end = try #require(body.range(of: "// MARK: Rows"))
        #expect(drawn.upperBound < end.lowerBound)
        #expect(!body[drawn.upperBound..<end.lowerBound].contains("Row\n"))
    }

    @Test("the approved words, in both languages", arguments: [small, large])
    func theCatalog(words: [String]) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[words[0]] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        for (language, expected) in zip(["en", "pl"], words) {
            let unit = (localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect(unit?["value"] as? String == expected)
        }
    }
}
