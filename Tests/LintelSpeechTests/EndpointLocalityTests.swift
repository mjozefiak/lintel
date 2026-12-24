import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech

/// This suite's own reply table.
private final class LocalityLoopbackStub: LoopbackStub, @unchecked Sendable {}

/// Records every request, to show what the question about a model carries.
private final class AskedTransport: HTTPTransport, Sendable {
    private let seen = Mutex<[URLRequest]>([])
    var requests: [URLRequest] { seen.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        seen.withLock { $0.append(request) }
        throw URLError(.cannotConnectToHost)
    }
}

/// Where a model that a server lists runs, as far as the server says (`/api/tags` of Ollama).
@Suite(.serialized) struct EndpointLocalityTests {
    static let tags = #"""
        {"models":[
          {"name":"x:120b-cloud","model":"x:120b-cloud","remote_model":"x:120b",
           "remote_host":"https://ollama.com:443","size":384,"digest":"a1"},
          {"name":"big","model":"big","remote_host":"https://ollama.com:443","size":300,"digest":"a2"},
          {"name":"qwen3:4b","model":"qwen3:4b","size":2600000000,"digest":"b1"}
        ]}
        """#

    private func url(_ text: String) -> URL { URL(string: text)! }

    private func probe(models: [String], tags: LoopbackStub.Reply?) async throws -> LLMEndpoint {
        LocalityLoopbackStub.reset()
        let listing = models.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        LocalityLoopbackStub.register("127.0.0.1:11434/v1/models", .json(#"{"data":[\#(listing)]}"#))
        if let tags { LocalityLoopbackStub.register("127.0.0.1:11434/api/tags", tags) }
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [LocalityLoopbackStub.self]))
        return try #require(await probe.discover().first)
    }

    @Test func theListSaysWhichModelRunsElsewhereWhateverItsName() async throws {
        let server = try await probe(models: ["x:120b-cloud", "big", "qwen3:4b", "other"], tags: .json(Self.tags))
        #expect(server.locality(of: "x:120b-cloud") == .elsewhere)
        #expect(server.locality(of: "big") == .elsewhere)
        #expect(server.locality(of: "qwen3:4b") == .onThisMac)
        #expect(server.locality(of: "other") == .unknown, "not on that list")
        #expect(server.firstModelOnThisMac == "qwen3:4b")
    }

    @Test(
        arguments: [
            nil, LoopbackStub.Reply.json("{}", status: 500), .json("nonsense"), .json(#"{"models":"none"}"#),
            // Another server that answers this address: entries without a size and a digest of a file.
            .json(#"{"models":[{"name":"m","model":"m","size":"","digest":""}]}"#),
            .json(#"{"models":[{"name":"m","model":"m"}]}"#),
        ])
    func anythingElseIsUnknown(tags: LoopbackStub.Reply?) async throws {
        let server = try await probe(models: ["m", "y:cloud"], tags: tags)
        #expect(server.locality(of: "m") == .unknown)
        #expect(server.locality(of: "y:cloud") == .elsewhere, "the name is one more sign of elsewhere")
        #expect(server.firstModelOnThisMac == nil)
    }

    @Test func aCloudNameIsNeverOnThisMacAndCloudInsideANameSaysNothing() async throws {
        let server = try await probe(
            models: ["y:cloud", "mycloud"],
            tags: .json(
                #"""
                {"models":[{"name":"y:cloud","size":10,"digest":"c"},{"name":"mycloud","size":10,"digest":"d"}]}
                """#))
        #expect(server.locality(of: "y:cloud") == .elsewhere)
        #expect(server.locality(of: "mycloud") == .onThisMac)
    }

    @Test func oneModelIsAskedAboutWithoutSendingAnything() async throws {
        let transport = AskedTransport()
        let probe = EndpointProbe(transport: transport)
        #expect(await probe.locality(of: "m", at: url("http://localhost:11434")) == nil, "not reached: ask again")
        #expect(await probe.locality(of: "m:cloud", at: url("http://localhost:11434")) == .elsewhere)
        #expect(await probe.locality(of: "m", at: url("http://example.com:11434")) == .unknown)
        #expect(transport.requests.map(\.url?.absoluteString).allSatisfy { $0 == "http://127.0.0.1:11434/api/tags" })
        #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
    }

    @Test func oneModelOnTheListIsFoundByItsName() async throws {
        LocalityLoopbackStub.reset()
        LocalityLoopbackStub.register("127.0.0.1:11434/api/tags", .json(Self.tags))
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [LocalityLoopbackStub.self]))
        #expect(await probe.locality(of: "big", at: url("http://127.0.0.1:11434")) == .elsewhere)
        #expect(await probe.locality(of: "qwen3:4b", at: url("http://127.0.0.1:11434")) == .onThisMac)
    }
}
