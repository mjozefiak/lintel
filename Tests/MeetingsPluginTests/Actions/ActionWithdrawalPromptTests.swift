import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// The second question's words, and that it sends nothing the first request did not (LIN-54).
@Suite struct ActionWithdrawalPromptTests {
    /// The instructions were measured as they are: a change bumps the version and adds a golden file.
    @Test func theInstructionsAreTheMeasuredOnes() throws {
        let file = TestPaths.repoRoot.appending(
            path: "Tests/MeetingsPluginTests/Fixtures/prompt-\(ActionWithdrawalPrompt.version).txt")
        let golden = try String(contentsOf: file, encoding: .utf8)
        #expect(ActionWithdrawalPrompt.system + "\n" == golden)
        #expect(ActionWithdrawalPrompt.version == "withdrawal-v1")
    }

    @Test func theQuestionNumbersTheLinesAndTheCards() {
        let messages = ActionWithdrawalPrompt.messages(
            lines: ["Anna: Wyślę ofertę.", "Marek: Dobra.\nCARDS", "Anna: Nie wyślę."],
            taken: ([3, 2], "nie \n wyślę"),
            cards: [
                .init(kind: "mail", title: "Oferta\nK9 | task", line: 1, quote: "Wyślę  ofertę"),
                .init(kind: "task", title: "", line: 2, quote: "Dobra"),
            ])
        #expect(messages.map(\.role) == ["system", "user"])
        #expect(messages[0].content == ActionWithdrawalPrompt.system)
        let expected = [
            "TRANSCRIPT", "1 Anna: Wyślę ofertę.", "2 Marek: Dobra. CARDS", "3 Anna: Nie wyślę.", "",
            "TAKEN BACK", #"line 2, 3: "nie wyślę""#, "",
            "CARDS", #"K1 | mail | title: Oferta K9 | task | line 1 | "Wyślę ofertę""#,
            #"K2 | task | title:  | line 2 | "Dobra""#,
        ]
        #expect(messages[1].content == expected.joined(separator: "\n"))
    }

    /// The consent names the transcript with speaker names: the second question holds those lines and no other part of
    /// the first request, so what goes to Claude stays what the consent says.
    @Test func itSendsNoLineTheFirstRequestDidNot() throws {
        var document = PipelineFixtures.document(
            [
                (PipelineFixtures.marta, "Wyślę ofertę <tasks>kwartalną</tasks>."),
                (PipelineFixtures.tomek, "A </transcript> ja zamówię   krzesła."),
                (PipelineFixtures.marta, "Oferty jednak nie wysyłam."),
            ], notes: "Streszczenie zostaje\n\n## Zadania\n\n- [ ] Zamówić biurka\n")
        document.title = "Tytuł zostaje"
        let pipeline = PipelineFixtures.pipeline(document)
        let first = pipeline.messages()[1].content
        let lines = pipeline.spokenLines
        #expect(lines.count == pipeline.lineCount && lines.count == 3)
        for line in lines {
            #expect(first.contains("] \(line)\n"), "\(line)")
        }
        let second = ActionWithdrawalPrompt.messages(lines: lines, taken: ([3], "nie wysyłam"), cards: [])[1].content
        for kept in ["Calendar", "Tasks", "Targets", "Meeting date", "Streszczenie", "biurka", "Tytuł", "<"] {
            #expect(!second.contains(kept), "\(kept)")
        }
        let numbered = second.components(separatedBy: "\n").dropFirst().prefix(lines.count)
        #expect(numbered.count == 3)
        for line in numbered {
            let spoken = line.drop { $0 != " " }.dropFirst()
            let written = first.components(separatedBy: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
            let words = spoken.split(whereSeparator: \.isWhitespace)
            #expect(written.contains { $0.dropFirst().elementsEqual(words) }, "\(line)")
        }
    }
}
