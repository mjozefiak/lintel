import Foundation
import Testing

/// LIN-147 step 1b: every page of Settings takes Lintel's own container from `SettingsPane`, and nothing in a page
/// takes it back.
@Suite struct SettingsContainerSourceScanTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// Every Swift file under `Sources`, by its path below it, without its comment lines.
    private static func sources() throws -> [(path: String, code: String)] {
        let sources = root.appending(path: "Sources")
        return try FileManager.default.subpathsOfDirectory(atPath: sources.path())
            .filter { $0.hasSuffix(".swift") }.sorted()
            .map { path in
                let text = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
                let code = text.components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                return (path, code.joined(separator: "\n"))
            }
    }

    private static func files(containing needle: String) throws -> [String] {
        try sources().filter { $0.code.contains(needle) }.map(\.path)
    }

    @Test func onlySettingsPaneSetsAFormStyle() throws {
        #expect(
            try Self.files(containing: ".formStyle(") == [
                "LintelUI/Components/SettingsPane.swift", "LintelUI/Gallery/SettingsFormGallery.swift",
            ])
    }

    /// The container names its switch (#289); a page that set its own style would lose that.
    @Test func noPaneSetsItsOwnToggleStyle() throws {
        #expect(
            try Self.files(containing: ".toggleStyle(") == [
                // A checkbox in a form inside a card, and in a sheet.
                "DictationPlugin/Vocabulary/VocabularyFormView.swift",
                // The launcher panel and the Notes window, not Settings.
                "FilesPlugin/FilesViews.swift",
                "LintelUI/Components/ConfirmSheet.swift",
                "LintelUI/SettingsForm/LintelFormStyle.swift",
                "LintelUI/SettingsForm/SettingsRowStyles.swift",
                "NotesPlugin/UI/Actions/ActionFieldEditor.swift",
                "NotesPlugin/UI/Inspector/NoteInspector.swift",
            ])
    }

    /// `LintelFormStyle` takes the heading trait off an unmarked header, so an unmarked title is no heading.
    @Test func everySectionTitleIsMarkedAsTheHeading() throws {
        // Not forms of Settings, and the gallery of the container, which draws an unmarked header on purpose.
        let elsewhere = [
            "LintelApp/QA/Gallery/GalleryWindowController.swift", "LintelUI/Gallery/SettingsFormGallery.swift",
            "WindowsPlugin/Layouts/LayoutsWindowView+Matrix.swift",
        ]
        var unmarked: [String] = []
        var seen = 0
        for (path, code) in try Self.sources() where !elsewhere.contains(path) {
            var rest = code[...]
            while let opening = rest.range(of: "} header: {") {
                var depth = 1
                var end = opening.upperBound
                while depth > 0, end < code.endIndex {
                    if code[end] == "{" { depth += 1 }
                    if code[end] == "}" { depth -= 1 }
                    end = code.index(after: end)
                }
                let header = code[opening.upperBound..<end]
                seen += 1
                if !header.contains(".settingsSectionHeader()") { unmarked.append(path) }
                rest = code[opening.upperBound...]
            }
        }
        #expect(seen > 18)
        // A header that is no title: the search field above the vocabulary, and the line that opens Advanced.
        #expect(
            unmarked == [
                "DictationPlugin/Vocabulary/VocabularySection.swift", "LintelUI/Components/SettingsPane.swift",
            ])
    }
}
