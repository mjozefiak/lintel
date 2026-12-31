#if DEBUG
import Foundation
import LintelKit
import Synchronization

/// A Google that lives in memory, for QA (`--qa-google`): connected as an invented account, which is the one address
/// the trial writes to, so the whole way from a mail or event card to the result can be seen. The connector, the
/// target lock and the ledger are the real ones. Nothing leaves the process: the network it gives builds no HTTPS
/// transport, opens no browser and starts no sign-in, which would listen on a port.
public enum GoogleDemo {
    public static let argument = "--qa-google"
    public static let modeArgument = "--qa-google-mode"

    /// What the pretend server does; `--qa-google-mode <mode>`, `ok` without one.
    public enum Mode: String, Sendable, CaseIterable {
        case ok
        /// No connection: nothing is sent.
        case offline
        /// Google no longer accepts the sign-in.
        case expired = "401"
        /// The answer to a send and to a new event is lost, and the first question about the event too; the event is
        /// there, and a second try finds it.
        case unknown
    }

    public static let account = "qa@example.com"

    public static func network(keychain: any KeychainClient, mode: Mode) -> ConnectorNetwork {
        let server = GoogleDemoServer(mode: mode)
        return ConnectorNetwork(
            keychain: keychain, admitted: [GoogleConnector.descriptor.id], makeTransport: { _ in server },
            openBrowser: { _ in false }, signsIn: false)
    }

    /// Puts the invented connection and the picked target where a real sign-in would.
    public static func connect(_ environment: ConnectorEnvironment) {
        let id = GoogleConnector.descriptor.id
        try? environment.tokens.save(
            StoredTokens(
                access: "qa-access", refresh: "qa-refresh", scopes: GoogleConnector.scopes, account: account), for: id)
        try? environment.trialSettings.save(
            fields: [
                GoogleConnector.clientIDField: "qa-client", GoogleConnector.clientSecretField: "qa-secret",
                GoogleConnector.subjectKey: "qa-subject",
            ], for: id)
        try? environment.trialSettings.pick(
            [.recipient: account, .calendar: GoogleConnector.primaryCalendar],
            title: "\(account), main calendar", for: id)
    }
}

/// Answers what `GoogleConnector` asks. It keeps the events and counts the mails of this run.
final class GoogleDemoServer: ConnectorTransport {
    struct State {
        /// The events that are there, each as the request that made it.
        var events: [String: Data] = [:]
        var mails = 0
        var lookups = 0
        /// Every new event that arrived, also of an id that is there already.
        var creations = 0
    }

    private let mode: GoogleDemo.Mode
    let state = Mutex(State())

    init(mode: GoogleDemo.Mode) {
        self.mode = mode
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        switch mode {
        case .offline: throw .offline
        case .expired:
            // The call is refused, and so is the refresh that follows.
            return request.url == GoogleAPI.token
                ? Self.json(["error": "invalid_grant"], status: 400) : Self.json([:], status: 401)
        case .ok, .unknown: break
        }
        if request.url == GoogleAPI.revoke { return Self.json([:]) }
        let path = request.url.path()
        if request.url.host() == GoogleAPI.send.host() {
            let number = state.withLock { state in
                state.mails += 1
                return state.mails
            }
            if mode == .unknown { throw .unknownOutcome }
            return Self.json(["id": "qamail\(number)", "threadId": "qamail\(number)"])
        }
        if request.method == "POST" {
            guard let body = request.body,
                let event = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let id = event["id"] as? String
            else { return Self.json([:], status: 400) }
            let isNew = state.withLock { state in
                state.creations += 1
                guard state.events[id] == nil else { return false }
                state.events[id] = body
                return true
            }
            if mode == .unknown { throw .unknownOutcome }
            return isNew ? Self.json(Self.event(id, made: body)) : Self.json([:], status: 409)
        }
        let id = path.split(separator: "/").last.map(String.init) ?? ""
        if request.method == "DELETE" {
            let wasThere = state.withLock { $0.events.removeValue(forKey: id) != nil }
            return Self.json([:], status: wasThere ? 204 : 410)
        }
        let (found, lookup) = state.withLock { state in
            state.lookups += 1
            return (state.events[id], state.lookups)
        }
        if mode == .unknown, lookup == 1 { throw .offline }
        return found.map { Self.json(Self.event(id, made: $0)) } ?? Self.json([:], status: 404)
    }

    private static func event(_ id: String, made body: Data) -> [String: Any] {
        var link = URLComponents()
        link.scheme = "https"
        link.host = "www.google.com"
        link.path = "/calendar/event"
        link.queryItems = [URLQueryItem(name: "eid", value: id)]
        let made = "2026-12-24T10:00:00.000Z"
        var event: [String: Any] = [
            "id": id, "status": "confirmed", "htmlLink": link.string ?? "", "created": made, "updated": made,
            "etag": "\"qa\"",
        ]
        // Undo asks whether the event still reads as it was sent.
        let sent = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        for field in ["summary", "description", "start", "end"] { event[field] = sent[field] }
        return event
    }

    private static func json(_ object: [String: Any], status: Int = 200) -> ConnectorResponse {
        ConnectorResponse(
            status: status, headers: ["content-type": "application/json"],
            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
#endif
