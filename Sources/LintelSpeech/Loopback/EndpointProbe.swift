import Foundation

/// A formatting server found on this Mac.
public struct LLMEndpoint: Equatable, Sendable, Identifiable {
    /// `http://127.0.0.1:11434`
    public let baseURL: URL
    public let name: String
    /// The ids `GET /v1/models` listed.
    public let models: [String]

    public var id: String { baseURL.absoluteString }
}

/// Finds OpenAI-compatible servers: `GET /v1/models` on the usual ports and on the address from Settings
/// (spec: `EndpointProbe`). Only loopback addresses are asked.
public struct EndpointProbe: Sendable {
    static let wellKnown: [(name: String, url: String)] = [
        ("Ollama", "http://127.0.0.1:11434"),
        ("LM Studio", "http://127.0.0.1:1234"),
        ("llama-server", "http://127.0.0.1:9931"),
    ]

    private let transport: any HTTPTransport
    private let timeout: TimeInterval

    public init(transport: any HTTPTransport, timeout: TimeInterval = 1.5) {
        self.transport = transport
        self.timeout = timeout
    }

    /// Every server that answers, in the order of the list, the one from Settings last.
    public func discover(custom: URL? = nil) async -> [LLMEndpoint] {
        var candidates: [(String, URL)] = Self.wellKnown.compactMap { entry in
            URL(string: entry.url).map { (entry.name, $0) }
        }
        if let custom, let valid = LoopbackPolicy.validated(custom), !candidates.contains(where: { $0.1 == valid }) {
            candidates.append((valid.host() ?? "Custom", valid))
        }
        return await withTaskGroup(of: (Int, LLMEndpoint?).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask { (index, await probe(name: candidate.0, base: candidate.1)) }
            }
            var found: [(Int, LLMEndpoint)] = []
            for await (index, endpoint) in group {
                if let endpoint { found.append((index, endpoint)) }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// One server, or `nil` when nothing answers there. A non-loopback `base` is never sent to the transport,
    /// which may not itself check the address.
    func probe(name: String, base: URL) async -> LLMEndpoint? {
        guard let allowed = LoopbackPolicy.validated(base) else { return nil }
        var request = URLRequest(url: allowed.appending(path: "v1/models"))
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        guard let (data, response) = try? await transport.send(request), response.statusCode == 200 else {
            return nil
        }
        return LLMEndpoint(baseURL: allowed, name: name, models: Self.modelIDs(in: data))
    }

    static func modelIDs(in data: Data) -> [String] {
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        return (try? JSONDecoder().decode(Listing.self, from: data))?.data.map(\.id) ?? []
    }
}
