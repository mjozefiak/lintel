import Foundation
import Testing

@testable import LintelNotes

private func segment(_ text: String, _ startMs: Int = 0, _ endMs: Int = 1_000) -> SpokenSegment {
    SpokenSegment(text: text, startMs: startMs, endMs: endMs)
}

private func texts(_ segments: [SpokenSegment]) -> [String] { SpokenText.sentences(from: segments).map(\.text) }

private func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

/// A deterministic generator, so a failing case is the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@Suite struct SentencesTests {
    @Test func noWordIsLostOrMovedBetweenRecognitionAndParagraphs() {
        let vocabulary = [
            "kupić", "mleko", "300", "zł.", "12.", "05", "np.", "Anna,", "call", "her?", "no!", "a…", "„cytat.”", "r.",
            "J.", "i", "Potem", ".", "3,5", "o", "17:30.", "dalej,", "ok.", "(tak).", "  ",
        ]
        var random = SeededGenerator(state: 1)
        for _ in 0..<500 {
            var at = 0
            let segments = (0..<Int.random(in: 0...8, using: &random)).map { _ in
                let words = (0..<Int.random(in: 0...60, using: &random)).map { _ in
                    vocabulary.randomElement(using: &random) ?? "i"
                }
                at += Int.random(in: 0...4_000, using: &random)
                let start = at
                at += Int.random(in: 0...14_000, using: &random)
                return segment(words.joined(separator: " "), start, at)
            }
            let sentences = SpokenText.sentences(from: segments)
            #expect(sentences.flatMap { tokens($0.text) } == segments.flatMap { tokens($0.text) })
            #expect(sentences.map(\.paragraph) == sentences.map(\.paragraph).sorted())
            #expect(sentences.first.map { $0.paragraph == 0 } ?? true)
            for sentence in sentences {
                #expect(sentence.words.count == tokens(sentence.text).count)
                for (word, token) in zip(sentence.words, tokens(sentence.text)) {
                    #expect(sentence.text.dropFirst(word.offset).hasPrefix(token))
                    #expect(word.startMs <= word.endMs)
                }
                #expect(sentence.startMs <= sentence.endMs)
            }
        }
    }

    @Test func aNumberCutBetweenTwoSegmentsStaysInOneSentence() {
        #expect(texts([segment("Faktura na 3", 0, 900), segment("500 złotych.", 900, 2_000)]).count == 1)
        #expect(texts([segment("Spotkanie 12.", 0, 900), segment("05 o dziewiątej.", 900, 2_000)]).count == 1)
        #expect(texts([segment("Termin to 3.", 0, 900), segment("maja albo później.", 900, 2_000)]).count == 1)
    }

    @Test func abbreviationsDatesTimesAndInitialsDoNotEndASentence() {
        for text in [
            "Weź np. Mleko i chleb.", "Na ul. Długiej jest remont.", "Pan J. Kowalski dzwonił.",
            "Zebranie o godz. 17 jest odwołane.", "W 2026 r. ruszamy.", "Koszt ok. 300 zł netto.",
            "Ask Mr. Smith about it.", "Spotkanie 12.05 o 9:30 rano.",
        ] {
            #expect(texts([segment(text)]) == [text], "\(text)")
        }
    }

    @Test func sentencesEndAtStopsQuestionsAndExclamations() {
        #expect(
            texts([segment("Kosztuje 300. Potem zadzwoń! Czy tak? „Tak.” Dobrze")])
                == ["Kosztuje 300.", "Potem zadzwoń!", "Czy tak?", "„Tak.”", "Dobrze"])
        #expect(texts([segment("No nie wiem… może jutro.")]) == ["No nie wiem… może jutro."])
    }

    @Test func aSentenceOverThirtyTwoWordsIsCutAtTheCommaNearestItsMiddle() {
        var words = (1...40).map { "w\($0)" }
        words[4] += ","
        words[21] += ","
        words[35] += ","
        let sentences = texts([segment(words.joined(separator: " "))])
        #expect(sentences == [words[0...21].joined(separator: " "), words[22...39].joined(separator: " ")])
    }

    @Test func thirtyTwoWordsAreNotCutAndALongSentenceWithoutACommaStaysWhole() {
        var words = (1...32).map { "w\($0)" }
        words[15] += ","
        #expect(texts([segment(words.joined(separator: " "))]).count == 1)
        let long = (1...80).map { "w\($0)" }.joined(separator: " ")
        #expect(texts([segment(long)]) == [long])
    }

    @Test func aNewParagraphStartsAtTheFirstSentenceEndAfter330Characters() {
        let sentence = "A" + String(repeating: "a", count: 98) + "."
        let joined = SpokenText.sentences(from: [
            segment([String](repeating: sentence, count: 8).joined(separator: " "))
        ])
        // 100, 201, 302, 403 characters: the fourth sentence passes 330, the fifth starts the next paragraph.
        #expect(joined.map(\.paragraph) == [0, 0, 0, 0, 1, 1, 1, 1])
    }

    @Test(arguments: [(119, 2_000, 0), (120, 2_000, 1), (120, 1_999, 0)])
    func aPauseStartsAParagraphOnlyWhenItIsLongEnoughAndTheParagraphIsToo(
        characters: Int, pause: Int, second: Int
    ) {
        let first = String(repeating: "a", count: characters - 1) + "."
        let sentences = SpokenText.sentences(from: [
            segment(first, 0, 5_000), segment("Druga.", 5_000 + pause, 6_000 + pause),
        ])
        #expect(sentences.map(\.paragraph) == [0, second])
    }

    @Test func wordTimesComeFromTheModelAndAreSharedByCharactersWithout() {
        let timed = SpokenSegment(
            text: "Ala ma", startMs: 0, endMs: 1_000,
            words: [
                SpokenWord(text: "Ala", startMs: 100, endMs: 300), SpokenWord(text: "ma", startMs: 700, endMs: 900),
            ])
        #expect(SpokenText.sentences(from: [timed]).first?.words.map(\.startMs) == [100, 700])
        #expect(
            SpokenText.sentences(from: [segment("Ala ma", 1_000, 7_000)]).first?.words.map(\.startMs) == [1_000, 5_000])
        // Times that do not match the text are not used: the text is what is kept.
        var short = timed
        short.words = [SpokenWord(text: "Ala", startMs: 100, endMs: 300)]
        #expect(SpokenText.sentences(from: [short]).first?.words.map(\.startMs) == [0, 666])
    }

    @Test func theTitleIsTheFirstSixWords() {
        let sentences = SpokenText.sentences(from: [segment("Trzeba kupić mleko. I jeszcze chleb oraz masło.")])
        #expect(SpokenText.title(of: sentences) == "Trzeba kupić mleko. I jeszcze chleb")
        #expect(SpokenText.title(of: []) == nil)
        #expect(SpokenText.sentences(from: [segment("   ")]).isEmpty)
    }
}
