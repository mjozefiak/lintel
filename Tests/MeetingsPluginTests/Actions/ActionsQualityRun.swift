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
        /// The prompt the app sends (`ActionsPrompt.asksForFile`).
        case app
        /// The app's other prompt: with the field for the name of a needed file when the sent one has none, else without.
        case other

        var asksForFile: Bool { self == .app ? ActionsPrompt.asksForFile : !ActionsPrompt.asksForFile }
    }

    /// `LINTEL_ACTIONS_OWN_PROMISES`: `1` with the sentences about the user's own tasks, `0` without them, not set as
    /// the app sends; `nil` for anything else, so that a typo does not measure the other prompt.
    static func ownPromises(_ value: String?) -> Bool? {
        switch value {
        case nil: ActionsPrompt.ownPromisesAreTasks
        case "1": true
        case "0": false
        default: nil
        }
    }

    private func title(_ variant: Variant) -> String {
        let version = ActionsPrompt.version(
            asksForFile: variant.asksForFile, ownPromisesAreTasks: ownPromisesAreTasks)
        let isTheApps = variant == .app && ownPromisesAreTasks == ActionsPrompt.ownPromisesAreTasks
        return "prompt \(version)" + (isTheApps ? " (the app's)" : "")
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

    /// Why the check fails; empty when it passes.
    func failures(of result: Result) -> [String] {
        var failures: [String] = []
        if !result.unusable.isEmpty {
            let total = max(1, runs) * variants.count * meetings.count
            failures.append(
                "\(result.unusable.count) of \(total) answers are missing (the app would fail these detections): "
                    + "\(result.unusable)")
        }
        for variant in variants {
            for (index, report) in (result.reports[variant] ?? []).enumerated() {
                let name = "\(title(variant)), run \(index + 1)"
                let missed = bar.missed(by: report)
                if !missed.isEmpty {
                    failures.append("\(name): below the minimum in \(missed.joined(separator: ", "))")
                }
                if !report.failingReady.isEmpty {
                    failures.append("\(name): wrong cards left ready: \(report.failingReady)")
                }
                if !report.attachmentPromises.isEmpty {
                    failures.append("\(name): a body promises an attachment: \(report.attachmentPromises)")
                }
            }
        }
        return failures
    }

    /// Every ready card with a wrong person or day, per prompt, with the runs that made it. They fail nothing: the owner
    /// judges them before actions are switched on (decision of 2026-12-23).
    func toJudge(_ result: Result) -> [String] {
        var lines: [String] = []
        for variant in variants {
            var cases: [(judged: ActionsEval.Judged, runs: [String])] = []
            for (index, report) in (result.reports[variant] ?? []).enumerated() {
                for judged in report.toJudge {
                    if let at = cases.firstIndex(where: { $0.judged == judged }) {
                        cases[at].runs.append("\(index + 1)")
                    } else {
                        cases.append((judged, ["\(index + 1)"]))
                    }
                }
            }
            let count = { (part: ActionsEval.Judged.Part) in cases.filter { $0.judged.part == part }.count }
            lines.append("\(title(variant)): wrong person \(count(.person)), wrong day \(count(.day))")
            lines += cases.map { one in
                "  \(one.judged.card) «\(one.judged.quote)»: \(one.judged.field) on the card is \(one.judged.onCard), "
                    + "should be \(one.judged.expected) (runs \(one.runs.joined(separator: ", ")))"
            }
        }
        return lines
    }

    var writer: String
    var bar: Bar
    var meetings: [ActionsEval.Meeting]
    var variants: [Variant]
    var runs: Int
    var directory: URL
    var generate: ([ChatMessage]) async throws -> ActionsPipeline.Answer
    /// Progress: counts, meeting ids and seconds.
    var log: (String) -> Void = { _ in }
    /// The sentences about the user's own tasks; they change the text only with a tracker, which the set's targets have.
    var ownPromisesAreTasks = ActionsPrompt.ownPromisesAreTasks

    struct Result {
        var reports: [Variant: [ActionsEval.Report]]
        /// Answers the app would fail the detection for; graded as no cards.
        var unusable: [String]
        var cut: [String]
        var asked: Int
        var summary: String
    }

    /// The app's request; for the other variant, or with the other state of the sentences about own tasks, with the
    /// other system text.
    static func messages(
        _ meeting: ActionsEval.Meeting, _ variant: Variant,
        ownPromisesAreTasks: Bool = ActionsPrompt.ownPromisesAreTasks
    ) -> [ChatMessage] {
        let messages = meeting.pipeline.messages()
        guard variant == .other || ownPromisesAreTasks != ActionsPrompt.ownPromisesAreTasks else { return messages }
        let system = ActionsPrompt.systemText(
            trackers: ActionsPrompt.trackers(ActionsEval.targets.map(\.promptTarget)), asksForFile: variant.asksForFile,
            ownPromisesAreTasks: ownPromisesAreTasks)
        return messages.map { $0.role == "system" ? ChatMessage(role: $0.role, content: system) : $0 }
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
                    let messages = Self.messages(meeting, variant, ownPromisesAreTasks: ownPromisesAreTasks)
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
        let asks: ((DetectedAction) -> Bool)? = variant.asksForFile ? { $0.content.flags.needsFile } : nil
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
        let sent = ActionsPrompt.version(
            asksForFile: ActionsPrompt.asksForFile, ownPromisesAreTasks: ownPromisesAreTasks)
        var lines = [
            "Actions quality check. Writer: \(writer). Prompt \(sent). Meetings: \(meetings.count).",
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
            lines.append("== \(title(variant)) ==")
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
                details.append("-- \(title(variant)), run \(index + 1) --")
                details.append(report.summary)
            }
            lines.append("The minimum is met in \(met) of \(reports.count) runs.")
            lines.append(
                "Wrong cards left ready: \(all.wrongReady.count). Of them failing the check: "
                    + "\(all.failingReady.count) (must be 0).")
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
        lines.append("")
        lines.append("== For the owner to judge: ready cards with a wrong person or day ==")
        lines.append(
            "A passing check does not mean that actions can be switched on: the owner judges this list first "
                + "(decision of 2026-12-23).")
        lines += toJudge(result)
        lines.append("")
        // A run that was stopped must not read as a pass.
        let measured = result.reports.values.map(\.count).reduce(0, +)
        let all = max(1, runs) * variants.count
        let failures = failures(of: result)
        if measured < all {
            lines.append("== The check: not finished, \(measured) of \(all) runs measured ==")
        } else {
            lines.append("== The check: \(failures.isEmpty ? "PASSES" : "FAILS") ==")
        }
        lines += failures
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
        #expect(first.reports[.app]?.first?.matched == 0)
        // File warnings are measured only by the prompt that asks for a file.
        for variant in ActionsQualityRun.Variant.allCases {
            #expect(first.reports[variant]?.first?.falseWarnings == (variant.asksForFile ? 0 : nil))
        }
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

    /// Both prompts of the app: the one it sends and the one it does not. The file field is in exactly one of them,
    /// once.
    @Test func theVariantsAreTheTwoPromptsOfTheApp() throws {
        let meeting = try #require(try ActionsEval.meetings(in: "holdout3").first)
        let sent = ActionsQualityRun.messages(meeting, .app)
        let other = ActionsQualityRun.messages(meeting, .other)
        #expect(sent == meeting.pipeline.messages())
        #expect(sent.map(\.role) == other.map(\.role))
        #expect(zip(sent, other).filter { $0 != $1 }.map(\.0.role) == ["system"])
        let fields = [sent, other].map { $0[0].content.components(separatedBy: "\n- \"file\": ").count - 1 }
        #expect(fields.sorted() == [0, 1])
    }

    /// The variable turns the sentences about the user's own tasks on or off for both prompts, and the summary names
    /// them.
    @Test func theSentencesAboutOwnTasksAreTurnedOnByAVariable() async throws {
        #expect(ActionsQualityRun.ownPromises(nil) == ActionsPrompt.ownPromisesAreTasks)
        #expect(ActionsQualityRun.ownPromises("1") == true && ActionsQualityRun.ownPromises("0") == false)
        for typo in ["", "true", "yes", "2"] {
            #expect(ActionsQualityRun.ownPromises(typo) == nil, "\(typo)")
        }
        let meeting = try #require(try ActionsEval.meetings(in: "holdout3").first)
        for variant in ActionsQualityRun.Variant.allCases {
            let off = ActionsQualityRun.messages(meeting, variant, ownPromisesAreTasks: false)
            let on = ActionsQualityRun.messages(meeting, variant, ownPromisesAreTasks: true)
            #expect((ActionsPrompt.ownPromisesAreTasks ? on : off) == ActionsQualityRun.messages(meeting, variant))
            #expect(zip(off, on).filter { $0 != $1 }.map(\.0.role) == ["system"])
            let text = ActionsPrompt.systemText(
                trackers: [ConnectorID(rawValue: "jira")], asksForFile: variant.asksForFile,
                ownPromisesAreTasks: true)
            #expect(on.first?.content == text)
        }

        let directory = folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        var asked: [String] = []
        let run = ActionsQualityRun(
            writer: "w", bar: .local, meetings: [meeting], variants: [.app], runs: 1, directory: directory,
            generate: { messages in
                asked.append(messages[0].content)
                return .init(text: #"{"actions": [], "withdrawals": []}"#)
            }, ownPromisesAreTasks: true)
        let result = try await run.run()
        #expect(asked == [ActionsQualityRun.messages(meeting, .app, ownPromisesAreTasks: true)[0].content])
        #expect(result.summary.contains("Prompt actions4-file-own3. Meetings: 1."), "\(result.summary)")
        let mark = ActionsPrompt.ownPromisesAreTasks ? " (the app's)" : ""
        #expect(result.summary.contains("== prompt actions4-file-own3\(mark) =="), "\(result.summary)")
    }

    /// The thresholds of LIN-54 and LIN-55 and the cost limit of the withdrawal rule. A lower one must not slip in.
    @Test func theThresholds() {
        let local = ActionsQualityRun.Bar.local
        #expect(local.recall == 0.82 && local.precision == 0.93)
        #expect(local.everyFieldRight == 0.73 && local.trapCards == 2)
        let claude = ActionsQualityRun.Bar.claude
        #expect(claude.recall == 0.90 && claude.precision == 0.95)
        #expect(claude.everyFieldRight == 0.90 && claude.trapCards == 0)
        #expect(ActionsQualityRun.askingLimit == 6.0 / 135)
    }

    private func check(_ report: ActionsEval.Report, unusable: [String] = []) throws -> [String] {
        let run = ActionsQualityRun(
            writer: "w", bar: .local, meetings: Array(try ActionsEval.meetings(in: "holdout3").prefix(2)),
            variants: [.app], runs: 3, directory: FileManager.default.temporaryDirectory,
            generate: { _ in .init(text: "") })
        return run.failures(of: .init(reports: [.app: [report]], unusable: unusable, cut: [], asked: 0, summary: ""))
    }

    /// An answer the app cannot read is no measurement: the check never passes without every answer.
    @Test func missingAnswersFailTheCheck() throws {
        var good = ActionsEval.Report(gold: 100, cards: 100, matched: 100)
        good.allFieldsRight = 100
        #expect(try check(good) == [])
        let failures = try check(good, unusable: ["m1 (app, run 1)", "m2 (app, run 3)"])
        #expect(failures.count == 1 && failures[0].hasPrefix("2 of 6 answers are missing"), "\(failures)")
    }

    /// The list to judge is in the summary, and a passing check says that it switches nothing on.
    @Test func theSummaryListsWhatTheOwnerJudges() async throws {
        let transcript = """
            # id: judge01
            # lang: pl
            # date: 2026-12-09
            # self: Marta
            [00:00] Marta: Tak, wyślę Tomkowi ofertę do piątku.
            [00:10] Tomek: Dzięki.
            """
        let gold = """
            {"actions": [{"id": "a1", "type": ["email"], "evidence": [1],
              "fields": {"to": {"required": [["Ola"]], "optional": []}}}], "traps": []}
            """
        let meeting = try #require(ActionsEval.meeting(text: transcript, gold: Data(gold.utf8)))
        let answer = Fixture.answer([
            Fixture.action(
                "mail", "google", "wyślę Tomkowi ofertę do piątku", title: "Oferta",
                ["to": ["Tomek"], "date_phrase": "do piątku"])
        ])
        let directory = FileManager.default.temporaryDirectory.appending(path: "actions-judge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let run = ActionsQualityRun(
            writer: "w", bar: .local, meetings: [meeting], variants: [.app], runs: 2, directory: directory,
            generate: { _ in answer })
        let result = try await run.run()
        let list = run.toJudge(result)
        #expect(list.count == 2, "\(list)")
        #expect(list.first?.contains("wrong person 1, wrong day 0") == true, "\(list)")
        #expect(list.last?.contains("judge01 line 1 «wyślę Tomkowi ofertę do piątku»") == true, "\(list)")
        #expect(list.last?.contains("to on the card is Tomek, should be Ola (runs 1, 2)") == true, "\(list)")
        #expect(list.allSatisfy(result.summary.contains), "\(result.summary)")
        #expect(result.summary.contains("A passing check does not mean that actions can be switched on"))
        #expect(run.failures(of: result).allSatisfy { !$0.contains("wrong cards left ready") }, "\(result.summary)")

        // A run that stopped half way reads as unfinished, not as passed.
        struct Stop: Error {}
        var stopped = run
        stopped.directory = directory.appending(path: "stopped")
        var asked = 0
        stopped.generate = { _ in
            asked += 1
            if asked > 1 { throw Stop() }
            return answer
        }
        await #expect(throws: Stop.self) { try await stopped.run() }
        let written = try String(contentsOf: stopped.directory.appending(path: "summary.txt"), encoding: .utf8)
        #expect(written.contains("== The check: not finished, 1 of 2 runs measured =="), "\(written)")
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
