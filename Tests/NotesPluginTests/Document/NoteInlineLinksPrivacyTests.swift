import AppKit
import Foundation
import Testing

@testable import NotesPlugin

/// What the privacy page says in its row "what can leave" for web links (claim `privacy-external-links`, LIN-117):
/// the text of a note or a transcript, written by the user or by a model, never becomes a link that opens a web page.
/// `NoteInline.attributed` is the one place where note text becomes styled text for the views, and it takes the `link`
/// and the `imageURL` off every run, whatever the Markdown (a link, an image, an autolink, a nested one). The addresses
/// are invented (`tracker.example.org`).
@Suite struct NoteInlineLinksPrivacyTests {
    private static let address = "https://tracker.example.org/x"

    /// (the text, words of it that must stay visible as plain text: the text of a link is kept, only the link goes)
    private static let samples: [(text: String, keeps: [String])] = [
        ("see [the tracker](\(address)) today", ["see ", "the tracker", " today"]),
        ("![](\(address))", []),
        ("![the picture](\(address)) after", [" after"]),
        ("an autolink <\(address)> in text", ["an autolink ", " in text"]),
        ("a bare address \(address) in text", ["a bare address \(address) in text"]),
        ("**bold [nested](\(address))** and `code`", ["bold ", "nested", " and ", "code"]),
        ("[![badge](\(address))](\(address))", []),
        ("[with title](\(address) \"the title\")", ["with title"]),
        ("[spaced link]( \(address) ) end", ["end"]),
    ]

    /// The control: Foundation's own reading of the same Markdown does produce a link or an image, so the test below
    /// is about what `NoteInline` removes and does not pass for want of a link to remove.
    @Test func theMarkdownParserItselfWouldMakeALinkAndAnImage() throws {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        let link = try AttributedString(markdown: "[the tracker](\(Self.address))", options: options)
        #expect(link.runs.contains { $0.link?.absoluteString == Self.address })
        let image = try AttributedString(markdown: "![the picture](\(Self.address))", options: options)
        #expect(image.runs.contains { $0.imageURL?.absoluteString == Self.address })
    }

    @Test(arguments: samples)
    func noRunOfTheTextCarriesALinkOrAnImage(sample: (text: String, keeps: [String])) {
        let result = NoteInline.attributed(sample.text)
        #expect(result.runs.allSatisfy { $0.link == nil })
        #expect(result.runs.allSatisfy { $0.imageURL == nil })
        let shown = String(result.characters)
        for word in sample.keeps { #expect(shown.contains(word), "\(word)") }
    }

    /// What the view hands to SwiftUI is the same text with the attributes' scope of the platform: no URL attribute of
    /// any kind in its `NSAttributedString` form either.
    @Test(arguments: samples)
    func theAppKitFormOfTheTextHasNoLinkEither(sample: (text: String, keeps: [String])) throws {
        let result = try NSAttributedString(NoteInline.attributed(sample.text), including: \.appKit)
        var seen = 0
        result.enumerateAttribute(.link, in: NSRange(location: 0, length: result.length)) { value, _, _ in
            if value != nil { seen += 1 }
        }
        #expect(seen == 0)
    }
}
