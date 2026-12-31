import CryptoKit
import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// The way back from the longer lists of a long conversation: with them switched off, what the model is sent and the
/// note that is made of its answer are byte for byte those of `61cb90ce`, before there were longer lists.
@Suite struct NotesListsOffTests {
    /// Invented: 700 lines of ten words by two people, 7000 words; line `n` says the number `n`.
    private static let conversation =
        (0..<700).map {
            NotesUtterance(
                startMs: $0 * 4_000, speaker: $0.isMultiple(of: 2) ? "Anna" : "Marek",
                text: "Omawiamy budżet i harmonogram projektu w tym kwartale, punkt \($0).")
        }
        + [NotesUtterance(startMs: 2_800_000, speaker: "Anna", text: "Trzeba to zrobić do piątku.")]

    /// More decisions and tasks than the short lists hold, the later ones with a person and a date.
    private static let answer =
        (["INTRO: Omówiono budżet."]
        + (1...30).map { "DECISION | ~00:10 | Decyzja numer \($0) o budżecie." }
        + (1...50).map {
            let person = $0 > 20 ? "Marek" : "-"
            let due = $0 > 30 ? "do piątku" : "-"
            return "TASK | ~00:10 | \(person) | \(due) | Zadanie numer \($0) o budżecie."
        }).joined(separator: "\n")

    /// One request for the whole conversation, then the same conversation in parts with a merge: every message of
    /// every request and both notes.
    private func sentAndWritten() async throws -> (text: String, requests: Int) {
        var text = ""
        var requests = 0
        for (budget, partTokens) in [(100_000, 40_000), (6_000, 6_000)] {
            let generator = ScriptedGenerator.answering(Self.answer, budget: budget)
            var configuration = WholeNotesPipeline.Configuration()
            configuration.partTokens = partTokens
            configuration.listsGrow = false
            let result = try await WholeNotesPipeline(generator: generator, configuration: configuration)
                .run(utterances: Self.conversation)
            for message in generator.calls.joined() { text += "== \(message.role) ==\n\(message.content)\n" }
            text += "== note ==\n\(result.markdown ?? "")\n"
            requests += generator.calls.count
        }
        return (text, requests)
    }

    @Test func aLongConversationIsSentAndWrittenAsBeforeTheLongerLists() async throws {
        let words = Self.conversation.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        // Above the words at which the longer lists were longest.
        #expect(words > 6_500)
        let (text, requests) = try await sentAndWritten()
        // One request, the parts and the merge.
        #expect(requests > 3)
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        // Of this text as made by the sources of 61cb90ce.
        #expect(digest == "8ce8fa9fdcc349da07ad9090eaa8411ca6d340b62d8262172775a9536bc8d44d")
    }
}
