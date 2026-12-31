#if DEBUG
import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelApp
@testable import LintelConnectors

/// The Linear account as a screen gets it, over a Linear in memory and a browser of the test's own on `127.0.0.1`, on
/// a port the system picks. Nothing leaves the Mac, and every account and team here is invented.
@Suite(.timeLimit(.minutes(1))) struct LinearAccountModelTests {
    private static let id = LinearConnector.descriptor.id
    private static let ann = ConnectedAccount(address: "ann@example.com", place: "proba")
    private static let design = AccountTarget(id: "team-design", title: "Design (DES)")
    private static let sales = AccountTarget(id: "team-sales", title: "Sales (SAL)")

    private let server = AccountServer()
    private let browser = AccountBrowser()
    private let keychain = FaultyKeychain()

    private func environment() -> ConnectorEnvironment {
        let server = server
        let browser = browser
        return ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: ConnectorNetwork(
                keychain: keychain, admitted: [Self.id], makeTransport: { _ in server },
                openBrowser: { await browser.open($0) }, linear: .released(clientID: "lintel-client")))
    }

    private func make(port: UInt16? = nil) -> (LinearAccountModel, LinearConnector) {
        let linear = LinearConnector(environment: environment(), redirectPort: port)
        return (LinearAccountModel(linear: linear), linear)
    }

    private func stored(_ linear: LinearConnector) -> StoredTokens? {
        try? linear.environment.tokens.load(Self.id)
    }

    /// Connected as Ann, with the Design team picked.
    private func connected() async -> (LinearAccountModel, LinearConnector) {
        let (model, linear) = make()
        await model.connect()
        await model.chooseTarget(Self.design.id)
        return (model, linear)
    }

    /// A port that was free a moment ago.
    private func freePort() async throws -> UInt16 {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        listener.close()
        return listener.redirect.port
    }

    // MARK: Connecting

    @Test func withSeveralTeamsNoneIsMarkedAndNothingIsPickedUntilOneIsChosen() async {
        let (model, linear) = make()
        await model.load()
        #expect(model.state == .notConnected && model.canConnect)
        #expect(!model.writesOnlyToTestTarget)

        await model.connect()
        #expect(model.state == .choosingTarget(Self.ann, targets: [Self.design, Self.sales], selectedID: nil))
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)

        await model.chooseTarget("team-nobody-listed")
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)
        await model.chooseTarget(Self.sales.id)
        #expect(model.state == .connected(Self.ann, Self.sales))
        #expect(linear.environment.trialSettings.targets(for: Self.id) == [.team: Self.sales.id])
        #expect(!model.isBusy && model.problem == nil)
        #expect(server.creations == 0)
    }

    @Test func theOnlyTeamIsMarkedAndStillNeedsTheUsersYes() async {
        server.state.withLock { $0.teams = [Self.design] }
        let (model, linear) = make()
        await model.connect()
        #expect(model.state == .choosingTarget(Self.ann, targets: [Self.design], selectedID: Self.design.id))
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)
        // "Later" leaves the account connected and Lintel writing nowhere.
        model.cancel()
        #expect(model.state == .connectedWithoutTarget(Self.ann))
    }

    @Test func anAccountWithoutATeamHasAnEmptyListThatCanBeReadAgain() async {
        server.state.withLock { $0.teams = [] }
        let (model, _) = make()
        await model.connect()
        #expect(model.state == .choosingTarget(Self.ann, targets: [], selectedID: nil))
        await model.chooseTarget("")
        #expect(model.state == .choosingTarget(Self.ann, targets: [], selectedID: nil))

        server.state.withLock { $0.teams = [Self.design] }
        await model.changeTarget()
        #expect(model.state == .choosingTarget(Self.ann, targets: [Self.design], selectedID: Self.design.id))
    }

    @Test func changingTheTeamMarksThePickedOneAndCancelKeepsIt() async {
        let (model, linear) = await connected()
        await model.changeTarget()
        let both = [Self.design, Self.sales]
        #expect(model.state == .choosingTarget(Self.ann, targets: both, selectedID: Self.design.id))
        model.cancel()
        #expect(model.state == .connected(Self.ann, Self.design))
        #expect(linear.environment.trialSettings.targets(for: Self.id) == [.team: Self.design.id])
    }

    @Test func aTeamListThatCannotBeReadLeavesTheAccountConnected() async {
        server.state.withLock { $0.teamsOffline = true }
        let (model, _) = make()
        await model.connect()
        #expect(model.state == .connectedWithoutTarget(Self.ann))
        #expect(model.problem == .offline && !model.isBusy)

        server.state.withLock { $0.teamsOffline = false }
        await model.changeTarget()
        #expect(model.problem == nil)
        #expect(model.state == .choosingTarget(Self.ann, targets: [Self.design, Self.sales], selectedID: nil))
    }

    // MARK: Failed sign-ins

    @Test(arguments: ["declined", "offline", "forged"])
    func aSignInThatDoesNotWorkConnectsNothing(_ way: String) async {
        let expected: AccountProblem
        switch way {
        case "declined":
            browser.behaviour.withLock { $0 = .declines }
            expected = .refused
        case "offline":
            server.state.withLock { $0.isOffline = true }
            expected = .offline
        default:
            browser.behaviour.withLock { $0 = .forges }
            expected = .other
        }
        let (model, linear) = make()
        await model.connect()
        #expect(model.state == .failed(expected))
        #expect(stored(linear) == nil)
        model.cancel()
        #expect(model.state == .notConnected)
    }

    @Test func aPortAnotherProgramHoldsIsNamed() async throws {
        let holder = try await LoopbackRedirectListener.start(host: .address)
        defer { holder.close() }
        let (model, linear) = make(port: holder.redirect.port)
        await model.connect()
        #expect(model.state == .failed(.portInUse(holder.redirect.port)))
        #expect(browser.opened.count == 0 && server.requests == 0 && stored(linear) == nil)
    }

    /// A closed page and a time that ran out are one reason: nobody came back.
    @Test func theReasonsAreAClosedSet() {
        #expect(LinearAccountModel.problem(for: .timeout) == .closedOrTimedOut)
        #expect(LinearAccountModel.problem(for: .offline) == .offline)
        #expect(LinearAccountModel.problem(for: .notConnected) == .refused)
        #expect(LinearAccountModel.problem(for: .portInUse(47_821)) == .portInUse(47_821))
        for error: ConnectorError in [.rejected(httpStatus: 400), .unsupported, .serverError(httpStatus: 500)] {
            #expect(LinearAccountModel.problem(for: error) == .other)
        }
    }

    // MARK: A Keychain that does not take the sign-in

    /// Linear confirmed, so "Linear didn’t confirm" would be false: the Keychain is named.
    @Test(arguments: [false, true])
    func aSignInTheKeychainDoesNotTakeIsSaidAsThat(_ isTheAccountKept: Bool) async {
        let refusing = TokenRefusingKeychain(settingsToo: isTheAccountKept)
        let server = server
        let browser = browser
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: ConnectorNetwork(
                keychain: refusing, admitted: [Self.id], makeTransport: { _ in server },
                openBrowser: { await browser.open($0) }, linear: .released(clientID: "lintel-client")))
        let model = LinearAccountModel(linear: LinearConnector(environment: environment, redirectPort: nil))
        await model.connect()
        #expect(model.state == .failed(.notSaved(accountMayRemain: isTheAccountKept)))
        model.cancel()
        #expect(model.state == .notConnected)
    }

    /// The Keychain does not let the account go: the screen says that it is still connected and that it failed.
    @Test func aDisconnectTheKeychainRefusesIsSaid() async {
        let refusing = TokenRefusingKeychain(settingsToo: false, takesNoTokens: false)
        let server = server
        let browser = browser
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: ConnectorNetwork(
                keychain: refusing, admitted: [Self.id], makeTransport: { _ in server },
                openBrowser: { await browser.open($0) }, linear: .released(clientID: "lintel-client")))
        let model = LinearAccountModel(linear: LinearConnector(environment: environment, redirectPort: nil))
        await model.connect()
        await model.chooseTarget(Self.design.id)

        refusing.refusesTheSettings()
        await model.disconnect()
        #expect(model.state == .connected(Self.ann, Self.design))
        #expect(model.problem == .notDisconnected && !model.isBusy)
    }

    // MARK: Cancel

    @Test func cancelEndsTheSignInLetsThePortGoAndCanBeFollowedByAnother() async throws {
        browser.behaviour.withLock { $0 = .stays }
        let port = try await freePort()
        let (model, linear) = make(port: port)
        let first = Task { await model.connect() }
        await browser.opened.wait(atLeast: 1)
        #expect(model.state == .waitingForBrowser)

        model.cancel()
        #expect(model.state == .notConnected)
        await first.value
        // The port is free.
        let next = try await LoopbackRedirectListener.start(host: .address, port: port)
        next.close()
        // The browser comes back late: nobody is there, and nothing is asked or written.
        #expect(await AccountBrowser.visit(try #require(browser.page), answer: "code=c0de") == false)
        #expect(server.requests == 0 && stored(linear) == nil)
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)

        browser.behaviour.withLock { $0 = .returns }
        await model.connect()
        #expect(stored(linear)?.account == "ann@example.com · proba")
    }

    /// The browser is back and Linear is answering when the user cancels: what comes is not kept.
    @Test(arguments: ["grant_type=authorization_code", "query Viewer"])
    func cancelWhileLinearAnswersStoresNothing(_ marker: String) async {
        let (model, linear) = make()
        server.before(marker) { await model.cancel() }
        await model.connect()
        #expect(model.state == .notConnected)
        #expect(stored(linear) == nil)
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)
    }

    /// Over a server that refuses a cancelled task, as the real transport does: the keys Linear issued are revoked,
    /// whenever the "Cancel" came after them.
    @Test(arguments: ["grant_type=authorization_code", "query Viewer", "query Teams"])
    func cancelAsksLinearToRevokeWhatItIssued(_ marker: String) async {
        server.state.withLock { $0.refusesCancelled = true }
        let (model, linear) = make()
        server.before(marker) { await model.cancel() }
        await model.connect()
        await server.revocations.wait(atLeast: 1)
        #expect(server.revoked == ["refresh-1"])
        #expect(model.state == .notConnected && stored(linear) == nil)
    }

    /// The browser is back and the account stored: "Cancel" still leaves nothing, while the team list is read.
    @Test func cancelWhileTheTeamListIsReadDisconnects() async {
        let (model, linear) = make()
        server.before("query Teams") {
            await model.cancel()
        }
        await model.connect()
        #expect(model.state == .notConnected && !model.isBusy && model.problem == nil)
        #expect(stored(linear) == nil)
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)
        await model.load()
        #expect(model.state == .notConnected)
    }

    /// The same between the account and the list, where nothing is busy.
    @Test func cancelAsTheAccountIsSignedInDisconnects() async {
        let (_, linear) = make()
        let changed = Changed()
        let model = LinearAccountModel(linear: linear, connectionsChanged: { changed.run() })
        changed.action = { [weak model] in
            guard let model, case .connectedWithoutTarget = model.state else { return }
            #expect(!model.isBusy)
            model.cancel()
        }
        await model.connect()
        #expect(model.state == .notConnected)
        #expect(stored(linear) == nil)
    }

    /// Reading the list of an account that was connected before is not connecting: "Cancel" keeps it.
    @Test(arguments: [true, false])
    func cancelWhileAnotherTeamIsChosenDisconnectsNothing(_ hasATeam: Bool) async {
        let (model, linear) = await connected()
        if !hasATeam {
            try? linear.environment.trialSettings.pick([:], for: Self.id)
            await model.load()
        }
        let before = model.state
        server.before("query Teams") {
            await model.cancel()
        }
        await model.changeTarget()
        #expect(model.state == before && !model.isBusy)
        #expect(stored(linear)?.account == "ann@example.com · proba")
    }

    // MARK: "Cancel" and "Disconnect" where the Keychain refuses

    private func screen(_ model: LinearAccountModel) -> ConnectedAccountScreen {
        ConnectedAccountScreen(connectorID: Self.id, account: model, copy: .linear)
    }

    /// The keys are saved and the team list is read when the user cancels. Whatever the Keychain refuses then, Linear is
    /// asked to revoke them once, and what stays is said with the reason of a failed "Disconnect".
    @Test(arguments: FaultyKeychain.Fault.allCases)
    fileprivate func aCancelTheKeychainRefusesStillRevokes(_ fault: FaultyKeychain.Fault) async {
        let (model, linear) = make()
        let screen = screen(model)
        let keychain = keychain
        server.before("query Teams") {
            keychain.fails(fault)
            await screen.close()
        }
        await model.connect()
        await server.revocations.wait(atLeast: 1)
        #expect(server.revoked == ["refresh-1"])
        #expect(!model.isBusy)
        // Only the first read: the Keychain takes the rest, so nothing stays.
        guard fault != .firstRead else {
            #expect(model.state == .notConnected && screen.warning == nil && stored(linear) == nil)
            return
        }
        #expect(screen.row == .connected(Self.ann, nil))
        #expect(screen.warning == ConnectedAccountWords.disconnectFailed)
        #expect(screen.triesDisconnectAgain)

        keychain.fails(nil)
        await screen.retry()
        #expect(model.state == .notConnected && stored(linear) == nil && screen.warning == nil)
        #expect(server.revoked == ["refresh-1", "refresh-1"])
    }

    @Test(arguments: FaultyKeychain.Fault.allCases)
    fileprivate func aDisconnectTheKeychainRefusesStillRevokes(_ fault: FaultyKeychain.Fault) async {
        let (model, linear) = await connected()
        let screen = screen(model)
        keychain.fails(fault)
        screen.askToDisconnect()
        await screen.perform(.disconnect)
        #expect(server.revoked == ["refresh-1"])
        guard fault != .firstRead else {
            #expect(model.state == .notConnected && screen.warning == nil && stored(linear) == nil)
            return
        }
        #expect(screen.row.isConnected)
        #expect(screen.warning == ConnectedAccountWords.disconnectFailed)

        keychain.fails(nil)
        await screen.retry()
        #expect(model.state == .notConnected && stored(linear) == nil && screen.warning == nil)
        #expect(server.revoked == ["refresh-1", "refresh-1"])
    }

    /// "Connect" pressed while the cancelled sign-in is still being taken back gets neither its reason nor its state.
    @Test func aConnectStartedMeanwhileIsNotGivenTheReason() async {
        let (model, _) = make()
        let keychain = keychain
        let browser = browser
        let next = Mutex<Task<Void, Never>?>(nil)
        server.before("query Teams") {
            keychain.fails(.deletes)
            await model.cancel()
            browser.behaviour.withLock { $0 = .stays }
            let task = Task { @MainActor in await model.connect() }
            next.withLock { $0 = task }
            await waitForObserved("the next sign-in") { model.state == .waitingForBrowser }
        }
        await model.connect()
        await server.revocations.wait(atLeast: 1)
        await browser.opened.wait(atLeast: 2)
        #expect(model.state == .waitingForBrowser && model.problem == nil && !model.isBusy)
        model.cancel()
        await next.withLock { $0 }?.value
    }

    // MARK: Nothing is asked by looking

    /// Showing the card and coming back to the window read what is stored, also with an access token that ran out.
    @Test func showingTheAccountAsksLinearNothing() async throws {
        let environment = environment()
        try environment.tokens.save(
            StoredTokens(
                access: "old", refresh: "refresh-1", expiresAt: .distantPast, account: "ann@example.com · proba"),
            for: Self.id)
        try environment.trialSettings.pick([.team: Self.design.id], title: Self.design.title, for: Self.id)
        let model = LinearAccountModel(linear: LinearConnector(environment: environment))
        await model.load()
        await model.follow()
        #expect(model.state == .connected(Self.ann, Self.design))
        #expect(server.requests == 0)
    }

    @Test func connectWhileWaitingStartsNothing() async {
        browser.behaviour.withLock { $0 = .stays }
        let (model, _) = make()
        let first = Task { await model.connect() }
        await browser.opened.wait(atLeast: 1)
        await model.connect()
        await model.reconnect()
        #expect(browser.opened.count == 1 && model.state == .waitingForBrowser)
        model.cancel()
        await first.value
    }

    // MARK: Opening the browser again

    @Test func reopeningShowsTheSamePageOfTheSameSignInAndOneReturnConnects() async throws {
        browser.behaviour.withLock { $0 = .stays }
        let (model, linear) = make()
        let signIn = Task { await model.connect() }
        await browser.opened.wait(atLeast: 1)
        await model.reopenBrowser()
        #expect(browser.opened.count == 2)
        // The same address: so the same port, `state` and code challenge, and no second listener.
        #expect(Set(browser.pages).count == 1)
        #expect(await AccountBrowser.visit(try #require(browser.page), answer: "code=c0de"))
        await signIn.value
        #expect(stored(linear) != nil)

        // Back from the browser: there is nothing left to open.
        await model.reopenBrowser()
        #expect(browser.opened.count == 2)
    }

    @Test func nothingReopensAfterCancelNorWithoutASignIn() async {
        let (model, _) = make()
        await model.reopenBrowser()
        #expect(browser.opened.count == 0)

        browser.behaviour.withLock { $0 = .stays }
        let signIn = Task { await model.connect() }
        await browser.opened.wait(atLeast: 1)
        model.cancel()
        await model.reopenBrowser()
        #expect(browser.opened.count == 1)
        await signIn.value
        await model.reopenBrowser()
        #expect(browser.opened.count == 1)
    }

    /// The same at the page itself, which outlives a model's idea of it.
    @Test func aPageOfACancelledSignInOpensNothing() async {
        browser.behaviour.withLock { $0 = .stays }
        let (_, linear) = make()
        let page = SignInPage()
        let signIn = Task { _ = try? await linear.connect(again: page) }
        await browser.opened.wait(atLeast: 1)
        signIn.cancel()
        await page.reopen()
        #expect(browser.opened.count == 1)
        await signIn.value
    }

    // MARK: Disconnect and expiry

    @Test func disconnectDeletesTheSignInAndThePickAlsoOffline() async throws {
        let (model, linear) = await connected()
        let made = CreatedItem(id: "DES-1", account: "ann@example.com · proba", targets: [.team: Self.design.id])
        try linear.environment.ledger.record(made, for: Self.id)
        server.state.withLock { $0.isOffline = true }

        await model.disconnect()
        #expect(model.state == .notConnected && model.problem == nil && !model.isBusy)
        #expect(stored(linear) == nil)
        #expect(linear.environment.trialSettings.targets(for: Self.id).isEmpty)
        #expect(linear.environment.trialSettings.pickedTitle(for: Self.id) == nil)
        #expect(linear.environment.ledger.items(for: Self.id) == [made])
    }

    /// "Erase Data" of the meetings: the record of what was made goes, the connection stays.
    @Test func erasingTheMeetingsForgetsTheIssuesAndKeepsTheConnection() async throws {
        let (_, linear) = await connected()
        let hub = ConnectorHub(registry: ConnectorRegistry(environment: linear.environment))
        let ledger = linear.environment.ledger
        let made = CreatedItem(id: "DES-1", account: "ann@example.com · proba", targets: [.team: Self.design.id])
        try ledger.record(made, for: Self.id)
        try ledger.record(made, for: ConnectorID(rawValue: "another.app"))
        let asked = server.requests

        try await hub.eraseCreatedRecords()
        #expect(ledger.items(for: Self.id).isEmpty)
        #expect(ledger.items(for: ConnectorID(rawValue: "another.app")) == [made])
        #expect(stored(linear) != nil)
        #expect(linear.environment.trialSettings.targets(for: Self.id) == [.team: Self.design.id])
        #expect(server.requests == asked)
        // Nothing left is nothing to fail on.
        try await hub.eraseCreatedRecords()
    }

    @Test func disconnectWhileWaitingEndsTheSignIn() async {
        browser.behaviour.withLock { $0 = .stays }
        let (model, linear) = make()
        let signIn = Task { await model.connect() }
        await browser.opened.wait(atLeast: 1)
        await model.disconnect()
        await signIn.value
        #expect(model.state == .notConnected && stored(linear) == nil)
    }

    @Test func aSignInLinearNoLongerTakesIsSaidAndCanBeDoneAgain() async {
        let (model, linear) = await connected()
        server.state.withLock { $0.isExpired = true }
        await model.changeTarget()
        #expect(model.state == .expired(Self.ann))
        await model.load()
        #expect(model.state == .expired(Self.ann))

        server.state.withLock { $0.isExpired = false }
        await model.reconnect()
        // The same account: the team stays.
        #expect(model.state == .connected(Self.ann, Self.design))
        #expect(linear.environment.trialSettings.targets(for: Self.id) == [.team: Self.design.id])
    }

    /// The team changes while a card counts down: the card's team is refused and no issue is asked for.
    @Test func aTeamChangedDuringTheCountdownCreatesNothing() async {
        let (model, linear) = await connected()
        let card = ActionDraft(
            kind: .task, connectorID: Self.id, target: .native(.task),
            values: [
                .init(id: .team, value: .choice(ActionChoice(id: Self.design.id, title: Self.design.title))),
                .init(id: .title, value: .text("CSV export drops the last row")),
            ])
        await model.changeTarget()
        await model.chooseTarget(Self.sales.id)
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) {
            try await linear.execute(card, context: ActionExecutionContext())
        }
        #expect(server.creations == 0)
    }

    // MARK: Which builds have it

    @Test func onlyABuildWithLinearHasTheModel() {
        let without = ConnectorHub(registry: ConnectorRegistry(environment: environment(release: false)))
        #expect(LinearAccountModel.make(connectors: without) == nil)
        #expect(LinearAccountModel.make(connectors: NoConnectors()) == nil)
        let released = ConnectorHub(registry: ConnectorRegistry(environment: environment()))
        #expect(LinearAccountModel.make(connectors: released) != nil)
    }

    /// Switched off, the way through the hub is as before: no Linear to detect, to run or to ask.
    @Test func switchedOffTheHubHasNoLinearAndNothingLeaves() async throws {
        let environment = environment(release: false)
        try environment.tokens.save(StoredTokens(access: "a", account: "ann@example.com · proba"), for: Self.id)
        try environment.trialSettings.pick([.team: Self.design.id], for: Self.id)
        let hub = ConnectorHub(registry: ConnectorRegistry(environment: environment))
        #expect(hub.registry[Self.id] == nil)
        #expect(await hub.fieldSpecs(kind: .task, connector: Self.id).isEmpty)
        let draft = ActionDraft(kind: .task, connectorID: Self.id, target: .native(.task), values: [])
        #expect(await hub.execute(draft, context: ActionExecutionContext()) == .failed(.notConnected))
        #expect(!hub.writesOnlyToTestTeam)
        #expect(server.requests == 0)
    }

    /// An ordinary build as `ConnectorNetwork.live` makes it, with the release switched off or on.
    private func environment(release isOn: Bool) -> ConnectorEnvironment {
        let server = server
        return ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: .build(
                keychain: keychain, trial: false, linear: LinearRelease(isOn: isOn, clientID: "lintel-client"),
                makeTransport: { _ in server }, openBrowser: { _ in false }))
    }

    @Test(arguments: [true, false])
    func theModelSaysBeforeConnectingThatATrialWritesToTheTestTeamOnly(_ trial: Bool) {
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: .build(
                keychain: keychain, trial: trial, linear: .shipped, makeTransport: { _ in AccountServer() },
                openBrowser: { _ in false }))
        let model = LinearAccountModel(linear: LinearConnector(environment: environment))
        #expect(model.writesOnlyToTestTarget == trial)
    }
}

/// A Keychain in memory that refuses one kind of call, from when a test says so.
private nonisolated final class FaultyKeychain: KeychainClient {
    enum Fault: CaseIterable, Sendable {
        case reads, firstRead, writes, deletes
    }

    private let base = InMemoryKeychainClient()
    private let fault = Mutex<Fault?>(nil)

    func fails(_ next: Fault?) {
        fault.withLock { $0 = next }
    }

    private func check(_ kind: Fault) throws(KeychainError) {
        let refused = fault.withLock { fault -> Bool in
            if kind == .reads, fault == .firstRead {
                fault = nil
                return true
            }
            return fault == kind
        }
        if refused { throw .accessDenied }
    }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        try check(.reads)
        return try base.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(.writes)
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(.writes)
        try base.updateGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try check(.deletes)
        try base.deleteGenericPassword(service: service, account: account)
    }
}

extension ConnectedAccountScreen.Row {
    fileprivate var isConnected: Bool {
        if case .connected = self { true } else { false }
    }
}

/// A Keychain that takes no tokens; with `settingsToo`, after that nothing of the settings either. Without
/// `takesNoTokens` it takes everything until `refusesTheSettings()`.
private nonisolated final class TokenRefusingKeychain: KeychainClient {
    private let base = InMemoryKeychainClient()
    private let settingsToo: Bool
    private let takesNoTokens: Bool
    private let refused = Mutex(false)

    init(settingsToo: Bool, takesNoTokens: Bool = true) {
        self.settingsToo = settingsToo
        self.takesNoTokens = takesNoTokens
    }

    func refusesTheSettings() {
        refused.withLock { $0 = true }
    }

    private func check(_ service: String) throws(KeychainError) {
        if service == ConnectorTokenStore.service, takesNoTokens {
            refused.withLock { $0 = true }
            throw .interactionNotAllowed
        }
        if settingsToo || !takesNoTokens, service == TrialSettingsStore.service, refused.withLock({ $0 }) {
            throw .interactionNotAllowed
        }
    }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        try base.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.updateGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.deleteGenericPassword(service: service, account: account)
    }
}

/// What the model tells its owner of a changed connection.
private final class Changed {
    var action: () -> Void = {}
    func run() { action() }
}

/// Answers what the sign-in, the team list, a create and a revoke ask.
private final class AccountServer: ConnectorTransport {
    struct State {
        var teams = [
            AccountTarget(id: "team-design", title: "Design (DES)"),
            AccountTarget(id: "team-sales", title: "Sales (SAL)"),
        ]
        var isOffline = false
        var teamsOffline = false
        /// Linear takes neither the access token nor the refresh token.
        var isExpired = false
        var requests = 0
        var creations = 0
        var hook: (marker: String, run: @Sendable () async -> Void)?
        /// As `HTTPSession.send`: a cancelled task sends nothing and gets no answer.
        var refusesCancelled = false
        var revoked: [String] = []
    }

    let state = Mutex(State())
    /// Counts the revocations that arrived.
    let revocations = CountLatch()
    var revoked: [String] { state.withLock { $0.revoked } }
    var requests: Int { state.withLock { $0.requests } }
    var creations: Int { state.withLock { $0.creations } }

    /// Runs once, before the request that holds `marker` is answered.
    func before(_ marker: String, _ run: @escaping @Sendable () async -> Void) {
        state.withLock { $0.hook = (marker, run) }
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        if state.withLock({ $0.refusesCancelled }), Task.isCancelled { throw .timeout }
        let body = String(decoding: request.body ?? Data(), as: UTF8.self)
        let hook = state.withLock { state -> (@Sendable () async -> Void)? in
            state.requests += 1
            if body.contains("mutation IssueCreate") { state.creations += 1 }
            guard let hook = state.hook, body.replacingOccurrences(of: "+", with: " ").contains(hook.marker) else {
                return nil
            }
            state.hook = nil
            return hook.run
        }
        await hook?()
        let now = state.withLock { $0 }
        if now.refusesCancelled, Task.isCancelled { throw .timeout }
        if now.isOffline { throw .offline }
        if request.url.path() == "/oauth/token" {
            if now.isExpired, body.contains("grant_type=refresh_token") {
                return Self.json(["error": "invalid_grant"], status: 400)
            }
            return Self.json([
                "access_token": "access-1", "refresh_token": "refresh-1", "token_type": "Bearer", "expires_in": 86_399,
            ])
        }
        if request.url.path() == "/oauth/revoke" {
            state.withLock { $0.revoked.append(String(body.dropFirst("token=".count))) }
            revocations.increment()
            return Self.json([:])
        }
        if now.isExpired { return Self.json([:], status: 401) }
        if body.contains("query Viewer") {
            let viewer: [String: Any] = ["email": "ann@example.com", "organization": ["urlKey": "proba"]]
            return Self.json(["data": ["viewer": viewer]])
        }
        if body.contains("query Teams") {
            if now.teamsOffline { throw .offline }
            let nodes = now.teams.map { team in
                let parts = team.title.dropLast().components(separatedBy: " (")
                return ["id": team.id, "name": parts.first ?? "", "key": parts.last ?? ""]
            }
            return Self.json(["data": ["teams": ["nodes": nodes]]])
        }
        return Self.json([:], status: 500)
    }

    private static func json(_ object: [String: Any], status: Int = 200) -> ConnectorResponse {
        ConnectorResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}

/// The user's browser: it opens the sign-in page and, unless the test says otherwise, comes back with a code.
private final class AccountBrowser: Sendable {
    enum Behaviour: Sendable {
        case returns
        /// The consent is declined.
        case declines
        /// The page stays open: nothing comes back.
        case stays
        /// Comes back with a `state` of its own.
        case forges
    }

    let behaviour = Mutex(Behaviour.returns)
    let opened = CountLatch()
    private let seen = Mutex<[URL]>([])

    var pages: [URL] { seen.withLock { $0 } }
    var page: URL? { pages.first }

    func open(_ url: URL) async -> Bool {
        seen.withLock { $0.append(url) }
        opened.increment()
        switch behaviour.withLock({ $0 }) {
        case .returns: _ = await Self.visit(url, answer: "code=c0de")
        case .declines: _ = await Self.visit(url, answer: "error=access_denied")
        case .forges: _ = await Self.visit(url, answer: "code=c0de", state: "another")
        case .stays: break
        }
        return true
    }

    /// The way back of the sign-in `page` started. `false` when nothing answers there.
    static func visit(_ page: URL, answer: String, state: String? = nil) async -> Bool {
        let items = URLComponents(url: page, resolvingAgainstBaseURL: true)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard let redirect = query["redirect_uri"],
            let url = URL(string: "\(redirect)?\(answer)&state=\(state ?? query["state"] ?? "")")
        else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return (try? await session.data(from: url)) != nil
    }
}
#endif
