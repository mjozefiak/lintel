import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Every request that changes something in Linear looks right before it leaves, also when it leaves again: a doubt
/// about the team, the ledger, the pick or the account, and it stays here. Counted on a transport in memory; every
/// account, team and issue is invented.
@Suite struct LinearWriteGuardTests {
    /// A write, and the last read before it.
    enum Write: CaseIterable, Sendable {
        /// A first create: the read of the team.
        case create
        /// The same card after a lost answer: the question about the issue.
        case retryAtTheIssue
        /// The same card after a lost answer: the read of the team.
        case retryAtTheTeam
        /// A create that got a 401: the read of the team before it leaves again.
        case createAfterARefresh
        /// A create whose token ran out after the first read: the read of the team with the new one.
        case createOnANewToken
        /// An Undo: the read of the issue.
        case undo
        /// An Undo that got a 401: the read of the issue before the change leaves again.
        case undoAfterARefresh
        /// An Undo whose token ran out after the read of the issue: the read with the new one.
        case undoOnANewToken
    }

    enum Doubt: CaseIterable, Sendable {
        /// The control: with no doubt the write leaves.
        case none
        case noTeam
        case anotherTeam
        case failedRead
        case unreadableLedger
        case anotherPick
        case anotherAccount
    }

    @Test(arguments: Write.allCases, Doubt.allCases)
    func aDoubtRightBeforeAWriteKeepsItHere(_ write: Write, _ doubt: Doubt) async throws {
        let rig = try Rig(write, doubt)
        try await rig.prepare()
        let before = rig.writes
        let error = await rig.act()
        // A write that got a 401 had left before the doubt; it does not leave a second time.
        let refused = write == .createAfterARefresh || write == .undoAfterARefresh ? 1 : 0
        #expect(rig.writes - before == refused + (doubt == .none ? 1 : 0))
        #expect((error == nil) == (doubt == .none))
        #expect(rig.wasReached, "the read the doubt is about never happened")
    }
}

/// One Linear, ready for one write whose last read before it can be made doubtful.
private final class Rig: Sendable {
    private struct State {
        /// From now on the read before the write is the doubtful one.
        var isArmed = false
        var isReached = false
        /// The next create gets no answer.
        var dropsCreate = false
        /// The next write gets a 401.
        var refusesWrite = false
        /// The access token runs out as the next read before a write is answered.
        var expiresAtTheRead = false
        var now = completion
    }

    private static let id = LinearConnector.descriptor.id

    private let write: LinearWriteGuardTests.Write
    private let doubt: LinearWriteGuardTests.Doubt
    private let keychain = FakeKeychain()
    private let server = FakeConnectorServer()
    private let state = Mutex(State())
    private let linear: Mutex<LinearConnector?> = Mutex(nil)

    var writes: Int { server.requests.filter { $0.effect == .write }.count }
    var wasReached: Bool { state.withLock { $0.isReached } }

    private var environment: ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { self.state.withLock { $0.now } },
            network: ConnectorNetwork(
                keychain: keychain, admitted: [Self.id],
                makeTransport: { hosts in
                    Hooked(base: self.server.transport(to: hosts)) { await self.beforeAnswer($0) }
                }, openBrowser: { _ in false }))
    }

    init(_ write: LinearWriteGuardTests.Write, _ doubt: LinearWriteGuardTests.Doubt) throws {
        self.write = write
        self.doubt = doubt
        let environment = environment
        try environment.tokens.save(
            StoredTokens(
                access: "access-1", refresh: "refresh-1", expiresAt: completion.addingTimeInterval(100),
                account: LinearConnectorTests.account), for: Self.id)
        try environment.trialSettings.save(fields: [LinearConnector.clientIDField: "client-1"], for: Self.id)
        try environment.trialSettings.pick([.team: LinearConnectorTests.team], for: Self.id)
        linear.withLock { $0 = LinearConnector(environment: environment) }
        server.answers { [unowned self] in answer($0) }
        server.answersTeamReads { [unowned self] in teamAnswer($0) }
    }

    /// What has to have happened before the write under test.
    func prepare() async throws {
        switch write {
        case .create: break
        case .retryAtTheIssue, .retryAtTheTeam:
            state.withLock { $0.dropsCreate = true }
            #expect(await create() == .unknownOutcome)
        case .createAfterARefresh: state.withLock { $0.refusesWrite = true }
        case .createOnANewToken: state.withLock { $0.expiresAtTheRead = true }
        case .undo, .undoAfterARefresh, .undoOnANewToken:
            #expect(await create() == nil)
            if write == .undoAfterARefresh { state.withLock { $0.refusesWrite = true } }
            if write == .undoOnANewToken { state.withLock { $0.expiresAtTheRead = true } }
        }
        // With a new token the doubt starts once the first write was refused, or the token asked for.
        switch write {
        case .create, .retryAtTheIssue, .retryAtTheTeam, .undo: state.withLock { $0.isArmed = true }
        case .createAfterARefresh, .createOnANewToken, .undoAfterARefresh, .undoOnANewToken: break
        }
    }

    func act() async -> ConnectorError? {
        guard [.undo, .undoAfterARefresh, .undoOnANewToken].contains(write) else { return await create() }
        let linear = connector
        return await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
    }

    private var connector: LinearConnector { linear.withLock { $0! } }

    private func create() async -> ConnectorError? {
        let linear = connector
        return await connectorError { () throws(ConnectorError) in
            _ = try await linear.execute(
                LinearConnectorTests.draft(), context: ActionExecutionContext(actionID: "card-1"))
        }
    }

    // MARK: The server

    /// Whether this request is the read the doubt is about.
    private func isTheRead(_ request: ConnectorRequest) -> Bool {
        let body = FakeConnectorServer.body(request)
        return switch write {
        case .create, .retryAtTheTeam, .createAfterARefresh, .createOnANewToken: body.contains("query Team(")
        case .retryAtTheIssue: body.contains("query Issue(")
        case .undo, .undoAfterARefresh, .undoOnANewToken: body.contains("query IssueChanges(")
        }
    }

    private func isDoubtful(_ request: ConnectorRequest) -> Bool {
        isTheRead(request) && state.withLock { $0.isArmed }
    }

    /// What changes on this Mac while Linear is read.
    private func beforeAnswer(_ request: ConnectorRequest) async {
        if isTheRead(request) {
            state.withLock { state in
                guard state.expiresAtTheRead else { return }
                (state.expiresAtTheRead, state.now) = (false, completion.addingTimeInterval(200))
            }
        }
        guard isDoubtful(request) else { return }
        state.withLock { $0.isReached = true }
        switch doubt {
        case .unreadableLedger:
            keychain.state.withLock { $0.unreadable[CreatedLedger.service] = .max }
        case .anotherPick:
            try? environment.trialSettings.pick([.team: "team-work"], for: Self.id)
        case .anotherAccount:
            try? await connector.session.connect(StoredTokens(access: "b", account: "bob@example.com · proba"))
        case .none, .noTeam, .anotherTeam, .failedRead: break
        }
    }

    private func teamAnswer(_ request: ConnectorRequest) -> FakeConnectorServer.Reply {
        guard isDoubtful(request) else { return FakeConnectorServer.sameTeam(request) }
        return switch doubt {
        case .noTeam: .json(#"{"data":{"team":null}}"#)
        case .anotherTeam: .json(#"{"data":{"team":{"id":"team-work"}}}"#)
        case .failedRead: .status(500)
        default: FakeConnectorServer.sameTeam(request)
        }
    }

    /// An answer about an issue, with the doubt about its team in it.
    private func issueAnswer(_ fixture: String, to request: ConnectorRequest) -> FakeConnectorServer.Reply {
        guard isDoubtful(request) else { return LinearConnectorTests.answer(fixture, to: request) }
        var text = fixture
        // A fixture names the team, or leaves it for the request to fill.
        for named in [LinearConnectorTests.team, LinearConnectorTests.askedTeam] {
            let team = #""team":{"id":"\#(named)"},"#
            switch doubt {
            case .noTeam: text = text.replacingOccurrences(of: team, with: "")
            case .anotherTeam: text = text.replacingOccurrences(of: team, with: #""team":{"id":"team-work"},"#)
            default: break
            }
        }
        return doubt == .failedRead ? .status(500) : LinearConnectorTests.answer(text, to: request)
    }

    private func answer(_ request: ConnectorRequest) -> FakeConnectorServer.Reply {
        if request.url.path() == "/oauth/token" {
            if write == .createOnANewToken || write == .undoOnANewToken { state.withLock { $0.isArmed = true } }
            return .json(#"{"access_token":"access-2","token_type":"Bearer","expires_in":3600}"#)
        }
        let body = FakeConnectorServer.body(request)
        if request.effect == .write {
            let (isDropped, isRefused) = state.withLock { state -> (Bool, Bool) in
                let dropped = state.dropsCreate && body.contains("mutation IssueCreate")
                if dropped { state.dropsCreate = false }
                let refused = state.refusesWrite && (write == .createAfterARefresh || body.contains("IssueCancel"))
                if refused { (state.refusesWrite, state.isArmed) = (false, true) }
                return (dropped, refused)
            }
            if isDropped { return .dropped }
            if isRefused { return .status(401) }
            if body.contains("mutation IssueCancel") { return .json(#"{"data":{"issueUpdate":{"success":true}}}"#) }
            return LinearConnectorTests.answer(LinearConnectorTests.created, to: request)
        }
        if body.contains("query CanceledStates") {
            return .json(#"{"data":{"workflowStates":{"nodes":[{"id":"state-canceled","position":1}]}}}"#)
        }
        if body.contains("query IssueChanges(") { return issueAnswer(LinearConnectorTests.unchanged(), to: request) }
        // The question about an issue: there is none, unless the doubt is about the one that answers.
        guard write == .retryAtTheIssue, isDoubtful(request),
            doubt == .noTeam || doubt == .anotherTeam
                || doubt == .failedRead
        else { return .json(#"{"errors":[{"message":"Entity not found"}],"data":null}"#) }
        return issueAnswer(LinearConnectorTests.there, to: request)
    }
}

/// Runs `before` ahead of every answer, where a test changes what is on the Mac.
private struct Hooked: ConnectorTransport {
    let base: any ConnectorTransport
    let before: @Sendable (ConnectorRequest) async -> Void

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        await before(request)
        return try await base.send(request)
    }
}
