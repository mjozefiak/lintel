import Foundation
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders

/// LIN-124: a consumer that asks for one model takes no answer of another. The shapes are those Claude Code 2.1.358
/// printed (`modelUsage` with `canonicalModel`; `{}` with `is_error` and `subtype` "success" for a model that does not
/// exist), without their content.
@Suite(.timeLimit(.minutes(1))) struct AnsweredModelTests {
    private static let model = "claude-sonnet-5-6"

    /// `usage` as JSON text; `nil` leaves the field out.
    private static func result(_ usage: String?, isError: Bool = false, text: String = "ok") -> Data {
        let field = usage.map { #","modelUsage":\#($0)"# } ?? ""
        return Data(
            #"{"type":"result","subtype":"success","is_error":\#(isError),"result":"\#(text)"\#(field)}"#.utf8)
    }

    private static func entry(_ key: String, canonical: String? = nil) -> String {
        let value = canonical.map { #"{"canonicalModel":"\#($0)","inputTokens":1}"# } ?? #"{"inputTokens":1}"#
        return #""\#(key)":\#(value)"#
    }

    private static func usage(_ entries: String...) -> String { "{\(entries.joined(separator: ","))}" }

    @Test(arguments: [
        usage(entry(model, canonical: model)),
        usage(entry(model)),
        usage(entry("claude-sonnet-5-6-20261001")),
        usage(entry("claude-sonnet-5-6@20261001")),
        usage(entry("claude-sonnet-5-6[1m]")),
        usage(entry("claude-sonnet-5-6-20261001[1m]")),
        usage(entry("claude-haiku-5-5", canonical: "claude-haiku-5-5"), entry(model, canonical: model)),
        // A provider of its own names (Bedrock, a gateway): the canonical name says which model it was.
        usage(entry("us.anthropic.claude-sonnet-5-6-v1:0", canonical: model)),
    ])
    func theRequestedModelAnswered(usage: String) {
        #expect(ProviderDescriptor.claudeCode.answered(by: Self.model, stdout: Self.result(usage)) == true)
    }

    @Test(arguments: [
        usage(entry("claude-sonnet-5-5", canonical: "claude-sonnet-5-5")),
        usage(entry("claude-opus-5-6", canonical: "claude-opus-5-6"), entry("claude-haiku-5-5")),
        usage(entry("claude-sonnet-5")),
        usage(entry("claude-sonnet-5-60")),
        usage(entry("claude-sonnet-5-6-fast")),
        usage(entry("claude-sonnet-5-6-2026100")),
        usage(entry("claude-sonnet-5-6[1m]x")),
        usage(entry("sonnet")),
    ])
    func anotherModelAnswered(usage: String) {
        #expect(ProviderDescriptor.claudeCode.answered(by: Self.model, stdout: Self.result(usage)) == false)
    }

    @Test(arguments: [String?.none, "{}", "null", #"["claude-sonnet-5-5"]"#, #""claude-sonnet-5-5""#])
    func aResultThatNamesNoModelSaysNeither(usage: String?) {
        #expect(ProviderDescriptor.claudeCode.answered(by: Self.model, stdout: Self.result(usage)) == nil)
    }

    @Test func theEventArrayIsReadLikeTheObject() {
        let object = String(decoding: Self.result(Self.usage(Self.entry("claude-opus-5-6"))), as: UTF8.self)
        let stdout = Data(#"[{"type":"system"},\#(object)]"#.utf8)
        #expect(ProviderDescriptor.claudeCode.answered(by: Self.model, stdout: stdout) == false)
    }

    // MARK: through the runner

    private final class Noted: Sendable {
        private let list = Mutex<[ProviderLogCode]>([])
        var codes: [ProviderLogCode] { list.withLock { $0 } }
        func add(_ code: ProviderLogCode) { list.withLock { $0.append(code) } }
    }

    private final class Fixed: ProviderProcessRunning, @unchecked Sendable {
        let output: ProviderProcessOutput

        init(_ stdout: Data, exitCode: Int32) {
            output = ProviderProcessOutput(stdout: stdout, stderr: Data(), exitCode: exitCode, ending: .exited)
        }

        func runContent(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput { output }
        func runProbe(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput { output }
    }

    private static func run(
        _ stdout: Data, exitCode: Int32 = 0, required: Bool = true, notes: Noted
    ) async throws -> GenerationResult {
        let runner = ProviderRunner(
            system: ProviderSystem(locator: QuietProviderLocator(), process: Fixed(stdout, exitCode: exitCode)),
            descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)],
            cachesDirectory: URL(filePath: NSTemporaryDirectory()).appending(path: "providers-model-\(UUID())"),
            gate: ProviderGate(), temporaryDirectory: TestDirectory.root,
            noteModel: { code, _ in notes.add(code) })
        let request = ProviderRequest(
            feature: .meetingsActions, model: model, messages: [ChatMessage(role: "user", content: syntheticCanary)],
            requiresModelInAnswer: required)
        return try await runner.run(request, authorization: allowed)
    }

    @Test func theRequestedModelIsTakenAndNothingIsNoted() async throws {
        let notes = Noted()
        let stdout = Self.result(Self.usage(Self.entry(Self.model), Self.entry("claude-haiku-5-5")))
        #expect(try await Self.run(stdout, notes: notes).text == "ok")
        #expect(notes.codes.isEmpty)
    }

    @Test func anAnswerOfAnotherModelFailsAsAModelThatIsNotAvailable() async throws {
        let notes = Noted()
        let stdout = Self.result(Self.usage(Self.entry("claude-sonnet-5-5")))
        await #expect(throws: ProviderError.failed(.modelNotAvailable)) {
            _ = try await Self.run(stdout, notes: notes)
        }
        #expect(notes.codes == [.answeredByAnotherModel])
    }

    @Test(arguments: [String?.none, "{}"])
    func anAnswerThatNamesNoModelIsTakenAndNotedOnce(usage: String?) async throws {
        let notes = Noted()
        #expect(try await Self.run(Self.result(usage), notes: notes).text == "ok")
        #expect(notes.codes == [.answeredWithoutModelList])
    }

    /// The notes and dictation ask for no model to be in the answer.
    @Test(arguments: [String?.none, "{}", #"{"claude-opus-5-6":{}}"#])
    func aConsumerThatDoesNotAskTakesAnyAnswer(usage: String?) async throws {
        let notes = Noted()
        #expect(try await Self.run(Self.result(usage), required: false, notes: notes).text == "ok")
        #expect(notes.codes.isEmpty)
    }

    /// A model that does not exist: `modelUsage` is empty, `subtype` still says success, the exit code is 1. The text
    /// is the one of Claude Code's error reference.
    @Test(arguments: [true, false])
    func anErrorKeepsItsOwnMeaning(required: Bool) async throws {
        let notes = Noted()
        let stdout = Self.result(
            "{}", isError: true,
            text: "There's an issue with the selected model (claude-sonnet-5-6). It may not exist or you may not have "
                + "access to it. Run --model to pick a different model.")
        await #expect(throws: ProviderError.failed(.modelNotAvailable)) {
            _ = try await Self.run(stdout, exitCode: 1, required: required, notes: notes)
        }
        let offline = Self.result("{}", isError: true, text: "API Error: Unable to connect")
        await #expect(throws: ProviderError.failed(.network)) {
            _ = try await Self.run(offline, exitCode: 1, required: required, notes: notes)
        }
        #expect(notes.codes.isEmpty)
    }
}
