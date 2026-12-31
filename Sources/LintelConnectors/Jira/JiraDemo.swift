#if DEBUG
import Foundation
import LintelKit
import Synchronization

/// A Jira that lives in memory, for QA (`--qa-jira`): connected as an invented account with the project
/// "Lintel próba", so the whole way from a task card to an issue can be seen. The connector, the target lock and the
/// ledger are the real ones. Nothing leaves the process: the network it gives builds no HTTPS transport, opens no
/// browser and lets no token be typed in.
public enum JiraDemo {
    public static let argument = "--qa-jira"
    public static let modeArgument = "--qa-jira-mode"

    /// What the pretend server does; `--qa-jira-mode <mode>`, `ok` without one.
    public enum Mode: String, Sendable, CaseIterable {
        case ok
        /// No connection: nothing is sent.
        case offline
        /// Jira no longer accepts the token.
        case expired = "401"
        /// The issue is made and the answer is lost; a second try finds it.
        case unknown
        /// The project requires a field Lintel does not fill in.
        case required
    }

    static let site = "lintel-proba.atlassian.net"
    static let project = "LP"
    static let issueType = "10001"
    static let title = "Lintel próba (LP) · Task"
    static let account = "qa@example.com · \(site)"

    public static func network(keychain: any KeychainClient, mode: Mode) -> ConnectorNetwork {
        let server = JiraDemoServer(mode: mode)
        return ConnectorNetwork(
            keychain: keychain, admitted: [JiraConnector.descriptor.id], makeTransport: { _ in server },
            openBrowser: { _ in false }, signsIn: false)
    }

    /// Puts the invented connection and the picked project where "Connect" would.
    public static func connect(_ environment: ConnectorEnvironment) {
        let id = JiraConnector.descriptor.id
        try? environment.tokens.save(
            StoredTokens(access: "qa-credential", refresh: "api-token", account: account), for: id)
        try? environment.trialSettings.save(
            fields: [JiraConnector.siteField: site, JiraConnector.emailField: "qa@example.com"], for: id)
        try? environment.trialSettings.pick(
            [.site: site, .project: project, .issueType: issueType], title: title, for: id)
    }
}

/// Answers what `JiraConnector` asks. It keeps the issues made in this run, numbered from `LP-7`.
final class JiraDemoServer: ConnectorTransport {
    struct State {
        /// Issue id to its number.
        var issues: [String: Int] = [:]
        /// Issue id to the property of the try that made it.
        var attempts: [String: String] = [:]
        var made = 0
    }

    private let mode: JiraDemo.Mode
    let state = Mutex(State())

    init(mode: JiraDemo.Mode) {
        self.mode = mode
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        switch mode {
        case .offline: throw .offline
        case .expired: return Self.json([:], status: 401)
        case .ok, .unknown, .required: break
        }
        let path = request.url.path
        if request.method == "POST", path == "/rest/api/3/issue" {
            let sent = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let properties = sent?["properties"] as? [[String: Any]]
            let attempt = (properties?.first?["value"] as? [String: Any])?["attempt"] as? String
            let (id, number) = state.withLock { state in
                state.made += 1
                let id = "\(10_000 + state.made)"
                state.issues[id] = 6 + state.made
                state.attempts[id] = attempt
                return (id, 6 + state.made)
            }
            if mode == .unknown { throw .unknownOutcome }
            return Self.json(["id": id, "key": "\(JiraDemo.project)-\(number)"], status: 201)
        }
        if request.method == "DELETE" {
            let id = request.url.lastPathComponent
            let wasThere = state.withLock { $0.issues.removeValue(forKey: id) != nil }
            return Self.json([:], status: wasThere ? 204 : 404)
        }
        // What Undo reads before it deletes: the issue as it was made, with nobody's work on it.
        if path.hasSuffix("/worklog") { return Self.json(["total": 0, "worklogs": [Any]()]) }
        if path.hasSuffix("/remotelink") {
            return ConnectorResponse(status: 200, headers: [:], body: Data("[]".utf8))
        }
        let id = request.url.lastPathComponent
        if path == "/rest/api/3/issue/\(id)", JiraAPI.isNumber(id) {
            guard state.withLock({ $0.issues[id] }) != nil else { return Self.json([:], status: 404) }
            let made = "2026-12-24T10:00:00.000+0000"
            return Self.json([
                "id": id,
                "fields": [
                    "created": made, "updated": made, "comment": ["total": 0], "attachment": [Any](),
                    "subtasks": [Any](), "issuelinks": [Any](),
                ],
                "changelog": ["total": 0, "histories": [Any]()],
            ])
        }
        switch path {
        case "/rest/api/3/search/jql":
            let found = state.withLock { state in
                state.issues.map { id, number in
                    (id, "\(JiraDemo.project)-\(number)", state.attempts[id] ?? "")
                }
            }
            return Self.json([
                "issues": found.map { id, key, attempt in
                    ["id": id, "key": key, "properties": [JiraAPI.attemptProperty: ["attempt": attempt]]]
                }
            ])
        case "/rest/api/3/myself":
            return Self.json(["accountId": "qa-account"])
        case "/rest/api/3/project/search":
            return Self.json(["values": [["key": JiraDemo.project, "name": "Lintel próba"]]])
        case "/rest/api/3/mypermissions":
            return Self.json(["permissions": ["DELETE_ISSUES": ["havePermission": true]]])
        case "/rest/api/3/issue/createmeta/\(JiraDemo.project)/issuetypes":
            return Self.json(["issueTypes": [["id": JiraDemo.issueType, "name": "Task", "hierarchyLevel": 0]]])
        case "/rest/api/3/issue/createmeta/\(JiraDemo.project)/issuetypes/\(JiraDemo.issueType)":
            var fields: [[String: Any]] = ["summary", "description", "duedate"].map {
                ["fieldId": $0, "name": $0, "required": $0 == "summary"]
            }
            if mode == .required {
                fields.append(["fieldId": "customfield_1", "name": "Cost centre", "required": true])
            }
            return Self.json(["fields": fields, "total": fields.count])
        default:
            return Self.json([:], status: 404)
        }
    }

    private static func json(_ object: [String: Any], status: Int = 200) -> ConnectorResponse {
        ConnectorResponse(
            status: status, headers: ["content-type": "application/json"],
            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
#endif
