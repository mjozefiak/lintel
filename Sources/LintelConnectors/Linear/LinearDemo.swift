#if DEBUG
import Foundation
import LintelKit
import Synchronization

/// A Linear that lives in memory, for QA (`--qa-linear`): connected as an invented account with the team
/// "Lintel próba", so the whole way from a task card to an issue can be seen. The connector, the target lock and the
/// ledger are the real ones. Nothing leaves the process: the network it gives builds no HTTPS transport, opens no
/// browser and starts no sign-in, which would listen on a port.
public enum LinearDemo {
    public static let argument = "--qa-linear"

    /// What the pretend server does; `--qa-linear-mode <mode>`, `ok` without one.
    public enum Mode: String, Sendable, CaseIterable {
        case ok
        /// No connection: nothing is sent.
        case offline
        /// Linear no longer accepts the sign-in.
        case expired = "401"
        /// The answer to a create is lost and the first question about the issue is too; the issue is there, and a
        /// second try finds it.
        case unknown
    }

    static let team = "qa-team"
    static let teamTitle = "Lintel próba (PRO)"
    static let account = "qa@example.com · lintel-proba"

    public static func network(keychain: any KeychainClient, mode: Mode) -> ConnectorNetwork {
        let server = LinearDemoServer(mode: mode)
        return ConnectorNetwork(
            keychain: keychain, admitted: [LinearConnector.descriptor.id], makeTransport: { _ in server },
            openBrowser: { _ in false }, signsIn: false)
    }

    /// Puts the invented connection and the picked team where a real sign-in would.
    public static func connect(_ environment: ConnectorEnvironment) {
        let id = LinearConnector.descriptor.id
        try? environment.tokens.save(
            StoredTokens(access: "qa-access", refresh: "qa-refresh", account: account), for: id)
        try? environment.trialSettings.save(fields: [LinearConnector.clientIDField: "qa-client"], for: id)
        try? environment.trialSettings.pick([.team: team], title: teamTitle, for: id)
    }
}

/// Answers what `LinearConnector` asks. It keeps the issues made in this run, numbered from `PRO-7`.
final class LinearDemoServer: ConnectorTransport {
    struct State {
        /// Issue id (ours, a UUID) to its number.
        var issues: [String: Int] = [:]
        /// Issue id to the team it was made in.
        var teams: [String: String] = [:]
        var canceled: Set<String> = []
        var lookups = 0
        /// Every create request that arrived, also of an id that is there already.
        var creations = 0
    }

    private let mode: LinearDemo.Mode
    let state = Mutex(State())

    init(mode: LinearDemo.Mode) {
        self.mode = mode
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        switch mode {
        case .offline: throw .offline
        case .expired:
            // The call is refused, and so is the refresh that follows.
            return request.url == LinearAPI.token
                ? Self.json(["error": "invalid_grant"], status: 400) : Self.json([:], status: 401)
        case .ok, .unknown: break
        }
        guard request.url == LinearAPI.graphql,
            let body = request.body,
            let call = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let query = call["query"] as? String
        else { return Self.json([:]) }
        let variables = call["variables"] as? [String: Any] ?? [:]
        let input = variables["input"] as? [String: Any] ?? [:]
        if query.contains("mutation IssueCreate") {
            guard let id = input["id"] as? String, let teamID = input["teamId"] as? String else {
                return Self.json([:], status: 400)
            }
            let (number, team) = state.withLock { state in
                state.creations += 1
                let number = state.issues[id] ?? 7 + state.issues.count
                state.issues[id] = number
                let team = state.teams[id] ?? teamID
                state.teams[id] = team
                return (number, team)
            }
            if mode == .unknown { throw .unknownOutcome }
            return Self.json(["data": ["issueCreate": ["success": true, "issue": Self.issue(id, number, team)]]])
        }
        if query.contains("mutation IssueCancel") {
            let id = variables["id"] as? String ?? ""
            let isThere = state.withLock { state in
                guard state.issues[id] != nil else { return false }
                state.canceled.insert(id)
                return true
            }
            return Self.json(["data": ["issueUpdate": ["success": isThere]]])
        }
        if query.contains("query Issue(") {
            let id = variables["id"] as? String ?? ""
            let (number, team, lookup) = state.withLock { state in
                state.lookups += 1
                return (state.issues[id], state.teams[id], state.lookups)
            }
            if mode == .unknown, lookup == 1 { throw .offline }
            guard let number, let team else {
                return Self.json(["errors": [["message": "Entity not found"]], "data": NSNull()])
            }
            return Self.json(["data": ["issue": Self.issue(id, number, team)]])
        }
        if query.contains("query Team(") {
            let id = variables["id"] as? String ?? ""
            let team: Any = id == LinearDemo.team ? ["id": id] : NSNull()
            return Self.json(["data": ["team": team]])
        }
        // What Undo reads before it cancels: the issue as it was made, with nobody's work on it.
        if query.contains("query IssueChanges(") {
            let id = variables["id"] as? String ?? ""
            guard let team = state.withLock({ $0.teams[id] }) else { return Self.json(["data": ["issue": NSNull()]]) }
            let made = "2026-12-24T10:00:00.000Z"
            let none: [String: Any] = ["nodes": [Any]()]
            return Self.json([
                "data": [
                    "issue": [
                        "id": id, "team": ["id": team], "createdAt": made, "updatedAt": made, "comments": none,
                        "attachments": none,
                        "children": none, "relations": none, "inverseRelations": none,
                        "history": ["nodes": [Any](), "pageInfo": ["hasNextPage": false]],
                    ]
                ]
            ])
        }
        if query.contains("workflowStates") {
            return Self.json(["data": ["workflowStates": ["nodes": [["id": "qa-canceled", "position": 1]]]]])
        }
        if query.contains("teams") {
            return Self.json([
                "data": ["teams": ["nodes": [["id": LinearDemo.team, "name": "Lintel próba", "key": "PRO"]]]]
            ])
        }
        return Self.json([:])
    }

    private static func issue(_ id: String, _ number: Int, _ team: String) -> [String: Any] {
        var link = URLComponents()
        link.scheme = "https"
        link.host = LinearAPI.webHost
        link.path = "/lintel-proba/issue/PRO-\(number)"
        return ["id": id, "team": ["id": team], "identifier": "PRO-\(number)", "url": link.string ?? ""]
    }

    private static func json(_ object: [String: Any], status: Int = 200) -> ConnectorResponse {
        ConnectorResponse(
            status: status, headers: ["content-type": "application/json"],
            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
#endif
