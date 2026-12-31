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

    /// The models the server offers for chat, each with where it runs (`EndpointProbe`, the one check of the app). An
    /// embedding model is not one that answers.
    func offers(at base: URL) async throws(ActionsDetectionFailure) -> [ActionsServerOffer] {
        let endpoint = await probe.probe(name: "", base: base)
        guard !Task.isCancelled else { throw .cancelled }
        guard let endpoint else { throw .serverSilent }
        return endpoint.models.filter { !$0.isEmpty && !$0.lowercased().contains("embed") }
            .map { ActionsServerOffer(name: $0, locality: endpoint.locality(of: $0)) }
    }

    /// The model a job asks (`ActionsServerOffer.pick`); with none the meeting waits for the user's choice.
    func model(at base: URL, chosen: ActionsServerModel?) async throws(ActionsDetectionFailure) -> String {
        let offers = try await offers(at: base)
        guard let offer = ActionsServerOffer.pick(from: offers, chosen: chosen) else { throw .writerMissing }
        return offer.name
    }

    /// Asked directly before the transcript is sent: the server may have moved the model since it listed it.
    func confirm(
        _ model: String, at base: URL, chosen: ActionsServerModel?
    ) async throws(ActionsDetectionFailure) {
        let locality = await probe.locality(of: model, at: base)
        guard !Task.isCancelled else { throw .cancelled }
        guard let locality else { throw .serverSilent }
        guard ActionsServerOffer.mayAsk(locality, chosen: chosen) else { throw .writerMissing }
    }

    private var probe: EndpointProbe { EndpointProbe(transport: transport, timeout: listTimeout) }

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
