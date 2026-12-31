import Foundation
import LintelKit
import LintelNotes
import Testing

@testable import NotesPlugin
@testable import VoiceNotesPlugin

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

private func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

/// The exact words of a voice note from the recognition to the screen: through the real store and source into the
/// blocks Notes draws. No word is lost, moved or changed, whatever it looks like.
@MainActor
@Suite("Voice notes: the words on screen", .timeLimit(.minutes(2)))
struct VoiceWordsOnScreenTests {
    private static let vocabulary = [
        "kupić", "mleko", "300", "zł.", "12.", "np.", "-", "+", "---", "===", ">", ">5", "#", "##", "#3", "1.", "12)",
        "|", "||", "|a|", "*", "**nie**", "_to_", "a_b", "`", "```", "~~~", "~~nie~~", "[x]", "[link](x)", "![a](b)",
        "<b>", "</b>", "<http://a.pl>", "http://a.pl/x_y_z", "www.b.pl", "a@b.pl", "&amp;", "&#38;", "&", "\\",
        "\\*", "a\\", "(tak).", "„cytat.”", "15:30", "…", "!", "?", ".", ":)", "[ ]", "{.}", "$", "%", "=", "^", "'",
        "\"", "👍", "ł", "Zośka", "Call", "her?",
    ]

    /// The text of every block as it is drawn: the transcript line of `NoteBlockRow`.
    private func drawn(_ content: NoteContent) -> [(text: String, startMs: Int?)] {
        let document = NoteDocumentModel(id: .live(content.summary.id))
        document.apply(content)
        #expect(document.layerID == NoteDocumentModel.wordsLayerID)
        return document.blocks.map { (String(NoteInline.attributed($0.source).characters), $0.startMs) }
    }

    private func check(_ segments: [SpokenSegment], _ content: NoteContent) {
        let sentences = SpokenText.sentences(from: segments)
        let paragraphs = SpokenWords.paragraphs(of: sentences)
        let blocks = drawn(content)
        #expect(blocks.map(\.startMs) == paragraphs.map { $0.startMs })
        #expect(blocks.map(\.text) == paragraphs.map(\.text))
        #expect(blocks.flatMap { tokens($0.text) } == segments.flatMap { tokens($0.text) })
    }

    @Test func noWordIsLostOrMovedBetweenTheRecognitionAndTheScreen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "lintel-voice-screen-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plugin = VoiceNotesPlugin(context: makeStartContext(keychain: MemoryKeychain(), storage: directory))
        let source = try #require(plugin.noteSources.first)
        let (uuid, _) = try await plugin.library.beginRecording(autoArrange: false)
        try await plugin.library.endRecording(uuid, durationMs: 1_000, reason: .stopped)
        let key = NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid))

        var random = SeededGenerator(state: 3)
        for round in 0..<300 {
            var at = 0
            // The first rounds put each entry of the vocabulary at the start of a note.
            let segments = (0..<Int.random(in: 1...4, using: &random)).map { index in
                var words = (0..<Int.random(in: 1...40, using: &random)).map { _ in
                    Self.vocabulary.randomElement(using: &random) ?? "i"
                }
                if index == 0, round < Self.vocabulary.count { words[0] = Self.vocabulary[round] }
                let start = at
                at += Int.random(in: 100...14_000, using: &random)
                return SpokenSegment(text: words.joined(separator: " "), startMs: start, endMs: at)
            }
            try await plugin.library.saveTranscript(
                SpokenText.sentences(from: segments), of: uuid, language: "pl", speechModel: nil)
            let content = try #require(try await source.content(for: key))
            check(segments, content)
        }
        await plugin.deactivate()
    }
}
