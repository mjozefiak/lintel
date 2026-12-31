import Foundation
import Testing

@testable import LintelNotes

private func sentence(_ text: String, _ paragraph: Int, _ startMs: Int) -> NoteSentence {
    NoteSentence(
        text: text, paragraph: paragraph, startMs: startMs, endMs: startMs + 500,
        words: [WordTime(startMs: startMs + 40, endMs: startMs + 100, offset: 0)])
}

@Suite struct WordsTests {
    @Test func theSentencesOfAParagraphAreJoinedAndCarryTheTimeOfTheFirstWord() {
        let paragraphs = SpokenWords.paragraphs(of: [
            sentence("Pierwsze zdanie.", 0, 1_000), sentence("Drugie zdanie.", 0, 2_000),
            sentence("Trzecie zdanie.", 1, 9_000),
        ])
        #expect(
            paragraphs == [
                WordsParagraph(text: "Pierwsze zdanie. Drugie zdanie.", startMs: 1_040),
                WordsParagraph(text: "Trzecie zdanie.", startMs: 9_040),
            ])
        #expect(SpokenWords.markdown(paragraphs) == "Pierwsze zdanie. Drugie zdanie.\n\nTrzecie zdanie.")
    }

    /// A copy of everyday speech carries no backslash.
    @Test func everydaySpeechIsNotEscaped() {
        for text in [
            "Spotkanie o 15:30 (sala 2), potem obiad!", "Faktura: 3,5 tys. zł – do 12.05.", "Zosia's note #3 - done.",
            "-5 stopni, +48 123, 2024.", "Wynik 3 > 2 & tyle.", "a@b.pl i „cytat”.",
        ] {
            #expect(SpokenWords.escape(text) == text)
        }
    }

    @Test func whatWouldBeReadAsMarkdownIsEscaped() {
        let expected = [
            "- lista": "\\- lista", "+ plus": "\\+ plus", "---": "\\---", "> cytat": "\\> cytat",
            "# nagłówek": "\\# nagłówek", "1. punkt": "1\\. punkt", "12) punkt": "12\\) punkt",
            "*gwiazdki* i _to_": "\\*gwiazdki\\* i \\_to\\_", "`kod` ~~nie~~": "\\`kod\\` \\~\\~nie\\~\\~",
            "[link](x) <b>": "\\[link\\](x) \\<b>", "A &amp; B &#38; C": "A \\&amp; B \\&#38; C",
            "http://a.pl www.b.pl": "http\\://a.pl www\\.b.pl", "a\\b": "a\\\\b",
        ]
        for (text, escaped) in expected {
            #expect(SpokenWords.escape(text) == escaped)
        }
    }
}
