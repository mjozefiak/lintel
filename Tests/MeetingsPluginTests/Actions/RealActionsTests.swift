import Foundation
import LintelSpeech
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// The quality check of actions detection with a REAL model (LIN-54; the owner's run is LIN-55), started by hand.
/// Off by default: CI never sets the variables. The meetings are the frozen synthetic set
/// `scripts/actions-eval/holdout3`. It passes only when every run of every prompt variant meets the minima, no wrong
/// card is left ready and no body promises an attachment; the numbers are in `summary.txt`.
///
///     LINTEL_ACTIONS_LLM_MODEL=/path/to/Qwen3.6-35B-A3B-UD-Q4_K_M.gguf swift test --filter RealActionsTests
///     LINTEL_ACTIONS_CLAUDE=1 swift test --filter RealActionsTests
///
/// Optional: `LINTEL_ACTIONS_CLAUDE_MODEL` (`sonnet`), `LINTEL_CLAUDE_PATH`, `LINTEL_ACTIONS_RUNS` (3),
/// `LINTEL_ACTIONS_VARIANTS` (`app,file`) and `LINTEL_ACTIONS_OUT` (a folder; the one of an earlier run goes on with
/// it). See `docs/qa.md`, "Actions quality check".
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
        let model = Self.environment["LINTEL_ACTIONS_CLAUDE_MODEL"] ?? "sonnet"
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
        let variants = (environment["LINTEL_ACTIONS_VARIANTS"] ?? "app,file").split(separator: ",").compactMap {
            ActionsQualityRun.Variant(rawValue: String($0))
        }
        try #require(!variants.isEmpty, "LINTEL_ACTIONS_VARIANTS names neither app nor file")
        let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let directory =
            environment["LINTEL_ACTIONS_OUT"].map { URL(filePath: $0) }
            ?? TestPaths.repoRoot.appending(path: ".build/actions-quality/\(writer)-\(stamp)")
        let result = try await ActionsQualityRun(
            writer: writer, bar: bar, meetings: try ActionsEval.meetings(in: "holdout3"), variants: variants,
            runs: max(1, Int(environment["LINTEL_ACTIONS_RUNS"] ?? "") ?? 3), directory: directory, generate: generate,
            log: { FileHandle.standardError.write(Data("ACTIONS-QUALITY \($0)\n".utf8)) }
        ).run()
        print(result.summary)
        print("ACTIONS-QUALITY summary: \(directory.appending(path: "summary.txt").path)")

        for (variant, reports) in result.reports {
            for (index, report) in reports.enumerated() {
                let name = "\(variant.title), run \(index + 1)"
                #expect(bar.missed(by: report).isEmpty, "\(name): below the minimum")
                #expect(report.wrongReady.isEmpty, "\(name): wrong cards left ready")
                #expect(report.attachmentPromises.isEmpty, "\(name): a body promises an attachment")
            }
        }
    }
}
