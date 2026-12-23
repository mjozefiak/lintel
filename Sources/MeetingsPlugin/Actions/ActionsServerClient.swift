import Foundation
import LintelProviders
import LintelSpeech

/// The requests of the actions to the user's own OpenAI-compatible server on this Mac (spec
/// `2026-12-09-post-meeting-actions`, step 1.6, D22 = A). Every request goes through `HTTPTransport`, which is
/// `LoopbackTransport` in the app: another address is refused before anything is sent. Nothing of a request or an
/// answer is logged.
struct ActionsServerClient: Sendable {
    let transport: any HTTPTransport
    /// The whole answer comes at once, so a long meeting on a slow model waits this long for the first byte.
    var timeout: TimeInterval = 600
    var listTimeout: TimeInterval = 10
    var maxTokens = 6000

    /// The one model the server offers for chat. There is no setting that names a model, so a server with several
    /// (or none) has no writer: one of them is never picked silently. An embedding model is not one that answers.
    func model(at base: URL) async throws(ActionsDetectionFailure) -> String {
        var request = URLRequest(url: base.appending(path: "v1/models"))
        request.httpMethod = "GET"
        request.timeoutInterval = listTimeout
        let data = try await send(request)
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw .writerFailed }
        let models = listing.data.map(\.id).filter { !$0.isEmpty && !$0.lowercased().contains("embed") }
        guard models.count == 1 else { throw .writerMissing }
        return models[0]
    }

    func answer(
        at base: URL, model: String, messages: [ChatMessage]
    ) async throws(ActionsDetectionFailure) -> GenerationResult {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
            }
            struct TemplateOptions: Encodable {
                let enableThinking = false
                enum CodingKeys: String, CodingKey { case enableThinking = "enable_thinking" }
            }
            let model: String
            let messages: [Message]
            let temperature = 0
            let stream = false
            let maxTokens: Int
            let templateOptions = TemplateOptions()
            enum CodingKeys: String, CodingKey {
                case model, messages, temperature, stream
                case maxTokens = "max_tokens"
                case templateOptions = "chat_template_kwargs"
            }
        }
        var request = URLRequest(url: base.appending(path: "v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        let body = Body(
            model: model, messages: messages.map { .init(role: $0.role, content: $0.content) }, maxTokens: maxTokens)
        guard let encoded = try? JSONEncoder().encode(body) else { throw .writerFailed }
        request.httpBody = encoded
        let data = try await send(request)
        struct Reply: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finishReason: String?
                enum CodingKeys: String, CodingKey {
                    case message
                    case finishReason = "finish_reason"
                }
            }
            let choices: [Choice]
        }
        guard let choice = (try? JSONDecoder().decode(Reply.self, from: data))?.choices.first,
            let text = choice.message.content
        else { throw .unusableAnswer }
        return GenerationResult(text: text, stoppedByTokenLimit: choice.finishReason == "length")
    }

    private func send(_ request: URLRequest) async throws(ActionsDetectionFailure) -> Data {
        do {
            let (data, response) = try await transport.send(request)
            guard (200..<300).contains(response.statusCode) else { throw ActionsDetectionFailure.writerFailed }
            return data
        } catch let failure as ActionsDetectionFailure {
            throw failure
        } catch is CancellationError {
            throw .cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw .cancelled
        } catch let error as URLError where error.code == .timedOut {
            throw .timedOut
        } catch {
            throw .writerFailed
        }
    }
}
