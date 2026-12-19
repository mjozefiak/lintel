import Foundation
import Testing

@testable import LintelApp

/// What the privacy page says in its row "what can leave" for web links (claim `privacy-external-links`, LIN-117): the
/// text of notes and of transcripts, written by the user or by a model, never becomes a link. The behaviour of
/// `NoteInline` and of the editor is tested in `NotesPluginTests` (`NoteInlineLinksPrivacyTests`,
/// `NoteEditorLinksPrivacyTests`). What this suite pins is where such text may be turned into styled text at all, in
/// the source of the app: a SwiftUI `Text` cannot be asked for its links, so a new way to render this text (a
/// Markdown parse, a `LocalizedStringKey` made from a string, link detection switched on) fails here until the row of
/// the page and these tests are looked at again.
///
/// Like `ExternalLinksPrivacyTests`, the suite is `nonisolated` and runs on its own thread (`.ownThread`; every test
/// asserts `OwnThreadTrait.isCurrent` before it reads). The files are read once for the run, by whichever of the two
/// suites asks first, and both suites run on that one thread.
///
/// What the scan cannot see: a `Text` made from a string through `.init(...)` or `Text(.init(markdown:))`, a link made
/// by a view modifier, and text that reaches the screen through AppKit. The tests of `NotesPluginTests` cover the
/// editor and `NoteInline`; the rest is a reading of the code.
@Suite(.ownThread) nonisolated struct UserTextLinksPrivacyTests {
    /// The code lines (not the comments) of every Swift file that contain `needle`, as `path: line`.
    private static func lines(containing needle: String) throws -> [String] {
        var found: [String] = []
        for (path, text) in try ExternalLinksPrivacyTests.sources.get() {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) where line.contains(needle) {
                let code = line.drop(while: \.isWhitespace)
                if !code.hasPrefix("//") { found.append("\(path): \(code)") }
            }
        }
        return found.sorted()
    }

    @Test func theScanRunsOnItsOwnThread() {
        #expect(OwnThreadTrait.isCurrent)
    }

    /// `AttributedString(markdown:)` makes links and images; the one place that uses it is `NoteInline`, which removes
    /// them (a few lines further down in the same function).
    @Test func onlyNoteInlineParsesMarkdownAndItRemovesTheLinksRightAfter() throws {
        #expect(OwnThreadTrait.isCurrent)
        let parses = try Self.lines(containing: "AttributedString(markdown")
        #expect(parses.count == 1)
        #expect(parses.first?.hasPrefix("Sources/NotesPlugin/Document/NoteBlock.swift: ") == true)
        let source = try #require(
            try ExternalLinksPrivacyTests.sources.get()["Sources/NotesPlugin/Document/NoteBlock.swift"])
        let function = try #require(source.components(separatedBy: "enum NoteInline").last)
        #expect(function.contains("for run in result.runs where run.link != nil || run.imageURL != nil"))
        #expect(function.contains("result[run.range].link = nil"))
        #expect(function.contains("result[run.range].imageURL = nil"))
    }

    /// `Text(LocalizedStringKey(string))` reads Markdown, links included. The one in the app is a notice made of a
    /// string of the app's own catalog with the name of the provider's company, not text of a user or a model.
    @Test func theOnlyLocalizedStringKeyMadeFromAStringIsTheProviderNotice() throws {
        #expect(OwnThreadTrait.isCurrent)
        let made = try Self.lines(containing: "LocalizedStringKey(")
        #expect(made.count == 1)
        #expect(made.first?.hasPrefix("Sources/MeetingsPlugin/Notes/ProviderChoiceViews.swift: ") == true)
        let source = try #require(
            try ExternalLinksPrivacyTests.sources.get()["Sources/MeetingsPlugin/Notes/ProviderChoiceViews.swift"])
        #expect(source.contains("providerChoice.dataLeavesComputer"))
        #expect(!source.contains("](http"), "the notice has no Markdown link")
    }

    @Test func nothingSwitchesLinkOrDataDetectionOn() throws {
        #expect(OwnThreadTrait.isCurrent)
        #expect(try Self.lines(containing: "isAutomaticLinkDetectionEnabled = true").isEmpty)
        #expect(try Self.lines(containing: "isAutomaticDataDetectionEnabled = true").isEmpty)
        // The editor is where both are set, to false.
        let editor = try Self.lines(containing: "isAutomaticLinkDetectionEnabled")
        #expect(editor.count == 1)
        #expect(editor.first?.hasSuffix("isAutomaticLinkDetectionEnabled = false") == true)
        #expect(try Self.lines(containing: "isAutomaticDataDetectionEnabled").count == 1)
    }

    /// The transcript rows of the meeting window and the preview of a meeting in the library (notes or transcript) show
    /// their text with `Text(verbatim:)`: no Markdown, no link. Every line of those two views that shows
    /// `segment.text` or `content.text` says so, and there are all of the lines that the views have today.
    @Test func theTranscriptAndThePreviewShowTheirTextVerbatim() throws {
        #expect(OwnThreadTrait.isCurrent)
        let sources = try ExternalLinksPrivacyTests.sources.get()
        let window = try #require(sources["Sources/MeetingsPlugin/UI/MeetingWindowView.swift"])
        let transcript = window.split(separator: "\n").filter { $0.contains("segment.text") }
        #expect(transcript.count == 2, "the row and its accessibility value")
        #expect(transcript.allSatisfy { $0.contains("Text(verbatim: segment.text)") })
        let library = try #require(sources["Sources/MeetingsPlugin/UI/MeetingsLibraryViews.swift"])
        let preview = library.split(separator: "\n").filter { $0.contains("content.text") }
        #expect(preview.count == 1)
        #expect(preview.allSatisfy { $0.contains("Text(verbatim: content.text)") })
        // No other view of the plugin puts a segment's text into a `Text`. (The library's preview takes it through
        // `MeetingLibraryPresentation.visible` into `content.text`, checked above.)
        let others = sources.filter { $0.key.hasPrefix("Sources/MeetingsPlugin/") }
            .filter { $0.key != "Sources/MeetingsPlugin/UI/MeetingWindowView.swift" }
            .filter { file in
                file.value.split(separator: "\n").contains { $0.contains("Text(") && $0.contains("segment.text") }
            }
            .map(\.key)
        #expect(others.isEmpty, "a new view of the transcript text: pin it here (\(others))")
    }
}
