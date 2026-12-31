import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Linear's release switch, its client id and the trial's second lock, over a server in memory: nothing is ever sent.
/// Every account, team and issue here is invented.
@Suite struct LinearReleaseTests {
    private static let id = LinearConnector.descriptor.id
    private static let account = "ann@example.com · proba"
    private static let testTeam = "70e638b5-d97d-4102-a8ad-09e56b191b80"
    private static let team = "team-own"

    private let keychain = FakeKeychain()
    private let server = FakeConnectorServer { LinearConnectorTests.answer(LinearConnectorTests.created, to: $0) }
    private let opened = CountLatch()

    /// The environment of one build: what the trial flag and the release switch give.
    private func environment(trial: Bool, on: Bool, clientID: String = "lintel-client") -> ConnectorEnvironment {
        let server = server
        let opened = opened
        return ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { completion },
            network: .build(
                keychain: keychain, trial: trial, linear: LinearRelease(isOn: on, clientID: clientID),
                makeTransport: { server.transport(to: $0) },
                openBrowser: { _ in
                    opened.increment()
                    return false
                }))
    }

    /// A build whose Linear is reached although `TrialAdmission.live` is still empty: what a live trial will be.
    private func liveTrial() -> ConnectorEnvironment {
        let server = server
        return ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { completion },
            network: ConnectorNetwork(
                keychain: keychain, admitted: [Self.id], makeTransport: { server.transport(to: $0) },
                openBrowser: { _ in false }, confined: TrialConfinement.targets))
    }

    /// What a connected Linear has in the Keychain.
    private func connect(_ environment: ConnectorEnvironment, team: String?) throws -> LinearConnector {
        try environment.tokens.save(
            StoredTokens(access: "access-1", refresh: "refresh-1", account: Self.account), for: Self.id)
        try environment.trialSettings.save(fields: [LinearConnector.clientIDField: "typed-client"], for: Self.id)
        if let team { try environment.trialSettings.pick([.team: team], for: Self.id) }
        return LinearConnector(environment: environment)
    }

    private static func draft(_ team: String) -> ActionDraft {
        LinearConnectorTests.draft(team: team, account: nil)
    }

    private func made(_ id: String, team: String) -> CreatedItem {
        CreatedItem(
            id: id, account: Self.account, targets: [.team: team], details: [LinearConnector.issueDetail: "uuid"])
    }

    private func revert(_ linear: LinearConnector, _ id: String) async -> ConnectorError? {
        await connectorError { () throws(ConnectorError) in try await linear.revert(remoteID: id, kind: .task) }
    }

    // MARK: The switch

    /// The one test that goes when the release is switched on.
    @Test func theReleaseShipsSwitchedOffWithLintelsClientID() async throws {
        #expect(!LinearRelease.shipped.isOn)
        #expect(LinearRelease.shipped.clientID == "fbb6e354d81f56947bfccabd50488b5a")

        // What an ordinary build does with what it ships: it does not know Linear and sends it nothing.
        let shipped = LinearRelease.shipped
        let environment = environment(trial: false, on: shipped.isOn, clientID: shipped.clientID)
        let registry = ConnectorRegistry(environment: environment)
        #expect(registry.connectors.map { type(of: $0).descriptor.id.rawValue } == ["mail.draft", "calendar.mac"])
        let linear = try connect(environment, team: Self.team)
        #expect(!linear.canConnect)
        #expect(await failure(of: Self.draft(Self.team), in: linear) == .rejected(httpStatus: nil))
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.connect() }
        #expect(server.requests.isEmpty && opened.count == 0)
    }

    /// Switched off, an ordinary Lintel is as before: the app is not known, and even with everything a trial left in
    /// the Keychain nothing reaches it.
    @Test func switchedOffNothingKnowsLinearAndNothingReachesIt() async throws {
        let environment = environment(trial: false, on: false)
        let registry = ConnectorRegistry(environment: environment)
        #expect(registry.connectors.map { type(of: $0).descriptor.id.rawValue } == ["mail.draft", "calendar.mac"])
        let linear = try connect(environment, team: Self.team)
        try environment.ledger.record(made("TST-1", team: Self.team), for: Self.id)
        #expect(await failure(of: Self.draft(Self.team), in: linear) == .rejected(httpStatus: nil))
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.connect() }
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.trialTargets() }
        #expect(await revert(linear, "TST-1") != nil)
        #expect(!linear.canConnect)
        await linear.disconnect()
        #expect(server.requests.isEmpty && opened.count == 0)
    }

    @Test func releasedItIsAnOrdinaryAppBesideMailAndCalendar() async throws {
        let environment = environment(trial: false, on: true)
        let registry = ConnectorRegistry(environment: environment)
        #expect(
            registry.connectors.map { type(of: $0).descriptor.id.rawValue }
                == ["mail.draft", "calendar.mac", "linear"])
        // Google and Jira stay on trial, and the trial page does not come up.
        #expect(registry.trialApps.isEmpty)
        #expect(!environment.network.isAdmitted(GoogleConnector.descriptor.id))
        #expect(!environment.network.isAdmitted(JiraConnector.descriptor.id))
        let linear = try connect(environment, team: Self.team)
        #expect(linear.canConnect)
        #expect(try await linear.execute(Self.draft(Self.team)).remoteID == "TST-1")
        // The team, then the create.
        #expect(server.requests.count == 2)
    }

    /// Without the owner's client id "Connect" is off and nothing leaves, whatever a trial left behind.
    @Test func releasedWithoutAClientIDNothingLeaves() async throws {
        let environment = environment(trial: false, on: true, clientID: "")
        let linear = try connect(environment, team: Self.team)
        #expect(!linear.canConnect)
        #expect(!environment.network.isAdmitted(Self.id))
        #expect(await linear.status() == .notConnected)
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.connect() }
        #expect(await failure(of: Self.draft(Self.team), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty && opened.count == 0)
    }

    /// The refresh of a released build signs with Lintel's own id, never with the typed one, and with no secret.
    @Test func releasedItRefreshesWithLintelsOwnClientID() async throws {
        let environment = environment(trial: false, on: true)
        let linear = try connect(environment, team: Self.team)
        server.answers { request in
            if request.url.path() == "/oauth/token" {
                return .json(#"{"access_token":"access-2","token_type":"Bearer","expires_in":3600}"#)
            }
            return request.headers["Authorization"] == "Bearer access-2"
                ? LinearConnectorTests.answer(LinearConnectorTests.created, to: request) : .status(401)
        }
        _ = try await linear.execute(Self.draft(Self.team))
        let refresh = try #require(server.requests.first { $0.url.path() == "/oauth/token" })
        let body = FakeConnectorServer.body(refresh)
        #expect(body.contains("client_id=lintel-client") && !body.contains("typed-client"))
        #expect(!body.contains("client_secret"))
    }

    // MARK: The picked team, released

    @Test func releasedWithoutAPickedTeamTheCardAsksAndNothingLeaves() async throws {
        let linear = try connect(environment(trial: false, on: true), team: nil)
        let field = try #require(linear.fieldSpecs(for: .native(.task)).first { $0.id == .team })
        #expect(field.defaultValue == .empty && field.isRequired)
        #expect(field.hint.map { String(localized: $0) } == "Choose a team in Settings → Meetings.")
        #expect(await failure(of: Self.draft(Self.team), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// The pick changes while the card counts down, or another account connects: nothing is sent.
    @Test func releasedAChangedTeamOrAccountSendsNothing() async throws {
        let environment = environment(trial: false, on: true)
        let linear = try connect(environment, team: Self.team)
        let card = Self.draft(Self.team)
        try environment.trialSettings.pick([.team: "team-other"], for: Self.id)
        #expect(await failure(of: card, in: linear) == .rejected(httpStatus: nil))

        try environment.trialSettings.pick([.team: Self.team], for: Self.id)
        try environment.trialSettings.adopt(account: "bob@example.com · work", for: Self.id)
        #expect(await failure(of: card, in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test func releasedUndoTouchesOnlyWhatLintelMade() async throws {
        let linear = try connect(environment(trial: false, on: true), team: Self.team)
        #expect(await revert(linear, "TST-404") == .notFound)
        #expect(server.requests.isEmpty)
    }

    // MARK: The trial's second lock

    /// The lock hangs on the trial flag alone: not on the release switch, not on where the client id comes from.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func theTestTeamLockIsOnInEveryTrialBuildAndInNoOther(_ trial: Bool, _ on: Bool) throws {
        let environment = environment(trial: trial, on: on)
        #expect(environment.network.writesOnlyToTestTeam == trial)
        try environment.trialSettings.pick([.team: Self.team], for: Self.id)
        let other = try? environment.lock.permit(for: Self.id, [.team: Self.team])
        #expect((other == nil) == trial)
        try environment.trialSettings.pick([.team: Self.testTeam], for: Self.id)
        #expect(try environment.lock.permit(for: Self.id, [.team: Self.testTeam])[.team] == Self.testTeam)
    }

    @Test func theLockedTeamIsTheTestTeam() {
        #expect(TrialConfinement.targets == [Self.id: [.team: Self.testTeam]])
    }

    /// Picked and on the card: another team, none, the test team's id written with other letters.
    @Test(arguments: ["team-own", "", "70E638B5-D97D-4102-A8AD-09E56B191B80", "70e638b5-d97d-4102-a8ad-09e56b191b80 "])
    func theTrialRefusesAnyOtherTeamBeforeARequestIsBuilt(_ team: String) async throws {
        let linear = try connect(liveTrial(), team: team)
        #expect(await failure(of: Self.draft(team), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        // And nothing of it is written down as tried.
        #expect(linear.environment.ledger.items(for: Self.id).isEmpty)
    }

    @Test func theTrialRefusesACardOfTheTestTeamOnceAnotherIsPicked() async throws {
        let linear = try connect(liveTrial(), team: Self.testTeam)
        let card = Self.draft(Self.testTeam)
        try linear.environment.trialSettings.pick([.team: Self.team], for: Self.id)
        #expect(await failure(of: card, in: linear) == .rejected(httpStatus: nil))
        #expect(await failure(of: Self.draft(Self.team), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// Also when that other team is the picked one, as a connection from before the lock may have left it.
    @Test func theTrialUndoesNothingOfAnotherTeam() async throws {
        let linear = try connect(liveTrial(), team: Self.team)
        try linear.environment.ledger.record(made("WRK-7", team: Self.team), for: Self.id)
        #expect(await revert(linear, "WRK-7") == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        #expect(linear.environment.ledger.find("WRK-7", for: Self.id) != nil)
    }

    @Test func theTrialWritesToTheTestTeam() async throws {
        let linear = try connect(liveTrial(), team: Self.testTeam)
        #expect(try await linear.execute(Self.draft(Self.testTeam)).remoteID == "TST-1")
        #expect(server.requests.count == 2)
        #expect(server.bodies.allSatisfy { $0.contains(Self.testTeam) })
    }

    /// The second line: a permit from a lock that does not know the trial is stopped on the way out.
    @Test func theTrialsTransportRefusesAPermitForAnotherTeam() async throws {
        let environment = liveTrial()
        try environment.trialSettings.pick([.team: Self.team], for: Self.id)
        let permit = try TargetLock(settings: environment.trialSettings).permit(for: Self.id, [.team: Self.team])
        let request = ConnectorRequest(
            method: "POST", url: LinearAPI.graphql, body: Data("{}".utf8), effect: .write, permit: permit)
        let transport = environment.transport(for: LinearConnector.descriptor)
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await transport.send(request) }
        #expect(server.requests.isEmpty)
    }

    @Test func theTrialListsOnlyTheTestTeamAndShowsNoOtherOnACard() async throws {
        let linear = try connect(liveTrial(), team: Self.team)
        server.answers { _ in
            .json(
                #"{"data":{"teams":{"nodes":[{"id":"team-own","name":"Own","key":"OWN"},"#
                    + #"{"id":"70e638b5-d97d-4102-a8ad-09e56b191b80","name":"Lintel Test","key":"LTEST"}]}}}"#)
        }
        #expect(try await linear.trialTargets().map(\.title) == ["Lintel Test (LTEST)"])
        #expect(linear.pickedTeam == nil)
        let field = try #require(linear.fieldSpecs(for: .native(.task)).first { $0.id == .team })
        #expect(field.defaultValue == .empty)
        #expect(field.hint.map { String(localized: $0) } == "Choose a team in Settings → Trial connections.")
        let request = ActionChoiceRequest(connectorID: Self.id, kind: .task, field: .team, query: "")
        #expect(try await linear.choices(request).isEmpty)
    }

    /// An ordinary build has neither the lock nor its team: every team of the account may be picked.
    @Test func releasedEveryTeamIsListed() async throws {
        let linear = try connect(environment(trial: false, on: true), team: Self.team)
        server.answers { _ in
            .json(#"{"data":{"teams":{"nodes":[{"id":"a","name":"A","key":"A"},{"id":"b","name":"B","key":"B"}]}}}"#)
        }
        #expect(try await linear.trialTargets().map(\.id) == ["a", "b"])
    }

    @Test func anAccountIsItsAddressAndItsWorkspace() {
        let parts = LinearConnector.accountParts(Self.account)
        #expect(parts.email == "ann@example.com" && parts.workspace == "proba")
        #expect(LinearConnector.accountParts("ann@example.com").workspace.isEmpty)
    }
}
