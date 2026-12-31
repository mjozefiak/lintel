import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// The read before a write is answered late, and meanwhile another card of the same session gets a new token. The write
/// does not leave on what the old answer said. Over a transport in memory; every account, team and issue is invented.
@Suite struct LinearStaleCheckTests {
    enum Write: CaseIterable, Sendable {
        case create, retry, undo
    }

    /// Whether the world changed while the answer was on its way: the issue moved, or the team is gone.
    @Test(arguments: Write.allCases, [false, true])
    func anotherCardsNewTokenHasTheCheckAskedAgain(_ write: Write, _ changes: Bool) async throws {
        let rig = StaleRig(write, changes: changes, lateAnswers: 1)
        try await rig.prepare()
        let before = rig.writes.count
        let error = await rig.act()

        #expect(rig.writes.count - before == (changes ? 0 : 1))
        #expect((error == nil) == !changes)
        // With the change nothing leaves; without it, the one write carries the new token.
        if !changes { #expect(rig.writes.last == "Bearer access-2") }
        #expect(rig.reads == 2, "asked, and asked once more")
    }

    /// A token that changes under the second question too: nothing is sent, and nothing is asked a third time.
    @Test(arguments: Write.allCases)
    func aTokenThatKeepsChangingSendsNothing(_ write: Write) async throws {
        let rig = StaleRig(write, changes: false, lateAnswers: 2)
        try await rig.prepare()
        let before = rig.writes.count

        #expect(await rig.act() == .timeout)
        #expect(rig.writes.count == before)
        #expect(rig.reads == 2)
    }
}

/// One Linear whose read before a write can be answered late, while card B asks something of its own.
private final class StaleRig: Sendable {
    private struct State {
        /// How many of the next checks are answered only after card B got a new token.
        var late = 0
        var reads = 0
        var isChanged = false
        var dropsCreate = false
        var minutes = 0
        var tokens = 1
    }

    private static let id = LinearConnector.descriptor.id

    private let write: LinearStaleCheckTests.Write
    private let changes: Bool
    private let lateAnswers: Int
    private let server = FakeConnectorServer()
    private let keychain = FakeKeychain()
    private let state = Mutex(State())
    private let held = Mutex<LinearConnector?>(nil)

    /// The tokens the writes were sent with.
    var writes: [String] {
        server.requests.filter { $0.effect == .write }.map { $0.headers["Authorization"] ?? "" }
    }

    /// The checks of the write under test.
    var reads: Int { state.withLock { $0.reads } }

    private var linear: LinearConnector { held.withLock { $0! } }

    init(_ write: LinearStaleCheckTests.Write, changes: Bool, lateAnswers: Int) {
        self.write = write
        self.changes = changes
        self.lateAnswers = lateAnswers
    }

    func prepare() async throws {
        let environment = ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { completion.addingTimeInterval(TimeInterval(self.state.withLock { $0.minutes } * 60)) },
            network: ConnectorNetwork(
                keychain: keychain, admitted: [Self.id],
                makeTransport: { hosts in
                    Late(base: self.server.transport(to: hosts)) { await self.beforeTheAnswerArrives($0) }
                }, openBrowser: { _ in false }))
        try environment.tokens.save(
            StoredTokens(
                access: "access-1", refresh: "refresh-1", expiresAt: completion.addingTimeInterval(100),
                account: LinearConnectorTests.account), for: Self.id)
        try environment.trialSettings.save(fields: [LinearConnector.clientIDField: "client-1"], for: Self.id)
        try environment.trialSettings.pick([.team: LinearConnectorTests.team], for: Self.id)
        held.withLock { $0 = LinearConnector(environment: environment) }
        server.answers { [unowned self] in answer($0) }
        server.answersTeamReads { [unowned self] in teamAnswer($0) }

        switch write {
        case .create: break
        case .retry:
            state.withLock { $0.dropsCreate = true }
            #expect(await create() == .unknownOutcome)
        case .undo: #expect(await create() == nil)
        }
        state.withLock { ($0.late, $0.reads) = (lateAnswers, 0) }
    }

    func act() async -> ConnectorError? {
        guard write == .undo else { return await create() }
        let linear = linear
        return await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
    }

    private func create() async -> ConnectorError? {
        let linear = linear
        return await connectorError { () throws(ConnectorError) in
            _ = try await linear.execute(
                LinearConnectorTests.draft(), context: ActionExecutionContext(actionID: "card-1"))
        }
    }

    private func isTheCheck(_ request: ConnectorRequest) -> Bool {
        FakeConnectorServer.body(request).contains(write == .undo ? "query IssueChanges(" : "query Team(")
    }

    /// The answer is already made. Before it gets to card A, the token runs out, card B asks for its teams and gets a
    /// new one, and then the world changes.
    private func beforeTheAnswerArrives(_ request: ConnectorRequest) async {
        guard isTheCheck(request) else { return }
        let isLate = state.withLock { state in
            state.reads += 1
            guard state.late > 0 else { return false }
            state.late -= 1
            state.minutes += 120
            return true
        }
        guard isLate else { return }
        _ = try? await linear.trialTargets()
        state.withLock { $0.isChanged = changes }
    }

    private func teamAnswer(_ request: ConnectorRequest) -> FakeConnectorServer.Reply {
        state.withLock { $0.isChanged } ? .json(#"{"data":{"team":null}}"#) : FakeConnectorServer.sameTeam(request)
    }

    private func answer(_ request: ConnectorRequest) -> FakeConnectorServer.Reply {
        if request.url.path() == "/oauth/token" {
            let number = state.withLock { state in
                state.tokens += 1
                return state.tokens
            }
            return .json(#"{"access_token":"access-\#(number)","token_type":"Bearer","expires_in":3600}"#)
        }
        let body = FakeConnectorServer.body(request)
        if request.effect == .write {
            let isDropped = state.withLock { state in
                defer { state.dropsCreate = false }
                return state.dropsCreate
            }
            if isDropped { return .dropped }
            if body.contains("mutation IssueCancel") { return .json(#"{"data":{"issueUpdate":{"success":true}}}"#) }
            return LinearConnectorTests.answer(LinearConnectorTests.created, to: request)
        }
        if body.contains("query CanceledStates") {
            return .json(#"{"data":{"workflowStates":{"nodes":[{"id":"state-canceled","position":1}]}}}"#)
        }
        if body.contains("query Teams") { return .json(#"{"data":{"teams":{"nodes":[]}}}"#) }
        if body.contains("query IssueChanges(") {
            var fixture = LinearConnectorTests.unchanged()
            if state.withLock({ $0.isChanged }) {
                // Moved to another team.
                for team in [LinearConnectorTests.team, LinearConnectorTests.askedTeam] {
                    fixture = fixture.replacingOccurrences(
                        of: #""team":{"id":"\#(team)"},"#, with: #""team":{"id":"team-work"},"#)
                }
            }
            return LinearConnectorTests.answer(fixture, to: request)
        }
        // The question about an issue: there is none.
        return .json(#"{"errors":[{"message":"Entity not found"}],"data":null}"#)
    }
}

/// Runs `late` after the server made its answer and before the caller gets it.
private struct Late: ConnectorTransport {
    let base: any ConnectorTransport
    let late: @Sendable (ConnectorRequest) async -> Void

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        let outcome: Result<ConnectorResponse, ConnectorError>
        do throws(ConnectorError) {
            outcome = .success(try await base.send(request))
        } catch {
            outcome = .failure(error)
        }
        await late(request)
        return try outcome.get()
    }
}
