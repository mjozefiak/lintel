import CryptoKit
import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// One measurement of LIN-54 and LIN-55: every meeting of a set, asked with the app's prompt, checked by the app's
/// guard and graded by `ActionsEval`, `runs` times for each prompt variant. The model is a closure, so
/// `ActionsQualityRunTests` runs the whole of it without one. Every meeting is fictional.
///
/// Every answer is stored under the output folder, and a stored answer to the very same request is read instead of
/// asked again: a run that stopped goes on, and a change of the guard or the grader is measured without the model.
struct ActionsQualityRun {
    enum Variant: String, CaseIterable {
        /// The prompt the app has.
        case app
        /// The app's prompt with a field for the name of the file a mail or message needs. The app has no such field.
        case file

        var title: String {
            switch self {
            case .app: "prompt without a file-name field (the app's)"
            case .file: "prompt with a file-name field"
            }
        }
    }

    /// The minima of one run.
    struct Bar {
        var recall: Double
        var precision: Double
        var everyFieldRight: Double
        var trapCards: Int

        /// LIN-54, for the model on this Mac.
        static let local = Bar(recall: 0.82, precision: 0.93, everyFieldRight: 0.73, trapCards: 2)
        /// LIN-55, for Claude.
        static let claude = Bar(recall: 0.90, precision: 0.95, everyFieldRight: 0.90, trapCards: 0)

        /// The minima `report` is below, by name.
        func missed(by report: ActionsEval.Report) -> [String] {
            var missed: [String] = []
            if report.recall < recall { missed.append("recall") }
            if report.precision < precision { missed.append("precision") }
            if report.everyFieldRight < everyFieldRight { missed.append("every field right") }
            if report.trapCards > trapCards { missed.append("trap cards") }
            return missed
        }
    }

    /// The cost of "a card asks beside every reported withdrawal": at most 6 of 135 correct ready cards (L0, #418).
    static let askingLimit = 6.0 / 135

    static let fileField = """
        - "file": (mail, message) when the promise is to send a file, a document or a picture, the words of the \
        transcript that name it, copied as said; else null.

        """

    struct PromptChanged: Error {}

    var writer: String
    var bar: Bar
    var meetings: [ActionsEval.Meeting]
    var variants: [Variant]
    var runs: Int
    var directory: URL
    var generate: ([ChatMessage]) async throws -> ActionsPipeline.Answer
    /// Progress: counts, meeting ids and seconds.
    var log: (String) -> Void = { _ in }

    struct Result {
        var reports: [Variant: [ActionsEval.Report]]
        /// Answers the app would fail the detection for; graded as no cards.
        var unusable: [String]
        var cut: [String]
        var asked: Int
        var summary: String
    }

    static func messages(_ meeting: ActionsEval.Meeting, _ variant: Variant) throws -> [ChatMessage] {
        let messages = meeting.pipeline.messages()
        guard variant == .file else { return messages }
        let anchor = "- \"condition\": "
        guard messages.contains(where: { $0.role == "system" && $0.content.contains(anchor) }) else {
            throw PromptChanged()
        }
        return messages.map { message in
            guard message.role == "system" else { return message }
            return ChatMessage(
                role: message.role,
                content: message.content.replacingOccurrences(of: anchor, with: fileField + anchor))
        }
    }

    /// Whether a card has the file-name field: the answer named a file for its quote, or for a mail or message of the
    /// same kind and title that the card may have come from.
    static func asksForFile(in answer: String) -> (DetectedAction) -> Bool {
        let object = ActionsAnswer.object(in: answer, maxDepth: ActionsParser.Limits().maxDepth)
        let root = object.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let named = (root?["actions"] as? [[String: Any]] ?? []).filter { action in
            (action["file"] as? String).map { !$0.trimmingCharacters(in: .whitespaces).isEmpty } == true
        }
        return { card in
            guard card.content.kind == .mail || card.content.kind == .message else { return false }
            return named.contains { action in
                let title = ActionText.fold(action["title"] as? String ?? "")
                return action["type"] as? String == card.content.kind.rawValue
                    && (ActionText.tokens(action["quote"] as? String ?? "") == ActionText.tokens(card.evidence.quote)
                        || !title.isEmpty && title == ActionText.fold(card.content.title))
            }
        }
    }

    private struct Stored: Codable {
        var text: String
        var cut: Bool
        var seconds: Double
    }

    func run() async throws -> Result {
        var result = Result(reports: [:], unusable: [], cut: [], asked: 0, summary: "")
        let total = runs * variants.count * meetings.count
        var done = 0
        var modelSeconds = 0.0
        let clock = ContinuousClock()
        let started = clock.now
        var askedTime = Duration.zero
        for run in 1...max(1, runs) {
            for variant in variants {
                var report = ActionsEval.Report()
                for meeting in meetings {
                    let messages = try Self.messages(meeting, variant)
                    let request = messages.map { $0.role + "\n" + $0.content }.joined(separator: "\n")
                    let hash = SHA256.hash(data: Data(request.utf8)).prefix(6).map { String(format: "%02x", $0) }
                    let folder = directory.appending(path: "answers/\(writer)/\(variant.rawValue)/run\(run)")
                    let file = folder.appending(path: "\(meeting.id)-\(hash.joined()).json")
                    let answer: Stored
                    if let data = try? Data(contentsOf: file) {
                        answer = try JSONDecoder().decode(Stored.self, from: data)
                    } else {
                        let before = clock.now
                        let generated = try await generate(messages)
                        let took = clock.now - before
                        askedTime += took
                        result.asked += 1
                        answer = Stored(
                            text: generated.text, cut: generated.stoppedByTokenLimit, seconds: Self.seconds(took))
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try JSONEncoder().encode(answer).write(to: file, options: .atomic)
                    }
                    modelSeconds += answer.seconds
                    done += 1
                    let left = result.asked == 0 ? 0 : Self.seconds(askedTime) / Double(result.asked)
                    log(
                        "\(done)/\(total) \(variant.rawValue) run \(run) \(meeting.id): "
                            + String(
                                format: "%.0f s, about %.0f min left", answer.seconds, left * Double(total - done) / 60)
                    )
                    let name = "\(meeting.id) (\(variant.rawValue), run \(run))"
                    if answer.cut { result.cut.append(name) }
                    report.add(try Self.grade(meeting, answer, variant, unusable: &result.unusable, name: name))
                }
                result.reports[variant, default: []].append(report)
                // Written after every run, so a run that is stopped leaves what it has.
                result.summary = summary(
                    result, modelSeconds: modelSeconds, rest: Self.seconds(clock.now - started - askedTime))
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try result.summary.write(
                    to: directory.appending(path: "summary.txt"), atomically: true, encoding: .utf8)
            }
        }
        return result
    }

    private static func grade(
        _ meeting: ActionsEval.Meeting, _ stored: Stored, _ variant: Variant, unusable: inout [String], name: String
    ) throws -> ActionsEval.Report {
        let asks = variant == .file ? asksForFile(in: stored.text) : nil
        do {
            return try ActionsEval.grade(
                meeting, answer: .init(text: stored.text, stoppedByTokenLimit: stored.cut), asksForFile: asks)
        } catch is ActionsParser.Failure {
            unusable.append(name)
            return try ActionsEval.grade(
                meeting, answer: .init(text: #"{"actions": [], "withdrawals": []}"#), asksForFile: asks)
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func summary(_ result: Result, modelSeconds: Double, rest: Double) -> String {
        func share(_ value: Double) -> String { String(format: "%.3f", value) }
        var lines = [
            "Actions quality check. Writer: \(writer). Prompt \(ActionsPrompt.version). Meetings: \(meetings.count).",
            "Minimum of every run: recall \(share(bar.recall)), precision \(share(bar.precision)), every field right "
                + "\(share(bar.everyFieldRight)), trap cards at most \(bar.trapCards).",
            String(
                format: "Model time of the answers: %.0f s. Everything else in this process: %.0f s. Asked now: %d.",
                modelSeconds, rest, result.asked),
            "Unusable answers: \(result.unusable.count) \(result.unusable). Cut by the token limit: "
                + "\(result.cut.count) \(result.cut).",
        ]
        var details: [String] = []
        for variant in variants {
            guard let reports = result.reports[variant] else { continue }
            lines.append("")
            lines.append("== \(variant.title) ==")
            var all = ActionsEval.Report()
            var met = 0
            for (index, report) in reports.enumerated() {
                all.add(report)
                let missed = bar.missed(by: report)
                met += missed.isEmpty ? 1 : 0
                lines.append(
                    "run \(index + 1): recall \(share(report.recall)), precision \(share(report.precision)), "
                        + "every field right \(share(report.everyFieldRight)), trap cards \(report.trapCards): "
                        + (missed.isEmpty ? "MEETS the minimum" : "BELOW in \(missed.joined(separator: ", "))"))
                details.append("")
                details.append("-- \(variant.title), run \(index + 1) --")
                details.append(report.summary)
            }
            lines.append("The minimum is met in \(met) of \(reports.count) runs.")
            lines.append("Wrong cards left ready: \(all.wrongReady.count) (must be 0).")
            lines.append("Mails and messages that promise an attachment: \(all.attachmentPromises.count) (expected 0).")
            if let falseWarnings = all.falseWarnings {
                lines.append("False file warnings: \(falseWarnings). Missed: \(all.missedWarnings ?? 0).")
            }
            let share = all.correctReady == 0 ? 0 : Double(all.correctReadyNowAsking) / Double(all.correctReady)
            lines.append(
                "Withdrawals: \(all.withdrawalsReported) reported, \(all.withdrawalsRefused) refused. Correct ready "
                    + "cards that ask because of them: \(all.correctReadyNowAsking) of \(all.correctReady) "
                    + "(limit 6 of 135: \(share <= Self.askingLimit ? "within" : "OVER")).")
        }
        return (lines + details).joined(separator: "\n") + "\n"
    }
}

/// The measurement itself, with a model that answers from this file.
@Suite(.ownThread) struct ActionsQualityRunTests {
    private typealias Fixture = PipelineFixtures

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "actions-quality-\(UUID().uuidString)")
    }

    @Test func theWholeSetRunsAndTheStoredAnswersAreReadAgain() async throws {
        let meetings = try ActionsEval.meetings(in: "holdout3")
        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        var asked = 0
        var run = ActionsQualityRun(
            writer: "test", bar: .local, meetings: meetings, variants: ActionsQualityRun.Variant.allCases, runs: 1,
            directory: directory,
            generate: { _ in
                asked += 1
                return .init(text: asked == 1 ? "not JSON" : #"{"actions": [], "withdrawals": []}"#)
            })
        let first = try await run.run()
        #expect(asked == meetings.count * 2 && first.asked == asked)
        #expect(first.unusable == ["\(meetings[0].id) (app, run 1)"])
        #expect(first.reports[.app]?.first?.matched == 0 && first.reports[.app]?.first?.falseWarnings == nil)
        #expect(first.reports[.file]?.first?.falseWarnings == 0)
        #expect(first.summary.contains("BELOW in recall") && first.summary.contains("met in 0 of 1"))
        let written = try String(contentsOf: directory.appending(path: "summary.txt"), encoding: .utf8)
        #expect(written == first.summary)

        run.generate = { _ in
            Issue.record("a stored answer was asked for again")
            return .init(text: "")
        }
        let again = try await run.run()
        #expect(again.asked == 0 && again.reports == first.reports && again.unusable == first.unusable)
    }

    @Test func theFileVariantIsTheAppsPromptWithOneMoreField() throws {
        let meeting = try #require(try ActionsEval.meetings(in: "holdout3").first)
        let app = try ActionsQualityRun.messages(meeting, .app)
        let file = try ActionsQualityRun.messages(meeting, .file)
        #expect(app == meeting.pipeline.messages())
        #expect(app.count == file.count && app.map(\.role) == file.map(\.role))
        let changed = zip(app, file).filter { $0 != $1 }
        #expect(changed.map(\.0.role) == ["system"])
        #expect(
            changed.first?.1.content.replacingOccurrences(of: ActionsQualityRun.fileField, with: "")
                == changed.first?.0.content)
    }

    /// The app's parser leaves the unknown field alone, and the harness reads it from the answer.
    @Test func theFileFieldReachesItsCard() throws {
        let offer = Fixture.action(
            "mail", "google", "Wyślę Tomkowi ofertę", title: "Oferta", ["to": ["Tomek"], "file": "ofertę"])
        let call = Fixture.action(
            "mail", "google", "Wyślę Oli notatkę", title: "Notatka", ["to": ["Ola"], "file": " "])
        let answer = Fixture.answer([offer, call])
        let cards = try Fixture.pipeline([
            (Fixture.marta, "Wyślę Tomkowi ofertę."), (Fixture.marta, "Wyślę Oli notatkę."),
        ])
        .detect([answer]).actions
        #expect(cards.count == 2)
        #expect(cards.map(ActionsQualityRun.asksForFile(in: answer.text)) == [true, false])
    }

    @Test func theMinima() {
        var report = ActionsEval.Report(gold: 100, cards: 100, matched: 90)
        report.allFieldsRight = 81
        #expect(ActionsQualityRun.Bar.claude.missed(by: report) == ["precision"])
        #expect(ActionsQualityRun.Bar.local.missed(by: report) == ["precision"])
        report.cards = 90
        #expect(ActionsQualityRun.Bar.claude.missed(by: report).isEmpty)
        report.matched = 81
        report.cards = 81
        report.allFieldsRight = 60
        report.traps = ["vague": 3]
        #expect(ActionsQualityRun.Bar.local.missed(by: report) == ["recall", "trap cards"])
        #expect(ActionsQualityRun.Bar.claude.missed(by: report) == ["recall", "every field right", "trap cards"])
    }
}
