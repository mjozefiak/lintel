import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech

/// This suite's own reply table; the parallel `DictationPluginTests` suite registers into another subclass.
private final class SpeechLoopbackStub: LoopbackStub, @unchecked Sendable {}

/// A second table, through which `eachStubClassKeepsItsOwnReplies` checks the isolation itself.
private final class OtherLoopbackStub: LoopbackStub, @unchecked Sendable {}

/// Never reset, so `registerWorksWithoutAResetFirst` meets a class that has no reply table yet; the test
/// drops the table at teardown, so a repetition in the same process meets one too.
private final class UnresetLoopbackStub: LoopbackStub, @unchecked Sendable {}

/// Never reset or registered, so `requestsAreLoggedWithoutAResetFirst` meets one too; it drops its log at
/// teardown for the same reason.
private final class UnregisteredLoopbackStub: LoopbackStub, @unchecked Sendable {}

@Suite(.serialized) struct LoopbackTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test(arguments: [
        "http://127.0.0.1:11434", "http://127.0.0.1", "http://127.1.2.3:80/v1", "http://[::1]:1234",
        "http://localhost:1234",
    ])
    func acceptsLoopback(_ text: String) {
        #expect(LoopbackPolicy.validated(url(text)) != nil)
    }

    @Test(arguments: [
        "http://example.com", "http://192.168.1.10:11434", "http://0.0.0.0:11434", "http://[::ffff:127.0.0.1]",
        "http://2130706433", "http://0177.0.0.1", "http://127.0.0.01", "http://127.1", "http://127.0.0.256",
        "http://127.0.0.1@evil.com", "http://user:pass@127.0.0.1", "https://example.com", "https://127.0.0.1:11434",
        "ftp://127.0.0.1", "http://0x7f.0.0.1", "http://localhost.evil.com", "http://127.0.0.1.evil.com",
    ])
    func rejectsEverythingElse(_ text: String) {
        #expect(LoopbackPolicy.validated(url(text)) == nil)
    }

    @Test func localhostBecomesNumeric() {
        #expect(LoopbackPolicy.validated(url("http://localhost:1234/v1/models"))?.host() == "127.0.0.1")
        #expect(LoopbackPolicy.validated(url("http://LOCALHOST:1234"))?.host() == "127.0.0.1")
    }

    @Test func parsesSettingsText() {
        #expect(LoopbackPolicy.parse("127.0.0.1:11434")?.absoluteString == "http://127.0.0.1:11434")
        #expect(LoopbackPolicy.parse("  localhost:1234  ")?.host() == "127.0.0.1")
        #expect(LoopbackPolicy.parse("example.com") == nil)
        #expect(LoopbackPolicy.parse("") == nil)
    }

    // MARK: Session

    @Test func sessionHasNoProxyNoCacheNoCookies() {
        let configuration = LoopbackTransport.makeConfiguration()
        #expect((configuration.connectionProxyDictionary ?? ["x": 1]).isEmpty)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func transportRefusesNonLoopbackBeforeSending() async {
        SpeechLoopbackStub.reset()
        let transport = LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self])
        await #expect(throws: TransportError.notLoopback) {
            _ = try await transport.send(URLRequest(url: url("http://example.com/v1/models")))
        }
        await #expect(throws: TransportError.notLoopback) {
            _ = try await transport.send(URLRequest(url: url("http://127.0.0.1@evil.com/v1/models")))
        }
        #expect(SpeechLoopbackStub.seen.isEmpty)
    }

    @Test func transportSendsLocalhostAsNumeric() async throws {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:1234/v1/models", .json(#"{"data":[]}"#))
        let transport = LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self])
        let (_, response) = try await transport.send(URLRequest(url: url("http://localhost:1234/v1/models")))
        #expect(response.statusCode == 200)
        #expect(SpeechLoopbackStub.seen.first?.host() == "127.0.0.1")
    }

    @Test func transportBlocksRedirects() async {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:11434/v1/models", .redirect("http://evil.example.com/steal"))
        let transport = LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self])
        await #expect(throws: TransportError.redirected) {
            _ = try await transport.send(URLRequest(url: url("http://127.0.0.1:11434/v1/models")))
        }
        #expect(!SpeechLoopbackStub.seen.contains { $0.host() == "evil.example.com" })
    }

    // MARK: Probe

    @Test func probeFindsTheThreeKnownServers() async {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register(
            "127.0.0.1:11434/v1/models", .json(#"{"data":[{"id":"qwen3:4b"},{"id":"bielik"}]}"#))
        SpeechLoopbackStub.register("127.0.0.1:1234/v1/models", .json(#"{"data":[{"id":"lm-model"}]}"#))
        SpeechLoopbackStub.register("127.0.0.1:9931/v1/models", .json(#"{"data":[]}"#))
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self]))
        let found = await probe.discover()
        #expect(found.map(\.name) == ["Ollama", "LM Studio", "llama-server"])
        #expect(found[0].models == ["qwen3:4b", "bielik"])
        #expect(found[2].models.isEmpty)
    }

    @Test func probeSkipsServersThatDoNotAnswerOrAnswerWithAnError() async {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:1234/v1/models", .json("{}", status: 500))
        SpeechLoopbackStub.register("127.0.0.1:9931/v1/models", .json(#"{"data":[{"id":"m"}]}"#))
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self]))
        #expect(await probe.discover().map(\.name) == ["llama-server"])
    }

    @Test func probeAsksTheCustomAddressOnlyWhenItIsLoopback() async {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:8080/v1/models", .json(#"{"data":[{"id":"x"}]}"#))
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self]))
        let found = await probe.discover(custom: url("http://localhost:8080"))
        #expect(found.map(\.baseURL.absoluteString) == ["http://127.0.0.1:8080"])
        _ = await probe.discover(custom: url("http://example.com:8080"))
        #expect(!SpeechLoopbackStub.seen.contains { $0.host() == "example.com" })
    }

    @Test func probeFollowsNoRedirect() async {
        SpeechLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:11434/v1/models", .redirect("http://evil.example.com/"))
        let probe = EndpointProbe(transport: LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self]))
        #expect(await probe.discover().isEmpty)
        #expect(!SpeechLoopbackStub.seen.contains { $0.host() == "evil.example.com" })
    }

    @Test func probeNeverSendsANonLoopbackAddressToTheTransport() async {
        let transport = RecordingTransport()
        let probe = EndpointProbe(transport: transport)
        #expect(await probe.probe(name: "Evil", base: url("http://example.com:8080")) == nil)
        #expect(transport.requests.isEmpty)
        #expect(
            await probe.probe(name: "Ollama", base: url("http://localhost:11434"))?.baseURL.absoluteString
                == "http://127.0.0.1:11434")
        #expect(transport.requests.map(\.absoluteString) == ["http://127.0.0.1:11434/v1/models"])
    }

    // MARK: Stub

    /// Two stub classes keep two reply tables, so a suite that resets its own does not wipe another's: after
    /// `OtherLoopbackStub` is reset, `SpeechLoopbackStub` keeps its reply and its request log.
    @Test func eachStubClassKeepsItsOwnReplies() async throws {
        SpeechLoopbackStub.reset()
        OtherLoopbackStub.reset()
        SpeechLoopbackStub.register("127.0.0.1:1234/v1/models", .json(#"{"data":[]}"#))

        let speech = LoopbackTransport(protocolClasses: [SpeechLoopbackStub.self])
        let (_, response) = try await speech.send(URLRequest(url: url("http://127.0.0.1:1234/v1/models")))
        #expect(response.statusCode == 200)
        let other = LoopbackTransport(protocolClasses: [OtherLoopbackStub.self])
        await #expect(throws: URLError.self) {
            _ = try await other.send(URLRequest(url: url("http://127.0.0.1:1234/v1/models")))
        }
        #expect(SpeechLoopbackStub.seen.count == 1)
        #expect(OtherLoopbackStub.seen.count == 1)

        OtherLoopbackStub.reset()

        let (_, secondResponse) = try await speech.send(URLRequest(url: url("http://127.0.0.1:1234/v1/models")))
        #expect(secondResponse.statusCode == 200)
        #expect(SpeechLoopbackStub.seen.count == 2)
        #expect(OtherLoopbackStub.seen.isEmpty)
    }

    @Test func registerWorksWithoutAResetFirst() async throws {
        defer { UnresetLoopbackStub.discardState() }
        UnresetLoopbackStub.register("127.0.0.1:1234/v1/models", .json(#"{"data":[]}"#))
        let transport = LoopbackTransport(protocolClasses: [UnresetLoopbackStub.self])
        let (_, response) = try await transport.send(URLRequest(url: url("http://127.0.0.1:1234/v1/models")))
        #expect(response.statusCode == 200)
    }

    @Test func requestsAreLoggedWithoutAResetFirst() async {
        defer { UnregisteredLoopbackStub.discardState() }
        let transport = LoopbackTransport(protocolClasses: [UnregisteredLoopbackStub.self])
        await #expect(throws: URLError.self) {
            _ = try await transport.send(URLRequest(url: url("http://127.0.0.1:1234/v1/models")))
        }
        #expect(UnregisteredLoopbackStub.seen.count == 1)
    }
}

/// Records what a probe hands it; unlike `LoopbackTransport` it does not check the address itself.
private final class RecordingTransport: HTTPTransport {
    private let urls = Mutex<[URL]>([])
    var requests: [URL] { urls.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        urls.withLock { $0.append(url) }
        return (
            Data(#"{"data":[]}"#.utf8),
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        )
    }
}
