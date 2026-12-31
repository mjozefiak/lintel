import Foundation
import LintelTestSupport
import Network
import Synchronization

@testable import LintelConnectors

/// A plain HTTP server on `127.0.0.1` for one test. It answers every request the same way and keeps what it got.
final class LoopbackServer: Sendable {
    enum Reply: Sendable {
        case answer(status: Int, headers: [String: String] = [:], body: Data = Data())
        /// Takes the request and closes.
        case hangUp
        /// Takes the request and says nothing.
        case silence
        /// Answers the first bytes, whatever they are, with a text that is neither TLS nor HTTP.
        case plainText
    }

    let port: UInt16
    /// One per whole request.
    let arrived = CountLatch()
    /// One per piece of data, of whatever protocol.
    let touched = CountLatch()
    private let listener: NWListener
    private let queue: DispatchQueue
    private let reply: Reply
    private let state = Mutex<(requests: [String], connections: [NWConnection])>(([], []))

    var requests: [String] { state.withLock { $0.requests } }

    static func start(_ reply: Reply) async throws -> LoopbackServer {
        let queue = DispatchQueue(label: "lintel.tests.server")
        guard case .bound(let listener, let port) = await LoopbackRedirectListener.bind(.ipv4(.loopback), .any, queue)
        else { throw CancellationError() }
        return LoopbackServer(listener, port: port.rawValue, queue: queue, reply: reply)
    }

    private init(_ listener: NWListener, port: UInt16, queue: DispatchQueue, reply: Reply) {
        (self.listener, self.port, self.queue, self.reply) = (listener, port, queue, reply)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            state.withLock { $0.connections.append(connection) }
            connection.start(queue: queue)
            receive(on: connection, after: Data())
        }
    }

    deinit { stop() }

    func stop() {
        listener.cancel()
        for connection in state.withLock({ $0.connections }) { connection.cancel() }
    }

    func url(_ path: String = "/") -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)") ?? URL(filePath: "/")
    }

    private func receive(on connection: NWConnection, after start: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, _ in
            guard let self, let data else { return connection.cancel() }
            touched.increment()
            let received = start + data
            if case .plainText = reply { return respond(on: connection) }
            guard Self.isWhole(received) else { return receive(on: connection, after: received) }
            state.withLock { $0.requests.append(String(decoding: received, as: UTF8.self)) }
            arrived.increment()
            respond(on: connection)
        }
    }

    private static func isWhole(_ request: Data) -> Bool {
        guard let end = request.firstRange(of: Data("\r\n\r\n".utf8)) else { return false }
        let head = String(decoding: request[..<end.lowerBound], as: UTF8.self)
        let length = head.firstMatch(of: /(?i)content-length: (\d+)/).flatMap { Int($0.1) } ?? 0
        return request.count - end.upperBound >= length
    }

    private func respond(on connection: NWConnection) {
        switch reply {
        case .silence: break
        case .plainText:
            connection.send(
                content: Data("hello\r\n".utf8), contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() })
        case .hangUp: connection.cancel()
        case .answer(let status, let headers, let body):
            var head = "HTTP/1.1 \(status) Test\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
            for (name, value) in headers { head += "\(name): \(value)\r\n" }
            connection.send(
                content: Data((head + "\r\n").utf8) + body, contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// A browser's connection to this Mac, down to its bytes.
final class LoopbackClient: Sendable {
    private let connection: NWConnection

    /// `nil` when nobody listens there. The limit only turns a hang into a failure. The reason is printed: a refusal
    /// nobody expected must say why.
    ///
    /// The local end is bound before it connects, so the system gives it a port that no other socket on this address
    /// has. Without that it can pick a pair that is in use, and `NWConnection` then waits with "Address already in use"
    /// for good, also after the pair is free again.
    init?(port: UInt16, at host: NWEndpoint.Host = .ipv4(.loopback)) async {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
        connection = NWConnection(host: host, port: port, using: parameters)
        let (states, continuation) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { continuation.yield($0) }
        connection.start(queue: DispatchQueue(label: "lintel.tests.client"))
        let limit = Task { [connection] in
            try await HangGuard.expire(after: .seconds(20))
            connection.cancel()
        }
        defer { limit.cancel() }
        for await state in states {
            switch state {
            case .ready: return
            case .waiting(let error) where error != .posix(.ECONNREFUSED):
                print("LoopbackClient: port \(port) waits: \(error)")
            case .waiting(let error), .failed(let error):
                print("LoopbackClient: port \(port) gave up: \(error)")
                connection.cancel()
                return nil
            case .cancelled:
                print("LoopbackClient: port \(port) gave up: no answer in 20 s")
                return nil
            default: continue
            }
        }
        return nil
    }

    deinit { connection.cancel() }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    /// Everything the other side sends until it closes. The limit only turns a hang into a failure.
    func answer() async -> String {
        let limit = Task {
            try await HangGuard.expire(after: .seconds(20))
            connection.cancel()
        }
        defer { limit.cancel() }
        var all = Data()
        while true {
            let (data, isOver) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isEnd, error in
                    continuation.resume(returning: (data, isEnd || error != nil || data == nil))
                }
            }
            all += data ?? Data()
            if isOver { return String(decoding: all, as: UTF8.self) }
        }
    }
}

func getRequest(_ target: String, host: String, method: String = "GET") -> String {
    "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\nAccept: text/html\r\n\r\n"
}

/// What `body` throws; `nil` when it succeeds.
func connectorError(_ body: () async throws(ConnectorError) -> Void) async -> ConnectorError? {
    do {
        try await body()
        return nil
    } catch {
        return error
    }
}
