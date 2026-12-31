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
        /// `ActionWithdrawalAsk.isEnabled`; a test sets it to check both.
        var asksAboutWithdrawals = ActionWithdrawalAsk.isEnabled
        /// Told before an unreadable answer is asked for again, for the log: it takes nothing of the meeting.
        var askedAgain: @Sendable () -> Void = {}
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
                document: material.document, selfName: material.selfName, targets: targets, timeZone: deps.timeZone(),
                trustsNameInQuote: authorization.writer.trustsNameInQuote))
        guard !pipeline.isEmpty else { throw .nothingToAsk }
        guard !Task.isCancelled else { throw .cancelled }
        let messages = pipeline.messages()

        var reply = try await ask(messages, authorization: authorization)
        var read = try? pipeline.detect([reply.answer])
        // An answer that came whole and cannot be read is asked for once more (LIN-124): the same text, writer and
        // model, with the checks of the first question. Nothing of the first answer is kept. One the token limit cut
        // is not asked again, and there is no third question.
        if read == nil, !reply.answer.stoppedByTokenLimit {
            deps.askedAgain()
            guard !Task.isCancelled else { throw .cancelled }
            reply = try await ask(messages, authorization: authorization.askingAgain(), served: reply.servedModel)
            read = try? pipeline.detect([reply.answer])
        }
        guard var outcome = read else { throw .unusableAnswer }
        // The cards are returned, and stored, once: after the second question or its limit. `ActionWithdrawalAsk` asks
        // only Claude.
        if deps.asksAboutWithdrawals, let second = outcome.second {
            let ask = ActionWithdrawalAsk(runner: deps.runner, authorization: authorization, sleep: deps.sleep)
            let answers = await ask.answers(second.messages)
            guard !Task.isCancelled else { throw .cancelled }
            outcome.takeOffQuestion(of: ActionWithdrawalCheck.cleared(second.meeting, answers: answers))
        }
        return ActionsDetection(
            actions: outcome.actions, promptVersion: ActionsPrompt.version, isPartial: outcome.isPartial,
            servedModel: reply.servedModel)
    }

    private struct Reply {
        var answer: ActionsPipeline.Answer
        /// The model the user's server was asked; `nil` for the other writers.
        var servedModel: String?
    }

    /// One question to the writer of the job and to no other. `served`: the model of the user's server that was asked
    /// the first time, so that asked again it is that one, whatever the server lists by then.
    private func ask(
        _ messages: [ChatMessage], authorization: ActionsAuthorization, served: String? = nil
    ) async throws(ActionsDetectionFailure) -> Reply {
        let result: GenerationResult
        var servedModel: String?
        switch authorization.writer {
        case .provider:
            result = try await ActionsProviderCall(runner: deps.runner, authorization: authorization).run(messages)
        case .localModel(let model):
            result = try await generate(messages, on: model, authorization: authorization)
        case .server(let url, let chosen):
            let client = ActionsServerClient(transport: deps.transport)
            guard await authorization.isAllowed() else { throw .notAuthorized }
            let model: String
            if let served { model = served } else { model = try await client.model(at: url, chosen: chosen) }
            // Where the model runs is asked again, and the consent after it, directly before the transcript goes.
            try await client.confirm(model, at: url, chosen: chosen)
            guard await authorization.isAllowed() else { throw .notAuthorized }
            result = try await client.answer(at: url, model: model, messages: messages)
            servedModel = model
        }
        return Reply(
            answer: ActionsPipeline.Answer(text: result.text, stoppedByTokenLimit: result.stoppedByTokenLimit),
            servedModel: servedModel)
    }

    /// One generation on the actions model, at `background` priority. Dictation goes first: the lease gives way, the
    /// generation stops, and `NotesLease` waits and asks the whole request again, which is not a failure. The model is
    /// never dictation's file, so the notes' rule (the same file) would not be enough (`LLMLease`, `givesWay`).
    private func generate(
        _ messages: [ChatMessage], on model: LLMModel, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> GenerationResult {
        guard let file = await deps.modelFile(model) else { throw .writerMissing }
        var actions = NotesModel(lease: deps.lease, runtime: deps.makeRuntime(), modelURL: file)
        actions.mayStart = authorization.mayStart
        actions.givesWay = true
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
