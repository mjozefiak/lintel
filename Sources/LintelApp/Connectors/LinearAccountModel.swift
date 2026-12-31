import Foundation
import LintelConnectors
import LintelKit
import Observation

/// The Linear account behind `AccountModel`; its targets are teams. No view. Keep one for as long as the screen's owner
/// lives, so a sign-in that is under way survives a redraw.
///
/// A command that replaces what is under way (cancel, disconnect) raises `turn`, and whatever an older one brings back
/// is dropped. A sign-in that was cancelled and still got through, also while its team list is read, is disconnected
/// again: its tokens, account and pick are removed and Linear is asked to revoke the keys. What the Keychain does not
/// let go of stays, shown as connected with the reason of a failed "Disconnect".
@Observable
final class LinearAccountModel: AccountModel {
    private(set) var state = AccountState.notConnected
    private(set) var problem: AccountProblem?
    private(set) var isBusy = false

    @ObservationIgnored private let linear: LinearConnector
    @ObservationIgnored private let connectionsChanged: () async -> Void
    @ObservationIgnored private let changes: () -> AsyncStream<Void>
    /// What "Cancel" goes back to: the last state read from what is stored.
    @ObservationIgnored private var resting = AccountState.notConnected
    @ObservationIgnored private var signIn: Task<Void, Never>?
    /// A sign-in is under way, until its team list or its failure is on screen: "Cancel" then leaves nothing.
    @ObservationIgnored private var isConnecting = false
    /// The page of the sign-in under way.
    @ObservationIgnored private var page: SignInPage?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isDisconnecting = false

    init(
        linear: LinearConnector, connectionsChanged: @escaping () async -> Void = {},
        changes: @escaping () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
    ) {
        self.linear = linear
        self.connectionsChanged = connectionsChanged
        self.changes = changes
    }

    /// `nil` in a build without Linear: nothing of it is shown.
    static func make(connectors: any ActionConnectors) -> LinearAccountModel? {
        guard let hub = connectors as? ConnectorHub,
            let linear = hub.registry[LinearConnector.descriptor.id] as? LinearConnector
        else { return nil }
        return LinearAccountModel(
            linear: linear,
            connectionsChanged: {
                await hub.refreshConnections()
                // Another picked team is no change of a connection, and the cards show it.
                hub.announceChange()
            },
            changes: { hub.changes() })
    }

    var canConnect: Bool { linear.canConnect }

    var writesOnlyToTestTarget: Bool { linear.environment.network.writesOnlyToTestTeam }

    // MARK: Reading

    func load() async {
        let mine = turn
        let read = await stored()
        // A sign-in under way reads for itself, and what "Cancel" goes back to stays.
        guard mine == turn, !isBusy, !isConnecting else { return }
        resting = read
        switch state {
        case .waitingForBrowser, .failed:
            return
        case .choosingTarget(let account, _, _):
            // The list stays while its account does.
            if Self.account(of: read) != account { state = read }
        default:
            state = read
        }
    }

    func follow() async {
        let changes = changes()
        await load()
        for await _ in changes { await load() }
    }

    // MARK: Commands

    func connect() async {
        guard canConnect, !isBusy else { return }
        switch state {
        case .notConnected, .failed, .expired: break
        default: return
        }
        turn += 1
        let mine = turn
        let previous = signIn
        problem = nil
        state = .waitingForBrowser
        isConnecting = true
        let page = SignInPage()
        self.page = page
        let task = Task { await runSignIn(after: previous, again: page, turn: mine) }
        signIn = task
        await task.value
    }

    func reconnect() async { await connect() }

    func reopenBrowser() async {
        guard state == .waitingForBrowser else { return }
        await page?.reopen()
    }

    func cancel() {
        guard !isDisconnecting else { return }
        if isConnecting {
            turn += 1
            // The task takes back what got through (`runSignIn`).
            signIn?.cancel()
            page = nil
            isConnecting = false
            isBusy = false
            problem = nil
            if state != .waitingForBrowser { resting = .notConnected }
            state = resting
            return
        }
        switch state {
        case .failed, .choosingTarget:
            turn += 1
            problem = nil
            isBusy = false
            state = resting
        default:
            // A team list that is still being read.
            guard isBusy else { return }
            turn += 1
            isBusy = false
        }
    }

    func changeTarget() async {
        guard !isBusy, !isConnecting else { return }
        switch state {
        case .connected(let account, _), .connectedWithoutTarget(let account), .choosingTarget(let account, _, _):
            turn += 1
            problem = nil
            await offerTargets(account, turn: turn)
        default:
            return
        }
    }

    func chooseTarget(_ id: String) async {
        guard !isBusy, case .choosingTarget(let account, let teams, _) = state,
            let team = teams.first(where: { $0.id == id })
        else { return }
        turn += 1
        let mine = turn
        problem = nil
        let read = await stored()
        guard mine == turn else { return }
        // The list was read for this account: a pick is never stored for another one.
        guard Self.account(of: read) == account else {
            resting = read
            state = read
            return
        }
        do {
            try linear.environment.trialSettings.pick(
                [.team: team.id], title: team.title, for: LinearConnector.descriptor.id)
        } catch {
            ConnectorLog.failed(LinearConnector.descriptor, error.connectorError)
            problem = .other
            return
        }
        resting = .connected(account, team)
        state = resting
        await connectionsChanged()
    }

    func disconnect() async {
        guard !isDisconnecting else { return }
        isDisconnecting = true
        turn += 1
        signIn?.cancel()
        isConnecting = false
        problem = nil
        isBusy = true
        // The sign-in under way ends first, so it cannot connect again afterwards.
        await signIn?.value
        await linear.disconnect()
        let read = await stored()
        resting = read
        state = read
        // The Keychain did not let go of it.
        problem = read == .notConnected ? nil : .notDisconnected
        isBusy = false
        isDisconnecting = false
        await connectionsChanged()
    }

    // MARK: Steps

    private func runSignIn(after previous: Task<Void, Never>?, again page: SignInPage, turn mine: Int) async {
        // The one before lets go of the port, and of anything it stored, first.
        await previous?.value
        guard mine == turn, !Task.isCancelled else { return }
        do {
            _ = try await linear.connect(again: page)
        } catch {
            guard mine == turn, !Task.isCancelled else { return }
            ConnectorLog.failed(LinearConnector.descriptor, error)
            isConnecting = false
            state = .failed(Self.problem(for: error))
            return
        }
        await showSignedIn(turn: mine)
        // Cancelled and through all the same: taken back, at whatever step the "Cancel" came.
        guard Task.isCancelled else { return }
        await linear.disconnect()
        await load()
        // What the Keychain kept is said. A "Connect" started meanwhile is not given the reason.
        let isKept = await stored() != .notConnected
        if isKept, !isConnecting { problem = .notDisconnected }
        await connectionsChanged()
    }

    /// The account that just signed in and, without a team, the list of teams.
    private func showSignedIn(turn mine: Int) async {
        guard mine == turn, !Task.isCancelled else { return }
        let read = await stored()
        guard mine == turn, !Task.isCancelled else { return }
        state = read
        guard case .connectedWithoutTarget(let account) = read else {
            isConnecting = false
            resting = read
            await connectionsChanged()
            return
        }
        await connectionsChanged()
        guard mine == turn, case .connectedWithoutTarget = state else { return }
        await offerTargets(account, turn: mine)
    }

    private func offerTargets(_ account: ConnectedAccount, turn mine: Int) async {
        isBusy = true
        var teams: [AccountTarget] = []
        var failure: ConnectorError?
        do {
            teams = try await linear.trialTargets().map { AccountTarget(id: $0.id, title: $0.title) }
        } catch {
            failure = error
        }
        guard mine == turn else { return }
        isBusy = false
        if isConnecting {
            // The list, or why there is none, is on screen: from here "Cancel" leaves the account connected.
            isConnecting = false
            resting = .connectedWithoutTarget(account)
        }
        if let failure {
            ConnectorLog.failed(LinearConnector.descriptor, failure)
            if failure == .signInExpired {
                resting = .expired(account)
                state = resting
                await connectionsChanged()
            } else {
                problem = Self.problem(for: failure)
            }
            return
        }
        let picked = linear.pickedTeam?.id
        let marked = teams.contains { $0.id == picked } ? picked : teams.count == 1 ? teams.first?.id : nil
        state = .choosingTarget(account, targets: teams, selectedID: marked)
    }

    private func stored() async -> AccountState {
        switch await linear.status() {
        case .connected(let connected):
            guard let name = connected?.address else { return .notConnected }
            let account = Self.account(name)
            guard let team = linear.pickedTeam else { return .connectedWithoutTarget(account) }
            return .connected(account, AccountTarget(id: team.id, title: team.title))
        case .expired:
            let held = try? linear.environment.tokens.load(LinearConnector.descriptor.id)
            return .expired(held?.account.map(Self.account))
        case .notConnected, .needsUpdate:
            return .notConnected
        }
    }

    private static func account(_ name: String) -> ConnectedAccount {
        let parts = LinearConnector.accountParts(name)
        return ConnectedAccount(address: parts.email, place: parts.workspace)
    }

    private static func account(of state: AccountState) -> ConnectedAccount? {
        switch state {
        case .connected(let account, _), .connectedWithoutTarget(let account): account
        case .choosingTarget(let account, _, _): account
        default: nil
        }
    }

    static func problem(for error: ConnectorError) -> AccountProblem {
        switch error {
        case .offline: .offline
        case .notConnected: .refused
        case .timeout: .closedOrTimedOut
        case .portInUse(let port): .portInUse(port)
        case .signInNotSaved(let accountMayRemain): .notSaved(accountMayRemain: accountMayRemain)
        default: .other
        }
    }
}
