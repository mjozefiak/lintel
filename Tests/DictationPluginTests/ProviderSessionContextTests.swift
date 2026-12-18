import Foundation
import LintelSpeech
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelProviders

/// What the privacy page says in its row "what can leave" for dictation (claim `privacy-dictation-provider`, LIN-117):
/// a dictation session sends the dictated text and at most 300 characters from the end of the part before it, to
/// the provider the user chose, and nothing else of theirs (that nothing else is in the request is also pinned by
/// `ProviderFormatterTests`, which check the bytes). Checked through the real `DictationSession` with a fake
/// engine, a fake recording and a fake provider process (nothing real starts, no network). The words are invented.
@Suite(.timeLimit(.minutes(1))) struct ProviderSessionContextTests {
    private static let second = AudioFormat.sampleRate

    /// Answers each closed segment with the next prepared text, in the order the segments were said.
    private final class ScriptedEngine: SpeechEngine {
        private let texts: [String]
        private let next = Mutex(0)
        init(_ texts: [String]) { self.texts = texts }
        var isLoaded: Bool { true }
        func load(modelFolder: URL) async throws {}
        func transcribe(_ samples: [Float]) async throws -> TranscriptSegment {
            let index = next.withLock { value -> Int in
                defer { value += 1 }
                return value
            }
            return TranscriptSegment(text: texts[min(index, texts.count - 1)])
        }
        func transcribe(_ samples: [Float], options _: SpeechRequestOptions) async throws -> TranscriptSegment {
            try await transcribe(samples)
        }
        func unload() async {}
    }

    /// What one request to the provider carried, read from its stdin like the provider reads it.
    private struct Request {
        let stdin: String
        let arguments: [String]

        /// The last `<transcript>` block (the examples before it are fixed text of Lintel's).
        var transcript: String {
            stdin.components(separatedBy: "<transcript>").last?.components(separatedBy: "</transcript>").first ?? ""
        }
        /// The last `<context>` block, `nil` when the request has none.
        var context: String? {
            let parts = stdin.components(separatedBy: "<context>")
            guard parts.count > 1 else { return nil }
            return parts.last?.components(separatedBy: "</context>").first
        }
        var contextBlocks: Int { stdin.components(separatedBy: "<context>").count - 1 }
    }

    /// Runs one dictation (speech over the given sample ranges of a recording of `seconds` seconds, nine by default) and returns what the provider got.
    private static func dictate(segments texts: [String], speech: [Range<Int>], seconds: Double = 9) async throws
        -> [Request]
    {
        let process = FakeProviderProcess { _, spec in
            let input = String(decoding: spec.stdin, as: UTF8.self)
            let text = input.components(separatedBy: "<transcript>").last?.components(separatedBy: "</transcript>")
                .first
            return FakeProviderProcess.output(answer: text ?? "")
        }
        let selection = DictationSettings.ProviderSelection(provider: .claudeCode, model: "sonnet")
        let formatter = ProviderFormatter(
            runner: FakeProviderProcess.runner(process), selection: selection, level: .standard,
            currentSelection: { selection })
        let session = DictationSession(
            audio: ScriptedAudioInput(seconds: seconds), vad: RangeVAD(speech), engine: ScriptedEngine(texts),
            formatter: formatter, modelFolder: URL(filePath: "/tmp/none"))
        try await session.start()
        _ = try await session.finish()
        return process.specs.map { Request(stdin: String(decoding: $0.stdin, as: UTF8.self), arguments: $0.arguments) }
    }

    private static func words(_ prefix: String, _ range: ClosedRange<Int>) -> [String] {
        range.map { prefix + String(format: "%03d", $0) }
    }

    @Test func aLongDictationSendsEachPartWithAtMostTheLast300CharactersOfThePartBefore() async throws {
        let spoken = Self.words("slowo", 1...130)
        let second = Self.second
        // One segment of 130 words without a full stop: the segmenter cuts it into 60, 60 and 10 words.
        let requests = try await Self.dictate(
            segments: [spoken.joined(separator: " ")], speech: [second..<(3 * second)])
        let parts = [spoken[0..<60], spoken[60..<120], spoken[120..<130]].map { $0.joined(separator: " ") }
        #expect(parts[0].count > 300 && parts[1].count > 300, "the earlier parts are long enough to be cut")
        #expect(requests.count == 3)

        func request(for part: String) throws -> Request {
            try #require(requests.first { $0.transcript == part }, "a request carrying exactly this part")
        }
        // The dictated text itself goes whole, the first part without any context.
        let first = try request(for: parts[0])
        #expect(first.context == nil && first.contextBlocks == 0)
        // Every later part brings the end of the raw part before it: the last 300 characters, not more.
        for index in 1..<parts.count {
            let sent = try request(for: parts[index])
            let previous = parts[index - 1]
            #expect(sent.contextBlocks == 1)
            #expect(sent.context == String(previous.suffix(300)))
            #expect(sent.context?.count == 300)
            #expect(!sent.stdin.contains(String(previous.prefix(20))), "the start of the earlier part stays behind")
        }
        // Nothing of the dictation is in the command line, and the model is the chosen one.
        for sent in requests {
            #expect(sent.arguments.contains("sonnet"))
            #expect(!sent.arguments.joined(separator: " ").contains("slowo"))
        }
    }

    @Test func aShorterEarlierPartIsSentWholeAndNeverPaddedOrJoinedWithOlderText() async throws {
        // Three parts, each of them under 300 characters: 45 short words, a pause of 3 s, 42 words (the segmenter
        // closes a part at the end of a spoken segment once it has 40 words), a pause of 3 s, 5 words.
        let earlier = Self.words("ab", 1...45)
        let later = Self.words("cd", 1...42)
        let last = Self.words("ef", 1...5)
        let second = Self.second
        let requests = try await Self.dictate(
            segments: [earlier.joined(separator: " "), later.joined(separator: " "), last.joined(separator: " ")],
            speech: [second..<(3 * second), (6 * second)..<(8 * second), (11 * second)..<(13 * second)],
            seconds: 15)
        let partOne = earlier.joined(separator: " ")
        let partTwo = later.joined(separator: " ")
        let partThree = last.joined(separator: " ")
        #expect(partOne.count < 300 && partTwo.count < 300)
        #expect(requests.count == 3)
        let one = try #require(requests.first { $0.transcript == partOne })
        let two = try #require(requests.first { $0.transcript == partTwo })
        let three = try #require(requests.first { $0.transcript == partThree })
        #expect(one.context == nil)
        #expect(two.context == partOne, "the whole earlier part, because it is shorter than 300 characters")
        #expect(two.contextBlocks == 1)
        // Only the part right before: the first part (older) is not joined to the second.
        #expect(three.context == partTwo, "the part before, not padded with the one before that")
        #expect(three.contextBlocks == 1)
        #expect(!three.stdin.contains("ab001"), "nothing of the part two steps back")
    }
}
