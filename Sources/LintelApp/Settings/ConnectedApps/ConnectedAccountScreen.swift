import LintelKit
import Observation

/// What one account's rows and windows draw, and what their buttons do, over `AccountModel`. One per app run, so a
/// window of a sign-in under way survives a redraw.
///
/// The model says where the account stands. This adds what only a screen knows: whether the user asked to connect or
/// to disconnect (nothing is done yet), which target is marked and what stood in the row before a window opened.
@Observable
final class ConnectedAccountScreen {
    /// The window over the pane.
    nonisolated enum Window: Equatable, Sendable {
        case consent
        case waiting
        case failed(AccountProblem)
        case choosing([AccountTarget], markedID: String?)
        case disconnect
    }

    /// The account's row; without a target Lintel writes nowhere.
    nonisolated enum Row: Equatable, Sendable {
        case notConnected
        case connected(ConnectedAccount, AccountTarget?)
        case expired(ConnectedAccount?)
    }

    let connectorID: ConnectorID
    let account: any AccountModel
    let copy: ConnectedAccountCopy

    private var asksConsent = false
    private var asksDisconnect = false
    private var isSigningIn = false
    /// The sign-in that `isSigningIn` is about; an older one that returns late changes nothing.
    @ObservationIgnored private var signIns = 0
    private var markedID: String?
    private var lastWasDisconnect = false
    /// Where the account stood before the last command opened a window.
    private var stateBefore = AccountState.notConnected

    init(connectorID: ConnectorID, account: any AccountModel, copy: ConnectedAccountCopy) {
        self.connectorID = connectorID
        self.account = account
        self.copy = copy
    }

    #if DEBUG
    /// The design gallery: the problem under the account is that of a disconnect.
    func showAsFailedDisconnect() { lastWasDisconnect = true }
    #endif

    // MARK: What is drawn

    var window: Window? {
        switch account.state {
        case .waitingForBrowser:
            return .waiting
        case .failed(let problem):
            return .failed(problem)
        case .choosingTarget(_, let targets, let selectedID):
            let marked = markedID.flatMap { id in targets.contains { $0.id == id } ? id : nil }
            return .choosing(targets, markedID: marked ?? selectedID)
        case .notConnected:
            return asksConsent ? .consent : nil
        case .expired:
            if asksDisconnect { return .disconnect }
            return asksConsent ? .consent : nil
        case .connected:
            return asksDisconnect ? .disconnect : nil
        case .connectedWithoutTarget:
            // Signed in and the list is on its way: the window stays, instead of closing and opening again.
            if isSigningIn { return .waiting }
            return asksDisconnect ? .disconnect : nil
        }
    }

    var row: Row {
        switch account.state {
        case .notConnected:
            return .notConnected
        case .connected(let account, let target):
            return .connected(account, target)
        case .connectedWithoutTarget(let account):
            return .connected(account, nil)
        case .expired(let account):
            return .expired(account)
        case .choosingTarget(let account, _, _):
            if case .connected(let before, let target) = stateBefore, before == account {
                return .connected(account, target)
            }
            return .connected(account, nil)
        case .waitingForBrowser, .failed:
            if case .expired(let account) = stateBefore { return .expired(account) }
            return .notConnected
        }
    }

    /// What did not work, under the account; the row of a connected one then offers to try again.
    var warning: String? {
        let disconnectFailed = account.problem != nil && triesDisconnectAgain
        switch row {
        case .notConnected:
            return nil
        case .connected:
            guard account.problem != nil else { return nil }
            return disconnectFailed ? ConnectedAccountWords.disconnectFailed : copy.targetsFailed
        case .expired:
            return disconnectFailed ? ConnectedAccountWords.disconnectFailed : ConnectedAccountWords.expired
        }
    }

    /// Whether "Try Again" under the account means the disconnect itself.
    var triesDisconnectAgain: Bool { lastWasDisconnect || account.problem == .notDisconnected }

    /// What did not work, in the window of the list: reading it again, or storing the pick.
    var listProblem: String? {
        guard account.problem != nil, case .choosingTarget(_, let targets, _) = account.state else { return nil }
        return targets.isEmpty ? copy.targetsFailed : ConnectedAccountWords.notSaved
    }

    var isBusy: Bool { account.isBusy }

    /// Whether "Connect" and "Sign In Again" can be pressed.
    var canSignIn: Bool { account.canConnect && !account.isBusy }

    // MARK: Buttons

    func perform(_ intent: ConnectSheetIntent) async {
        switch intent {
        case .cancel: close()
        case .openBrowser: await openBrowser()
        case .reopenBrowser: await account.reopenBrowser()
        case .tryAgain: await tryAgain()
        case .markTarget(let id): markedID = id
        case .chooseTarget: await chooseMarked()
        case .disconnect: await confirmDisconnect()
        default: break
        }
    }

    /// "Connect…": only opens the window that says what connecting means.
    func askToConnect() {
        guard canSignIn else { return }
        asksConsent = true
    }

    func signInAgain() async {
        await signIn(again: true)
    }

    /// The team button: the list is read and its window opens.
    func changeTarget() async {
        remember()
        lastWasDisconnect = false
        markedID = nil
        await account.changeTarget()
    }

    /// "Try Again" under the account.
    func retry() async {
        if triesDisconnectAgain {
            await disconnect()
        } else {
            await changeTarget()
        }
    }

    func askToDisconnect() {
        guard !account.isBusy else { return }
        asksDisconnect = true
    }

    /// "Cancel", "Later", "Close" and a window that is closed. A connected account stays connected.
    func close() {
        if asksDisconnect {
            asksDisconnect = false
            return
        }
        asksConsent = false
        isSigningIn = false
        markedID = nil
        account.cancel()
    }

    // MARK: Steps

    private func openBrowser() async {
        guard asksConsent else { return }
        asksConsent = false
        await signIn(again: false)
    }

    private func tryAgain() async {
        switch account.state {
        // The list of an account without a team, read again.
        case .choosingTarget: await changeTarget()
        case .failed: await signIn(again: false)
        default: return
        }
    }

    private func signIn(again: Bool) async {
        remember()
        lastWasDisconnect = false
        markedID = nil
        signIns += 1
        let mine = signIns
        isSigningIn = true
        if again {
            await account.reconnect()
        } else {
            await account.connect()
        }
        if mine == signIns { isSigningIn = false }
    }

    private func chooseMarked() async {
        guard case .choosing(_, let marked?) = window else { return }
        await account.chooseTarget(marked)
    }

    /// Only after `askToDisconnect()`: the window is the question.
    private func confirmDisconnect() async {
        guard asksDisconnect else { return }
        asksDisconnect = false
        await disconnect()
    }

    private func disconnect() async {
        lastWasDisconnect = true
        await account.disconnect()
    }

    private func remember() {
        switch account.state {
        case .waitingForBrowser, .failed, .choosingTarget: break
        default: stateBefore = account.state
        }
    }
}
