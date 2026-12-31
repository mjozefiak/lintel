import Foundation
import llama

public enum LlamaError: Error, Equatable, Sendable {
    case modelNotFound
    case loadFailed
    case contextFailed
    case notLoaded
    /// The model's chat template is not one llama.cpp knows, or the messages could not be prepared.
    case unsupportedTemplate
    case tokenizeFailed
    case promptTooLong(tokens: Int, limit: Int)
    case decodeFailed(Int)
}

/// One message of a chat, in the model's roles (`system`, `user`, `assistant`). Neutral: the callers build
/// their own prompts and map them to this.
public struct ChatMessage: Equatable, Sendable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

/// A completion and whether the model was cut off by the token limit instead of finishing by itself.
public struct GenerationResult: Equatable, Sendable {
    public let text: String
    /// `true` when `maxTokens` was reached before the model produced its end-of-generation token.
    public let stoppedByTokenLimit: Bool

    public init(text: String, stoppedByTokenLimit: Bool) {
        self.text = text
        self.stoppedByTokenLimit = stoppedByTokenLimit
    }
}

/// The built-in language model behind one narrow port (ADR 0005): load a file, produce a completion for a chat,
/// free the memory. The formatter and its tests only see this protocol.
public protocol LLMRuntime: Sendable {
    /// The longest prompt plus answer; part of the key under which `LLMLease` shares a loaded model.
    var contextLength: Int { get }
    var isLoaded: Bool { get async }
    func load(modelAt url: URL) async throws
    func unload() async
    /// Greedy completion of `messages`. Cancelling the calling task stops it between two tokens.
    func generate(messages: [ChatMessage], maxTokens: Int) async throws -> String
    /// Like `generate`, and also says whether the token limit ended the completion.
    func generateResult(messages: [ChatMessage], maxTokens: Int) async throws -> GenerationResult
}

extension LLMRuntime {
    public var contextLength: Int { LlamaRuntime.defaultContextLength }

    /// A runtime that cannot tell reports a completion that finished by itself.
    public func generateResult(messages: [ChatMessage], maxTokens: Int) async throws -> GenerationResult {
        GenerationResult(text: try await generate(messages: messages, maxTokens: maxTokens), stoppedByTokenLimit: false)
    }
}

/// llama.cpp in this process. The actor runs on its own serial queue, so a decode never blocks the main thread
/// or the cooperative pool. Nothing here logs the prompt or the answer.
public actor LlamaRuntime: LLMRuntime {
    /// The default for the longest prompt plus answer: the cleanup prompt with its examples, a 60-word chunk and
    /// its answer.
    public static let defaultContextLength = 4096

    /// The longest prompt plus answer this runtime takes.
    public let contextLength: Int

    private let queue = DispatchSerialQueue(label: "com.lintelapp.dictation.llama", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var engine: Engine?

    public init(contextLength: Int = LlamaRuntime.defaultContextLength) {
        self.contextLength = contextLength
    }

    public var isLoaded: Bool { engine != nil }

    public func load(modelAt url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw LlamaError.modelNotFound }
        engine = nil
        Self.prepareBackend()
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = -1
        // llama.cpp asks between two tensors, on the loading thread: a cancelled load (the app quits) stops there.
        modelParameters.progress_callback = { _, _ in !Task.isCancelled }
        guard let model = llama_model_load_from_file(url.path, modelParameters) else {
            try Task.checkCancellation()
            throw LlamaError.loadFailed
        }
        var contextParameters = llama_context_default_params()
        contextParameters.n_ctx = UInt32(max(1, contextLength))
        contextParameters.no_perf = true
        guard let context = llama_init_from_model(model, contextParameters) else {
            llama_model_free(model)
            throw LlamaError.contextFailed
        }
        guard let vocabulary = llama_model_get_vocab(model) else {
            llama_free(context)
            llama_model_free(model)
            throw LlamaError.loadFailed
        }
        engine = Engine(
            model: model, context: context, vocabulary: vocabulary,
            replyOpening: LLMModelCatalog.replyOpening(forModelAt: url))
    }

    public func unload() {
        engine = nil
    }

    public func generate(messages: [ChatMessage], maxTokens: Int) async throws -> String {
        try await generateResult(messages: messages, maxTokens: maxTokens).text
    }

    public func generateResult(messages: [ChatMessage], maxTokens: Int) async throws -> GenerationResult {
        guard let engine else { throw LlamaError.notLoaded }
        let tokens = try Self.tokens(of: try Self.prompt(for: messages, in: engine), in: engine)
        guard tokens.count + maxTokens <= contextLength else {
            throw LlamaError.promptTooLong(tokens: tokens.count, limit: contextLength - maxTokens)
        }
        // Chunks of one dictation and the next dictation start with the same system prompt and examples, so
        // what the context already holds for that start is kept and only the rest of the prompt is decoded.
        let reused = Self.reuse(engine.cachedTokens, for: tokens, in: engine)
        engine.cachedTokens = []
        try Self.decodePrompt(tokens, from: reused, in: engine)
        engine.cachedTokens = tokens
        do {
            return try Self.sample(maxTokens: maxTokens, in: engine)
        } catch {
            // The context holds a half-made answer: the next prompt starts from nothing.
            engine.cachedTokens = []
            throw error
        }
    }

    /// How many leading tokens of `tokens` the context already holds, after dropping everything behind them
    /// (the answer of the last request, a different tail). Always leaves one token to decode, which gives the
    /// logits the first answer token is sampled from. Clears the context when it cannot drop only a tail.
    private static func reuse(_ cached: [llama_token], for tokens: [llama_token], in engine: Engine) -> Int {
        let memory = llama_get_memory(engine.context)
        var shared = 0
        let limit = min(cached.count, tokens.count - 1)
        while shared < limit, cached[shared] == tokens[shared] { shared += 1 }
        if shared > 0, llama_memory_seq_rm(memory, 0, Int32(shared), -1) { return shared }
        llama_memory_clear(memory, true)
        return 0
    }

    // MARK: llama.cpp

    private static let backendReady: Void = {
        llama_backend_init()
        // llama.cpp prints loading details to stderr; the app does not need them.
        llama_log_set({ _, _, _ in }, nil)
    }()

    private static func prepareBackend() {
        _ = backendReady
    }

    /// The messages in the model's own chat format, ready for the next assistant turn.
    private static func prompt(for messages: [ChatMessage], in engine: Engine) throws -> String {
        guard let template = llama_model_chat_template(engine.model, nil) else { throw LlamaError.unsupportedTemplate }
        return try prompt(for: messages, template: template, replyOpening: engine.replyOpening)
    }

    /// `messages` in the format of `template`, then how the model's answer is to begin. Needs no model.
    static func prompt(
        for messages: [ChatMessage], template: UnsafePointer<CChar>, replyOpening: String
    ) throws -> String {
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer {
            for string in strings { free(string) }
        }
        var chat: [llama_chat_message] = []
        var size = 0
        for message in messages {
            guard let role = strdup(message.role), let content = strdup(message.content) else {
                throw LlamaError.unsupportedTemplate
            }
            strings.append(role)
            strings.append(content)
            chat.append(llama_chat_message(role: role, content: content))
            size += message.role.utf8.count + message.content.utf8.count
        }
        var buffer = [CChar](repeating: 0, count: max(4096, size * 2))
        var length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        if length > buffer.count {
            buffer = [CChar](repeating: 0, count: Int(length))
            length = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        }
        guard length > 0 else { throw LlamaError.unsupportedTemplate }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) + replyOpening
    }

    private static func tokens(of text: String, in engine: Engine) throws -> [llama_token] {
        let length = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(length) + 16)
        var count = llama_tokenize(engine.vocabulary, text, length, &tokens, Int32(tokens.count), true, true)
        if count < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-count))
            count = llama_tokenize(engine.vocabulary, text, length, &tokens, Int32(tokens.count), true, true)
        }
        guard count > 0 else { throw LlamaError.tokenizeFailed }
        return Array(tokens.prefix(Int(count)))
    }

    private static func decodePrompt(_ tokens: [llama_token], from start: Int, in engine: Engine) throws {
        let step = 512
        var tokens = tokens
        var offset = start
        while offset < tokens.count {
            try Task.checkCancellation()
            let count = min(step, tokens.count - offset)
            let status = tokens.withUnsafeMutableBufferPointer { buffer -> Int32 in
                guard let base = buffer.baseAddress else { return -1 }
                return llama_decode(engine.context, llama_batch_get_one(base + offset, Int32(count)))
            }
            guard status == 0 else { throw LlamaError.decodeFailed(Int(status)) }
            offset += count
        }
    }

    private static func sample(maxTokens: Int, in engine: Engine) throws -> GenerationResult {
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaError.contextFailed
        }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        var output: [UInt8] = []
        var finished = false
        for _ in 0..<maxTokens {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, engine.context, -1)
            if llama_vocab_is_eog(engine.vocabulary, token) {
                finished = true
                break
            }
            output.append(contentsOf: piece(of: token, in: engine))
            let status = withUnsafeMutablePointer(to: &token) {
                llama_decode(engine.context, llama_batch_get_one($0, 1))
            }
            guard status == 0 else { throw LlamaError.decodeFailed(Int(status)) }
        }
        return GenerationResult(text: String(decoding: output, as: UTF8.self), stoppedByTokenLimit: !finished)
    }

    private static func piece(of token: llama_token, in engine: Engine) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(engine.vocabulary, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(engine.vocabulary, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(max(0, Int(count))).map { UInt8(bitPattern: $0) }
    }

    /// The loaded model and its context. Freed when the actor lets go of it, in the order llama.cpp needs.
    private final class Engine: @unchecked Sendable {
        let model: OpaquePointer
        let context: OpaquePointer
        let vocabulary: OpaquePointer
        /// The prompt tokens the context holds from position 0, for `reuse`. Only the actor's queue touches it.
        var cachedTokens: [llama_token] = []
        /// `LLMModel.replyOpening` of the loaded file.
        let replyOpening: String

        init(model: OpaquePointer, context: OpaquePointer, vocabulary: OpaquePointer, replyOpening: String) {
            self.model = model
            self.context = context
            self.vocabulary = vocabulary
            self.replyOpening = replyOpening
        }

        deinit {
            llama_free(context)
            llama_model_free(model)
        }
    }
}
