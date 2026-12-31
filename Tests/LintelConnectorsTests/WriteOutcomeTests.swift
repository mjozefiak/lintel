import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// The one rule of every write of a connected app (LIN-126): it worked only with the answer the call expects, it was
/// refused only with a status that surely means nothing was written, and every other answer does not say. The same
/// table over every write, so no app keeps a list of its own.
@Suite struct WriteOutcomeTests {
    enum Write: CaseIterable, Sendable {
        case googleMail, googleEvent, linearIssue, jiraIssue
    }

    enum Undo: CaseIterable, Sendable {
        case googleEvent, linearIssue, jiraIssue
    }

    /// What a server may answer a write with, here without a body; `dropped` is a connection lost after the request
    /// went out.
    static let dropped = 0
    static let answers = [
        200, 201, 202, 203, 204, 206, 301, 302, 303, 307, 308, 400, 401, 403, 404, 408, 409, 410, 412, 422, 425, 429,
        499, 500, 502, 503, dropped,
    ]

    /// The statuses that surely mean nothing was written. Stated here on its own: a status added to the list of the
    /// app has to be added here by hand.
    static let refusals: Set<Int> = [400, 401, 403, 404, 410, 422, 429]

    /// Linear answers in GraphQL, and its 400 refuses only when the body says so (`LinearAPI.read`): with no body, as
    /// here, it does not.
    private static func refuses(_ status: Int, _ write: Write) -> Bool {
        refusals.contains(status) && !(write == .linearIssue && status == 400)
    }

    /// What a refusal is called; 404 and 410 differ by app, as they did before.
    private static func refusal(_ status: Int, google: Bool, jira: Bool) -> ConnectorError {
        switch status {
        case 401: .signInExpired
        case 403: .forbidden
        case 404 where google || jira: .notFound
        case 410 where google: .notFound
        case 429: .rateLimited
        default: .rejected(httpStatus: status)
        }
    }

    // MARK: Creating and sending

    @Test(arguments: Write.allCases, answers)
    func anAnswerToAWriteMeansTheSameInEveryApp(_ write: Write, _ status: Int) async throws {
        let app = try PretendApp(write)
        app.answersWrites(status, making: false)
        let expected =
            Self.refuses(status, write)
            ? Self.refusal(status, google: write == .googleMail || write == .googleEvent, jira: write == .jiraIssue)
            : .unknownOutcome
        #expect(await app.click() == expected)
        // A 401 gives one new access token and one more try; an API token has none to give.
        #expect(app.writes == (status == 401 && write != .jiraIssue ? 2 : 1))
        // The try's id stays exactly when the answer does not say; a mail has none.
        #expect(app.entries.count == (expected == .unknownOutcome && write != .googleMail ? 1 : 0))
    }

    /// The reviewer's probe: the app makes the thing, answers the write oddly and cannot be asked either. One more
    /// click: still one thing.
    @Test(
        arguments: [Write.googleEvent, .linearIssue, .jiraIssue], answers.filter { !refusals.contains($0) })
    func anOddAnswerAndOneMoreClickMakeOneThing(_ write: Write, _ status: Int) async throws {
        let app = try PretendApp(write)
        app.answersWrites(status, making: true)
        #expect(await app.click() == .unknownOutcome)
        #expect(app.things.count == 1)
        #expect(app.entries.count == 1)
        app.answersNormally()
        app.clock.advance(by: .seconds(60))
        #expect(await app.click() == nil)
        #expect(app.things.count == 1)
    }

    /// The same, clicked again while the app can be asked at once.
    @Test(
        arguments: [Write.googleEvent, .linearIssue, .jiraIssue], answers.filter { !refusals.contains($0) })
    func anOddAnswerFromAnAppThatCanBeAskedMakesOneThing(_ write: Write, _ status: Int) async throws {
        let app = try PretendApp(write)
        app.answersWrites(status, making: true, canBeAsked: true)
        let first = await app.click()
        #expect(first == nil || first == .unknownOutcome)
        app.answersNormally()
        #expect(await app.click() == nil)
        #expect(app.things.count == 1)
    }

    /// A mail has no id and nothing to ask: the one click sends once and says it does not know, so the card waits for
    /// the Sent folder (`MeetingActionMapping.asksSentCheck`).
    @Test(arguments: answers.filter { !refusals.contains($0) })
    func anOddAnswerToAMailThatWentOutIsNotARefusal(_ status: Int) async throws {
        let app = try PretendApp(.googleMail)
        app.answersWrites(status, making: true)
        #expect(await app.click() == .unknownOutcome)
        #expect(app.things.count == 1 && app.writes == 1)
    }

    /// Jira may say in a header that nobody was signed in, whatever the status; a status that does not surely refuse
    /// still does not say.
    @Test(arguments: [200, 201, 302, 500])
    func jirasSignInHeaderDoesNotMakeAnOddAnswerARefusal(_ status: Int) async throws {
        let app = try PretendApp(.jiraIssue)
        app.answersWrites(status, making: false, headers: ["x-seraph-loginreason": "AUTHENTICATED_FAILED"])
        #expect(await app.click() == .unknownOutcome)
        #expect(app.entries.count == 1)
    }

    /// The ledger may hold the card's try: when it cannot be read once, the card's next click sends nothing at all.
    @Test(arguments: [Write.googleEvent, .linearIssue, .jiraIssue])
    func aLedgerThatCannotBeReadSendsNothing(_ write: Write) async throws {
        let app = try PretendApp(write)
        app.answersWrites(WriteOutcomeTests.dropped, making: true)
        #expect(await app.click() == .unknownOutcome)
        app.answersNormally()
        let sent = app.requests
        app.failsNextLedgerRead()
        #expect(await app.click() == .rejected(httpStatus: nil))
        #expect(app.requests == sent)
        #expect(app.things.count == 1)
        // Readable again: the thing that is there is taken.
        #expect(await app.click() == nil)
        #expect(app.things.count == 1)
    }

    // MARK: Undo

    @Test(arguments: Undo.allCases, answers)
    func anAnswerToAnUndoMeansTheSameInEveryApp(_ undo: Undo, _ status: Int) async throws {
        let write: Write =
            switch undo {
            case .googleEvent: .googleEvent
            case .linearIssue: .linearIssue
            case .jiraIssue: .jiraIssue
            }
        let app = try PretendApp(write)
        let remoteID = try #require(await app.made())
        app.answersWrites(status, making: false)
        let connector = app.connector()
        let kind: ActionKind = write == .googleEvent ? .event : .task
        let error = await connectorError { () throws(ConnectorError) in
            try await connector.revert(remoteID: remoteID, kind: kind)
        }
        let google = undo == .googleEvent
        let expected: ConnectorError? =
            if google && [200, 204, 404, 410].contains(status) {
                // Deleted, or gone already.
                nil
            } else if google && status == 412 {
                // Another version than the one that was read (`If-Match`).
                .changedSince
            } else if undo == .jiraIssue && status == 204 {
                nil
            } else if Self.refuses(status, write) {
                Self.refusal(status, google: google, jira: undo == .jiraIssue)
            } else {
                .unknownOutcome
            }
        #expect(error == expected)
        #expect((app.environment.ledger.find(remoteID, for: app.id) == nil) == (expected == nil))
    }
}

/// One app over a server in memory that keeps what it is asked to make and can answer a write oddly.
private final class PretendApp: Sendable {
    private struct Odd {
        var status: Int
        /// Whether the app does what it was asked before it answers so.
        var making: Bool
        var canBeAsked: Bool
        var headers: [String: String]
    }

    private struct State {
        var odd: Odd?
        /// The ids of what the app holds.
        var things: [String] = []
        var writes = 0
    }

    let write: WriteOutcomeTests.Write
    let clock = TestClock()
    private let keychain = FakeKeychain()
    private let server = FakeConnectorServer()
    private let state = Mutex(State())

    var things: [String] { state.withLock { $0.things } }
    var requests: Int { server.requests.count }

    func failsNextLedgerRead() {
        keychain.state.withLock { $0.unreadable[CreatedLedger.service] = 1 }
    }
    /// The requests that would change something.
    var writes: Int { state.withLock { $0.writes } }
    var entries: [CreatedItem] { environment.ledger.items(for: id) }

    var id: ConnectorID {
        switch write {
        case .googleMail, .googleEvent: GoogleConnector.descriptor.id
        case .linearIssue: LinearConnector.descriptor.id
        case .jiraIssue: JiraConnector.descriptor.id
        }
    }

    var environment: ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: clock.date(origin: completion), network: server.network(keychain: keychain, admitted: [id]))
    }

    init(_ write: WriteOutcomeTests.Write) throws {
        self.write = write
        let environment = environment
        let (account, targets): (String, [TargetKey: String]) =
            switch write {
            case .googleMail, .googleEvent:
                (
                    GoogleConnectorTests.account,
                    [.recipient: GoogleConnectorTests.account, .calendar: "primary"]
                )
            case .linearIssue: (LinearConnectorTests.account, [.team: LinearConnectorTests.team])
            case .jiraIssue:
                (
                    "ann@example.com · \(JiraConnectorTests.site)",
                    [
                        .site: JiraConnectorTests.site, .project: JiraConnectorTests.project,
                        .issueType: JiraConnectorTests.type,
                    ]
                )
            }
        try environment.tokens.save(
            StoredTokens(
                access: "access-1", refresh: write == .jiraIssue ? "api-token" : "refresh-1",
                scopes: GoogleConnector.scopes, account: account), for: id)
        try environment.trialSettings.save(
            fields: [
                "clientID": "client-1", "clientSecret": "s3cret", JiraConnector.siteField: JiraConnectorTests.site,
                JiraConnector.emailField: "ann@example.com",
            ], for: id)
        try environment.trialSettings.pick(targets, title: "Test", for: id)
        answersNormally()
    }

    func connector() -> any TrialConnector {
        switch write {
        case .googleMail, .googleEvent: GoogleConnector(environment: environment)
        case .linearIssue: LinearConnector(environment: environment)
        case .jiraIssue: JiraConnector(environment: environment)
        }
    }

    private var draft: ActionDraft {
        switch write {
        case .googleMail: GoogleConnectorTests.mail()
        case .googleEvent: GoogleConnectorTests.meeting()
        case .linearIssue: LinearConnectorTests.draft()
        case .jiraIssue: JiraConnectorTests.draft()
        }
    }

    /// One approval of the same card: what it ends with, `nil` for done.
    func click() async -> ConnectorError? {
        let connector = connector()
        let draft = draft
        return await connectorError { () throws(ConnectorError) in
            _ = try await connector.execute(draft, context: ActionExecutionContext(actionID: "card-1"))
        }
    }

    /// The card approved while all is well: the id that Undo takes.
    func made() async -> String? {
        try? await connector().execute(draft, context: ActionExecutionContext(actionID: "card-1")).remoteID
    }

    func answersWrites(
        _ status: Int, making: Bool, canBeAsked: Bool = false, headers: [String: String] = [:]
    ) {
        state.withLock {
            $0.odd = Odd(status: status, making: making, canBeAsked: canBeAsked, headers: headers)
            $0.writes = 0
        }
        server.answers { [unowned self] in answer($0) }
    }

    func answersNormally() {
        state.withLock { $0.odd = nil }
        server.answers { [unowned self] in answer($0) }
    }

    // MARK: The server

    private func answer(_ request: ConnectorRequest) -> FakeConnectorServer.Reply {
        if request.url.path().hasSuffix("/token") {
            return .json(#"{"access_token":"access-2","token_type":"Bearer","expires_in":3600}"#)
        }
        let text = FakeConnectorServer.body(request)
        let isWrite =
            switch write {
            case .linearIssue: text.contains("mutation ")
            default: request.method == "POST" || request.method == "DELETE"
            }
        return state.withLock { state in
            guard isWrite else { return read(request, state) }
            state.writes += 1
            guard let odd = state.odd else { return perform(request, &state) }
            if odd.making { _ = perform(request, &state) }
            if odd.status == WriteOutcomeTests.dropped { return .dropped }
            return .answer(ConnectorResponse(status: odd.status, headers: odd.headers))
        }
    }

    /// Does what a write asks and says so.
    private func perform(_ request: ConnectorRequest, _ state: inout State) -> FakeConnectorServer.Reply {
        let body = GoogleConnectorTests.posted(request)
        switch write {
        case .googleMail:
            state.things.append("mail-\(state.things.count)")
            return .json(GoogleConnectorTests.sent)
        case .googleEvent:
            if request.method == "DELETE" { return .status(204) }
            let id = body["id"] as? String ?? ""
            if state.things.contains(id) { return .status(409) }
            state.things.append(id)
            return .json(GoogleConnectorTests.event(id))
        case .linearIssue:
            if FakeConnectorServer.body(request).contains("mutation IssueCancel") {
                return .json(#"{"data":{"issueUpdate":{"success":true}}}"#)
            }
            let input = (body["variables"] as? [String: Any])?["input"] as? [String: Any]
            let id = input?["id"] as? String ?? ""
            // One id is one issue.
            if state.things.contains(id) {
                return .json(#"{"errors":[{"extensions":{"code":"INPUT_ERROR"}}],"data":null}"#)
            }
            state.things.append(id)
            return LinearConnectorTests.answer(LinearConnectorTests.created, to: request)
        case .jiraIssue:
            if request.method == "DELETE" { return .status(204) }
            let property = (body["properties"] as? [[String: Any]])?.first?["value"] as? [String: Any]
            state.things.append(property?["attempt"] as? String ?? "")
            return .json(JiraConnectorTests.created, status: 201)
        }
    }

    /// What the app shows. The question about a thing that may have been made has no answer while the app cannot be
    /// asked.
    private func read(_ request: ConnectorRequest, _ state: State) -> FakeConnectorServer.Reply {
        let cannotBeAsked = state.odd.map { $0.making && !$0.canBeAsked } ?? false
        switch write {
        case .googleMail: return .status(500)
        case .googleEvent:
            if cannotBeAsked { return .status(500) }
            let id = request.url.lastPathComponent
            return state.things.contains(id) ? .json(GoogleConnectorTests.event(id)) : .status(404)
        case .linearIssue:
            let text = FakeConnectorServer.body(request)
            let asked = FakeConnectorServer.variables(request)["id"] as? String ?? ""
            if text.contains("query CanceledStates") {
                return .json(#"{"data":{"workflowStates":{"nodes":[{"id":"state-canceled","position":1}]}}}"#)
            }
            if text.contains("query IssueChanges(") {
                let none = #"{"nodes":[]}"#
                return .json(
                    #"{"data":{"issue":{"id":"\#(asked)","team":{"id":"\#(LinearConnectorTests.team)"},"#
                        + #""createdAt":"2026-12-24T10:00:00.000Z","#
                        + #""updatedAt":"2026-12-24T10:00:00.000Z","archivedAt":null,"trashed":null,"#
                        + #""comments":\#(none),"attachments":\#(none),"children":\#(none),"relations":\#(none),"#
                        + #""inverseRelations":\#(none),"history":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}}"#)
            }
            if cannotBeAsked { return .status(500) }
            guard state.things.contains(asked) else {
                return .json(#"{"errors":[{"message":"Entity not found"}],"data":null}"#)
            }
            return .json(
                #"{"data":{"issue":{"id":"\#(asked)","team":{"id":"\#(LinearConnectorTests.team)"},"#
                    + #""identifier":"TST-1","url":"https://linear.app/proba/issue/TST-1/export"}}}"#)
        case .jiraIssue:
            guard request.url.path.hasSuffix("/search/jql") else {
                if case .answer(let response) = JiraConnectorTests.jira()(request) { return .answer(response) }
                return .status(500)
            }
            if cannotBeAsked { return .status(500) }
            let issues = state.things.map {
                #"{"id":"10024","key":"PRO-7","fields":{"summary":"CSV export drops the last row"},"#
                    + #""properties":{"lintel.attempt":{"attempt":"\#($0)"}}}"#
            }
            return .json(#"{"issues":[\#(issues.joined(separator: ","))],"isLast":true}"#)
        }
    }
}
