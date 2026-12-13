import Foundation
import Synchronization

// Plain `@unchecked Sendable` justification (CODE_REVIEW.md): the only shared mutable state is `states`, a
// `Mutex` guarding every reply table and request log; the rest of the type is per request.

/// A URL protocol that answers by host, port and path, so the transport's session can be exercised without
/// a network. Registered only on the session under test. Each concrete subclass has its own replies, so two
/// suites that run in parallel cannot reset each other's. Used by `LintelSpeechTests` and
/// `DictationPluginTests`, each through a subclass of its own.
open class LoopbackStub: URLProtocol, @unchecked Sendable {
    public enum Reply: Sendable {
        case json(String, status: Int = 200)
        case redirect(String)
    }

    /// One reply table and one request log, keyed by the concrete stub class.
    private final class State {
        var replies: [String: Reply] = [:]
        var seen: [URL] = []
    }

    private static let states = Mutex<[ObjectIdentifier: State]>([:])

    /// `key` is `host:port/path`.
    public static func register(_ key: String, _ reply: Reply) {
        states.withLock { states in state(of: self, in: &states).replies[key] = reply }
    }
    public static func reset() {
        states.withLock { states in states[ObjectIdentifier(self)] = State() }
    }

    /// Drops one stub class's reply table and request log, so a test that never resets meets the
    /// first-use condition again on the next run in the same process.
    public static func discardState() {
        states.withLock { states in states[ObjectIdentifier(self)] = nil }
    }
    public static var seen: [URL] {
        states.withLock { states in state(of: self, in: &states).seen }
    }

    /// The table of one stub class, stored on first use. `State` is a class, so a dictionary's `default:`
    /// subscript would hand out a new object without storing it.
    private static func state(of stub: AnyClass, in states: inout [ObjectIdentifier: State]) -> State {
        if let state = states[ObjectIdentifier(stub)] { return state }
        let state = State()
        states[ObjectIdentifier(stub)] = state
        return state
    }

    override public class func canInit(with request: URLRequest) -> Bool { true }
    override public class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override public func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let key = "\(url.host() ?? ""):\(url.port ?? 80)\(url.path)"
        let reply = Self.states.withLock { states -> Reply? in
            let state = Self.state(of: Self.self, in: &states)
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
