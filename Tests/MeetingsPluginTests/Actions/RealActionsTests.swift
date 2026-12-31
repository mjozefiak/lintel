import Foundation
import LintelSpeech
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// The quality check of actions detection with a REAL model (LIN-54; the owner's run is LIN-55), started by hand.
/// Off by default: CI never sets the variables. The meetings are the frozen synthetic set
/// `scripts/actions-eval/holdout3`. It passes only when every answer is there, every run of every prompt variant meets
/// the minima, no ready card is on a withdrawn promise or wrong in more than a person or a day, and no body promises an
/// attachment; the numbers are in `summary.txt`. A pass does not mean that actions can be switched on: the ready cards
/// with a wrong person or day are listed there, and the owner judges them first (decision of 2026-12-23).
///
///     LINTEL_ACTIONS_LLM_MODEL=/path/to/Qwen3.6-35B-A3B-UD-Q4_K_M.gguf swift test --filter RealActionsTests
///     LINTEL_ACTIONS_CLAUDE=1 swift test --filter RealActionsTests
///
/// Optional: `LINTEL_ACTIONS_CLAUDE_MODEL` (the app's model of the actions), `LINTEL_CLAUDE_PATH`, `LINTEL_ACTIONS_RUNS` (3),
/// `LINTEL_ACTIONS_VARIANTS` (`app,other`), `LINTEL_ACTIONS_OWN_PROMISES` (`0`: without the sentences about the user's
/// own tasks, which the app sends) and `LINTEL_ACTIONS_OUT` (a folder; the one of an earlier run goes on with it).
/// See `docs/qa.md`, "Actions quality check".
@Suite(.serialized)
struct RealActionsTests {
    private static let environment = ProcessInfo.processInfo.environment
    /// The one-request variant of the spec ("Local context"); the answer's limit leaves room for every meeting.
    private static let contextLength = 16_384
    private static let answerTokens = 4096

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINTEL_ACTIONS_LLM_MODEL"] != nil))
    func theModelOnThisMac() async throws {
        let url = URL(filePath: try #require(Self.environment["LINTEL_ACTIONS_LLM_MODEL"]))
        let runtime = LlamaRuntime(contextLength: Self.contextLength)
        try await runtime.load(modelAt: url)
        try await Self.measure(writer: url.deletingPathExtension().lastPathComponent, bar: .local) { messages in
            let result = try await runtime.generateResult(messages: messages, maxTokens: Self.answerTokens)
            return .init(text: result.text, stoppedByTokenLimit: result.stoppedByTokenLimit)
        }
        await runtime.unload()
    }

    /// The CLI gets the app's argv (`ProviderDescriptor.claudeCode`), the transcript on stdin and an empty folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINTEL_ACTIONS_CLAUDE"] != nil))
    func claude() async throws {
        let model = Self.environment["LINTEL_ACTIONS_CLAUDE_MODEL"] ?? ActionsWriterPolicy.claudeSelection.model
        let generator = ClaudeCLIGenerator(model: model) {
            try ProviderDescriptor.claudeCode.arguments(model: model, systemPrompt: $0)
        }
        try await Self.measure(writer: "claude-\(model)", bar: .claude) { messages in
            let result = try await generator.generateResult(messages: messages, maxTokens: 0, onPhase: nil)
            return .init(text: result.text, stoppedByTokenLimit: result.stoppedByTokenLimit)
        }
    }

    private static func measure(
        writer: String, bar: ActionsQualityRun.Bar,
        generate: @escaping ([ChatMessage]) async throws -> ActionsPipeline.Answer
    ) async throws {
        let variants = (environment["LINTEL_ACTIONS_VARIANTS"] ?? "app,other").split(separator: ",").compactMap {
            ActionsQualityRun.Variant(rawValue: String($0))
        }
        try #require(!variants.isEmpty, "LINTEL_ACTIONS_VARIANTS names neither app nor other")
        let ownPromises = try #require(
            ActionsQualityRun.ownPromises(environment["LINTEL_ACTIONS_OWN_PROMISES"]),
            "LINTEL_ACTIONS_OWN_PROMISES is 1 or 0")
        let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let directory =
            environment["LINTEL_ACTIONS_OUT"].map { URL(filePath: $0) }
            ?? TestPaths.repoRoot.appending(path: ".build/actions-quality/\(writer)-\(stamp)")
        let run = ActionsQualityRun(
            writer: writer, bar: bar, meetings: try ActionsEval.meetings(in: "holdout3"), variants: variants,
            runs: max(1, Int(environment["LINTEL_ACTIONS_RUNS"] ?? "") ?? 3), directory: directory, generate: generate,
            log: { FileHandle.standardError.write(Data("ACTIONS-QUALITY \($0)\n".utf8)) },
            ownPromisesAreTasks: ownPromises)
        let result = try await run.run()
        print(result.summary)
        print("ACTIONS-QUALITY summary: \(directory.appending(path: "summary.txt").path)")

        let failures = run.failures(of: result)
        // The list to judge goes with the message: a wrong person or day is not a failure and must not go unread.
        #expect(failures.isEmpty, "\((failures + run.toJudge(result)).joined(separator: "\n"))")
    }
}
