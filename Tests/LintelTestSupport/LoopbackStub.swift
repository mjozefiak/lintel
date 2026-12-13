import Foundation
import Synchronization

/// A URL protocol that answers by host, port and path, so the transport's session can be exercised without
/// a network. Registered only on the session under test. Its replies are process-wide, so a
/// suite that registers them is serialized. Used by `LintelSpeechTests` and `DictationPluginTests`.
public final class LoopbackStub: URLProtocol, @unchecked Sendable {
    public enum Reply: Sendable {
        case json(String, status: Int = 200)
        case redirect(String)
    }

    nonisolated(unsafe) private static let state = Mutex<(replies: [String: Reply], seen: [URL])>(([:], []))

    /// `key` is `host:port/path`.
    public static func register(_ key: String, _ reply: Reply) { state.withLock { $0.replies[key] = reply } }
    public static func reset() { state.withLock { $0 = ([:], []) } }
    public static var seen: [URL] { state.withLock { $0.seen } }

    override public class func canInit(with request: URLRequest) -> Bool { true }
    override public class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override public func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let key = "\(url.host() ?? ""):\(url.port ?? 80)\(url.path)"
        let reply = Self.state.withLock { state -> Reply? in
            state.seen.append(url)
            return state.replies[key]
        }
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch reply {
        case .json(let body, let status):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
            client?.urlProtocol(
                self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            // The session declines the redirect; the redirect response is the answer.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override public func stopLoading() {}
}
