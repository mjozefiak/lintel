import Foundation
import LintelKit
import LintelProviders
import LintelSpeech

/// The detection of the app: the targets of the connected apps, `ActionsPrompt`, the writer the job names, and
/// `ActionsPipeline` over its answer. It runs the writer of `authorization` and no other, and asks `authorization`
/// directly before each process, request and generation.
///
/// The whole meeting goes in one request: on this Mac with a context of `localContextLength` tokens (the length the
/// actions model was measured with), and a transcript that does not fit fails instead of being cut.
struct ActionsDetector: ActionsDetecting {
    static let localContextLength = 32_768
    static let localMaxTokens = 6000

    struct Dependencies: Sendable {
        /// `ActionConnectors.targets()`: the connected apps, asked for every meeting.
        var targets: @Sendable () async -> [ActionTarget]
        var runner: ProviderRunner
        /// The GGUF file of a downloaded model, or `nil`. Never downloads.
        var modelFile: @Sendable (LLMModel) async -> URL?
        var lease = LLMLease.shared
        var makeRuntime: @Sendable () -> any LLMRuntime = {
            LlamaRuntime(contextLength: ActionsDetector.localContextLength)
        }
        var transport: any HTTPTransport = LoopbackTransport()
        var timeZone: @Sendable () -> TimeZone = { .current }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    let deps: Dependencies

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    func detect(
        _ material: ActionsMaterial, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> ActionsDetection {
        let targets = await deps.targets().map(\.promptTarget)
        let pipeline = ActionsPipeline(
            ActionsPipeline.Material(
                document: material.document, selfName: material.selfName, targets: targets, timeZone: deps.timeZone()))
        guard !pipeline.isEmpty else { throw .nothingToAsk }
        guard !Task.isCancelled else { throw .cancelled }
        let messages = pipeline.messages()

        let result: GenerationResult
        var servedModel: String?
        switch authorization.writer {
        case .provider:
            result = try await ActionsProviderCall(runner: deps.runner, authorization: authorization).run(messages)
        case .localModel(let model):
            result = try await generate(messages, on: model, authorization: authorization)
        case .server(let url):
            let client = ActionsServerClient(transport: deps.transport)
            guard await authorization.isAllowed() else { throw .notAuthorized }
            let model = try await client.model(at: url)
            guard await authorization.isAllowed() else { throw .notAuthorized }
            result = try await client.answer(at: url, model: model, messages: messages)
            servedModel = model
        }

        let outcome: ActionsPipeline.Outcome
        do {
            outcome = try pipeline.detect([
                ActionsPipeline.Answer(text: result.text, stoppedByTokenLimit: result.stoppedByTokenLimit)
            ])
        } catch {
            throw .unusableAnswer
        }
        return ActionsDetection(
            actions: outcome.actions, promptVersion: ActionsPrompt.version, isPartial: outcome.isPartial,
            servedModel: servedModel)
    }

    /// One generation on the actions model, at `background` priority. That does not put dictation first here:
    /// `LLMLease` hands a model over only for the same file, and this one is never dictation's, so while it loads and
    /// writes, dictation with the built-in model finds the lease busy and pastes the raw text. To change before the
    /// release gate opens (spec, step 2.10).
    private func generate(
        _ messages: [ChatMessage], on model: LLMModel, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> GenerationResult {
        guard let file = await deps.modelFile(model) else { throw .writerMissing }
        var actions = NotesModel(lease: deps.lease, runtime: deps.makeRuntime(), modelURL: file)
        actions.mayStart = authorization.mayStart
        let lease = NotesLease(
            model: actions,
            configuration: NotesPipeline.Configuration(), sleep: deps.sleep, onEvent: { _ in })
        let result: Result<GenerationResult, ActionsDetectionFailure>
        do {
            // The model is taken first: the wait for it may be long, and the question is asked after it.
            try await lease.open()
            if await authorization.isAllowed() {
                result = .success(
                    try await lease.generateResult(
                        messages: messages, maxTokens: Self.localMaxTokens, onPhase: nil))
            } else {
                result = .failure(.notAuthorized)
            }
        } catch is CancellationError {
            result = .failure(.cancelled)
        } catch NotesFailure.modelUnavailable {
            result = .failure(.writerUnavailable)
        } catch {
            result = .failure(Task.isCancelled ? .cancelled : .writerFailed)
        }
        await lease.release()
        return try result.get()
    }
}
