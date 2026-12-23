import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// `ActionsServerAddress` and the loopback rule of `LoopbackTransport` (spec `2026-12-09-post-meeting-actions`,
/// step 1.6, D22 = A): the actions server is on this Mac only.
@Suite struct ActionsServerAddressTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test(arguments: [
        "http://127.0.0.1:11434", "http://127.0.0.1", "http://127.1.2.3:80/v1", "http://[::1]:1234",
        "http://localhost:1234", "http://localhost:11434/v1", "HTTP://LOCALHOST:1234",
    ])
    func acceptsALoopbackAddress(_ text: String) {
        #expect(ActionsServerAddress.validated(url(text)) != nil)
        #expect(ActionsServerAddress.isAllowed(url(text)))
    }

    @Test(arguments: [
        // another host or a machine on the network
        "http://example.com", "http://example.com:11434", "https://example.com", "http://192.168.1.10:11434",
        "http://10.0.0.5:11434", "http://172.16.0.1:11434", "http://99.1.2.3:11434",
        // not a loopback spelling
        "http://0.0.0.0:11434", "http://[::ffff:127.0.0.1]", "http://[::ffff:127.0.0.1]:11434",
        "http://2130706433", "http://0177.0.0.1", "http://0x7f.0.0.1", "http://127.1", "http://127.0.0.01",
        "http://127.0.0.256",
        // tricks around the host
        "http://127.0.0.1@evil.com", "http://user:pass@127.0.0.1", "http://localhost.evil.com",
        "http://127.0.0.1.evil.com", "http://evil.example/127.0.0.1", "http://localhost.:1234",
        "http://127.0.0.1.:1234",
        // schemes other than plain http
        "https://127.0.0.1:11434", "ftp://127.0.0.1", "file:///tmp/x",
    ])
    func rejectsARemoteOrDisguisedAddress(_ text: String) {
        #expect(ActionsServerAddress.validated(url(text)) == nil)
        #expect(!ActionsServerAddress.isAllowed(url(text)))
    }

    @Test func parsesTheSettingsTextWithOrWithoutAScheme() {
        #expect(
            ActionsServerAddress.parse("127.0.0.1:11434")?.absoluteString == "http://127.0.0.1:11434")
        #expect(ActionsServerAddress.parse("  localhost:1234  ")?.host() == "127.0.0.1")
        #expect(
            ActionsServerAddress.parse("http://localhost:1234/v1")?.absoluteString
                == "http://127.0.0.1:1234/v1")
        #expect(ActionsServerAddress.parse("http://[::1]:9931")?.host() == "::1")
    }

    @Test(arguments: ["", "   ", "example.com", "http://example.com", "192.168.1.10:11434", "not a url"])
    func refusesTextThatIsNotALoopbackAddress(_ text: String) {
        #expect(ActionsServerAddress.parse(text) == nil)
    }

    /// The transport refuses the same remote address before sending anything (no socket is opened).
    @Test func theLoopbackTransportRefusesARemoteAddressBeforeSending() async {
        let remote = url("http://example.com:11434/v1/models")
        #expect(ActionsServerAddress.validated(remote) == nil)
        await #expect(throws: TransportError.notLoopback) {
            _ = try await LoopbackTransport().send(URLRequest(url: remote))
        }
    }

    /// A localhost address accepted here is sent to `127.0.0.1` (the policy's own rewrite), never to a
    /// name that could resolve elsewhere.
    @Test func localhostIsRewrittenToTheNumericLoopback() throws {
        let rewritten = try #require(ActionsServerAddress.validated(url("http://localhost:1234/v1")))
        #expect(rewritten.host() == "127.0.0.1")
        #expect(rewritten.port == 1234)
    }
}
