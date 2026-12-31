import Foundation

/// Where a model that a server lists runs, as far as the server says.
public enum ModelLocality: Equatable, Sendable {
    /// The server lists it as a file on this Mac (Ollama's `/api/tags`). This is the server's word: a tunnel to a
    /// server on another computer looks the same from here.
    case onThisMac
    /// The server says it runs elsewhere, or its name ends in `cloud`.
    case elsewhere
    /// Nothing says either way: another server, no `/api/tags`, an error, or the model is not on that list.
    case unknown
}

/// A formatting server found on this Mac.
public struct LLMEndpoint: Equatable, Sendable, Identifiable {
    /// `http://127.0.0.1:11434`
    public let baseURL: URL
    public let name: String
    /// The ids `GET /v1/models` listed.
    public let models: [String]
    /// What `GET /api/tags` said about them.
    let tagged: [String: ModelLocality]

    public var id: String { baseURL.absoluteString }

    public func locality(of model: String) -> ModelLocality { EndpointProbe.locality(of: model, tagged: tagged) }

    /// The first model that is known to run on this Mac: the only kind Lintel takes without the user.
    public var firstModelOnThisMac: String? { models.first { locality(of: $0) == .onThisMac } }
}

extension LLMEndpoint {
    /// For previews of what is drawn over a server's list; the probe builds the real ones.
    package init(baseURL: URL, name: String, models: [String], localities: [String: ModelLocality]) {
        self.init(baseURL: baseURL, name: name, models: models, tagged: localities)
    }
}

/// Finds OpenAI-compatible servers: `GET /v1/models` on the usual ports and on the address from Settings
/// (spec: `EndpointProbe`), and `GET /api/tags` for where their models run. Only loopback addresses are asked, and
/// the questions carry nothing.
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
    package func probe(name: String, base: URL) async -> LLMEndpoint? {
        guard let allowed = LoopbackPolicy.validated(base), let data = await get("v1/models", of: allowed) else {
            return nil
        }
        let models = Self.modelIDs(in: data)
        let tagged = models.isEmpty ? [:] : await tagged(at: allowed)
        return LLMEndpoint(baseURL: allowed, name: name, models: models, tagged: tagged)
    }

    /// Where one model of the server at `base` runs, without listing the servers. `nil` when the server was not
    /// reached and the name says nothing either: worth asking again. `.unknown` is the server's answer.
    public func locality(of model: String, at base: URL) async -> ModelLocality? {
        guard let allowed = LoopbackPolicy.validated(base) else { return .unknown }
        do {
            let (data, response) = try await transport.send(request("api/tags", of: allowed))
            return Self.locality(of: model, tagged: response.statusCode == 200 ? Self.tagged(in: data) : [:])
        } catch {
            let named = Self.locality(of: model, tagged: [:])
            return named == .unknown ? nil : named
        }
    }

    private func request(_ path: String, of base: URL) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        return request
    }

    private func get(_ path: String, of base: URL) async -> Data? {
        guard let (data, response) = try? await transport.send(request(path, of: base)), response.statusCode == 200
        else { return nil }
        return data
    }

    private func tagged(at base: URL) async -> [String: ModelLocality] {
        guard let data = await get("api/tags", of: base) else { return [:] }
        return Self.tagged(in: data)
    }

    /// A name that ends in `cloud` is one more sign of elsewhere; no name is a sign of this Mac.
    static func locality(of model: String, tagged: [String: ModelLocality]) -> ModelLocality {
        if model.hasSuffix(":cloud") || model.hasSuffix("-cloud") { return .elsewhere }
        return tagged[model] ?? .unknown
    }

    /// Ollama's own list. An entry with a remote model or host runs elsewhere. One with the size and the digest of a
    /// file is on this Mac; another server that answers this address gives neither, so it says nothing.
    static func tagged(in data: Data) -> [String: ModelLocality] {
        struct Listing: Decodable {
            struct Model: Decodable {
                let name: String?
                let model: String?
                let remoteModel: String?
                let remoteHost: String?
                let size: Int64?
                let digest: String?

                enum CodingKeys: String, CodingKey {
                    case name, model, size, digest
                    case remoteModel = "remote_model"
                    case remoteHost = "remote_host"
                }
            }
            let models: [Model]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [:] }
        var tagged: [String: ModelLocality] = [:]
        for entry in listing.models {
            let isRemote = !(entry.remoteModel ?? "").isEmpty || !(entry.remoteHost ?? "").isEmpty
            let isFile = (entry.size ?? 0) > 0 && !(entry.digest ?? "").isEmpty
            guard isRemote || isFile else { continue }
            for name in [entry.name, entry.model].compactMap({ $0 }) {
                tagged[name] = isRemote ? .elsewhere : .onThisMac
            }
        }
        return tagged
    }

    static func modelIDs(in data: Data) -> [String] {
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        return (try? JSONDecoder().decode(Listing.self, from: data))?.data.map(\.id) ?? []
    }
}
