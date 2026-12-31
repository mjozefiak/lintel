import Foundation
import LintelKit
import Synchronization

@testable import LintelConnectors

/// The server of a networked app, in memory: nothing is ever sent. It answers from `reply`, keeps every request that
/// reached it and fails the way `HTTPSConnectorTransport` does.
final class FakeConnectorServer: Sendable {
    enum Reply: Sendable {
        case answer(ConnectorResponse)
        /// The request went out and the connection dropped before the answer.
        case dropped
        /// No connection; nothing went out.
        case offline

        static func json(_ text: String, status: Int = 200) -> Reply {
            .answer(ConnectorResponse(status: status, body: Data(text.utf8)))
        }

        static func status(_ status: Int) -> Reply { .answer(ConnectorResponse(status: status)) }
    }

    private let received = Mutex<[ConnectorRequest]>([])
    private let reply: Mutex<@Sendable (ConnectorRequest) -> Reply>
    /// Linear's read of the team right before a write, answered apart from `reply`: what a test of the write itself
    /// scripts says nothing about it.
    private let teamReply = Mutex<@Sendable (ConnectorRequest) -> Reply>({ FakeConnectorServer.sameTeam($0) })

    init(_ reply: @escaping @Sendable (ConnectorRequest) -> Reply = { _ in .status(500) }) {
        self.reply = Mutex(reply)
    }

    /// The answers from now on.
    func answers(_ reply: @escaping @Sendable (ConnectorRequest) -> Reply) {
        self.reply.withLock { $0 = reply }
    }

    /// The answers to a read of the team from now on.
    func answersTeamReads(_ reply: @escaping @Sendable (ConnectorRequest) -> Reply) {
        teamReply.withLock { $0 = reply }
    }

    /// The team that was asked for is there.
    static func sameTeam(_ request: ConnectorRequest) -> Reply {
        .json(#"{"data":{"team":{"id":"\#(variables(request)["id"] as? String ?? "")"}}}"#)
    }

    static func isTeamRead(_ request: ConnectorRequest) -> Bool {
        body(request).contains("query Team(")
    }

    /// The variables of a GraphQL request.
    static func variables(_ request: ConnectorRequest) -> [String: Any] {
        let body = try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
        return body?["variables"] as? [String: Any] ?? [:]
    }

    var requests: [ConnectorRequest] { received.withLock { $0 } }
    var bodies: [String] { requests.map(Self.body) }

    static func body(_ request: ConnectorRequest) -> String {
        String(decoding: request.body ?? Data(), as: UTF8.self)
    }

    /// The network of an environment that talks to this server. Only `admitted` apps have a way to it.
    func network(
        keychain: any KeychainClient, admitted: Set<ConnectorID>,
        browser: @escaping BrowserOpener = { _ in false }
    ) -> ConnectorNetwork {
        ConnectorNetwork(
            keychain: keychain, admitted: admitted, makeTransport: { self.transport(to: $0) }, openBrowser: browser)
    }

    /// The way to this server for a network that is built another way.
    func transport(to hosts: HostAllowlist) -> any ConnectorTransport {
        Transport(server: self, hosts: hosts)
    }

    private struct Transport: ConnectorTransport {
        let server: FakeConnectorServer
        let hosts: HostAllowlist

        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            guard hosts.allows(request.url) else { throw .rejected(httpStatus: nil) }
            server.received.withLock { $0.append(request) }
            let isTeamRead = FakeConnectorServer.isTeamRead(request)
            let answer = isTeamRead ? server.teamReply.withLock { $0 } : server.reply.withLock { $0 }
            switch answer(request) {
            case .answer(let response):
                return response
            case .dropped:
                throw .unfinished(
                    request.effect, bytesSent: 100, requestStarted: true, isExpired: false, tooLargeAnswer: nil,
                    cause: .networkConnectionLost)
            case .offline:
                throw .unfinished(
                    request.effect, bytesSent: 0, requestStarted: false, isExpired: false, tooLargeAnswer: nil,
                    cause: .notConnectedToInternet)
            }
        }
    }
}
