import LintelKit
import Testing

@testable import MeetingsPlugin

/// Characters that read as two words ("½", "℅", "㏂"), and others that are not what they look like, in the transcript,
/// the names and every text of a proposal. The guard reads them all, and must not trap on any.
@Suite struct ActionOddCharacterTests {
    @Test(arguments: [
        "Kupię rurę m½ cala.", "Spotkanie potrwa godzinę½.", "Wyślę raport ℅ Anna.", "I'll call at 9 ㏂ tomorrow.",
        "Kupię rurę a½.",
    ])
    func aSignOfTwoWordsInTheTranscriptKeepsTheAction(_ line: String) {
        #expect(ActionReviewLine.check(line, title: "Rura") != nil)
    }

    @Test(arguments: ["Rura a½", "Rura m½", "Raport ℅", "Demo ㏂"])
    func aSignOfTwoWordsInATitleIsRead(_ title: String) {
        _ = ActionReviewLine.check("Kupię rurę.", title: title)
    }

    /// "Nor㎧" reads as "norm" and "s": the name ends inside one sign, and what stands after it is asked of a name
    /// that begins a line.
    @Test func aNameThatEndsInsideASignIsRead() {
        let line = "Nor㎧ gets the report from me."
        let checker = ActionGuard(
            meeting: ActionGuard.Meeting(
                date: ActionTestFixtures.day(2026, 12, 9),
                speakers: [ActionTestFixtures.speaker("natalia", "Natalia", isSelf: true, channel: .mic)],
                utterances: [ActionTestFixtures.utterance(1, "Natalia", line)],
                inviteGuests: [ActionGuard.Guest(name: "Norm Reed", address: "norm@firma.example")]))
        let kept = checker.check([
            ActionGuard.Proposal(
                kind: .mail, quote: line, speaker: "Natalia", title: "Report", to: [ActionPerson(name: "Norm")])
        ]).kept
        #expect(kept.count == 1)
    }

    private static let signs = [
        "½", "¼", "⅞", "℅", "℀", "㏂", "㏘", "㎧", "ﷺ", "…", "²", "①", "ﬁ", "№", "İ", "％", "＠", "．", "\u{0301}",
        "\u{0345}", "\u{00AD}", "\u{200B}", "\u{202E}", "\u{FEFF}", "😀",
    ]
    private static let words = [
        "Anna", "Will", "Grace", "Nowak", "I'll", "send", "move", "change", "wyślę", "nie", "założę", "ticket",
        "raport",
        "spotkanie", "call", "at", "o", "na", "from", "to", "and", "3", "14", "25", "000", "14:30", "pm", "tys", "wpół",
        "quarter", "trzeciej", "piątek", "Friday", "3.12", "maja", "@", ".", ",", "-", "/", "małpa", "kropka", "firma",
        "pl", "www", "https://",
    ]

    /// Up to eight words; a sign stands beside one of them, inside it or alone.
    private static func line(_ random: inout some RandomNumberGenerator) -> String {
        var line: [String] = []
        for _ in 0...Int.random(in: 0..<8, using: &random) {
            var word = words.randomElement(using: &random) ?? ""
            if Bool.random(using: &random) {
                let sign = signs.randomElement(using: &random) ?? ""
                let cut = word.index(word.startIndex, offsetBy: Int.random(in: 0...word.count, using: &random))
                word.insert(contentsOf: sign, at: cut)
            }
            line.append(word)
        }
        return line.joined(separator: " ")
    }

    /// Whole meetings, the same ones in every run.
    @Test func meetingsOfOddCharactersEndInAnAnswer() {
        var random = SeededGenerator(seed: 396)
        for _ in 0..<40 {
            let lines = (0..<4).map { _ in Self.line(&random) }
            let names = (0..<3).map { _ in Self.line(&random) }
            let checker = ActionGuard(
                meeting: ActionGuard.Meeting(
                    date: ActionTestFixtures.day(2026, 12, 9),
                    speakers: [
                        ActionTestFixtures.speaker("natalia", "Natalia", isSelf: true, channel: .mic),
                        ActionTestFixtures.speaker("other", names[0]),
                    ],
                    utterances: lines.enumerated().map {
                        ActionTestFixtures.utterance($0.offset + 1, "Natalia", $0.element)
                    },
                    inviteGuests: [ActionGuard.Guest(name: names[1], address: "guest@firma.example")]))
            let proposals = lines.map { line in
                ActionGuard.Proposal(
                    kind: .mail, quote: line, speaker: "Natalia", title: Self.line(&random), description: line,
                    assignee: ActionPerson(name: names[0]), to: [ActionPerson(name: names[1])],
                    participants: [ActionPerson(name: names[2])], toEmails: ["guest@firma.example"], datePhrase: line,
                    time: "14:00", timePhrase: line, condition: line, links: [line])
            }
            let result = checker.check(proposals)
            let withdrawn = lines.compactMap { checker.withdrawal(kind: .mail, title: "Raport", quote: $0) }
            _ = ActionMerger.merge(result.kept, withdrawing: withdrawn)
            #expect(result.report.proposed == proposals.count)
        }
    }

    /// SplitMix64, so that a failure can be run again.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }
}
