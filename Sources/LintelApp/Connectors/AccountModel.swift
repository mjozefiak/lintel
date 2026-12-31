import Foundation

/// The account an app is connected with.
nonisolated struct ConnectedAccount: Equatable, Sendable {
    /// The user's address in the app.
    let address: String
    /// The workspace or site the account is in, as its own address names it.
    let place: String
}

/// The one place of the account that Lintel writes to (Linear: a team).
nonisolated struct AccountTarget: Identifiable, Equatable, Sendable {
    let id: String
    /// The app's own words, shown as they are.
    let title: String
}

/// Why something with the account did not work. A closed set; it carries no words of the app's.
nonisolated enum AccountProblem: Equatable, Sendable {
    /// No connection to the internet.
    case offline
    /// The consent was declined in the browser.
    case refused
    /// Nobody came back from the browser: its page was closed, or the time ran out.
    case closedOrTimedOut
    /// Another program holds the port the sign-in comes back to.
    case portInUse(UInt16)
    /// The app confirmed the sign-in and the Keychain did not take it. `accountMayRemain`: the account's name may
    /// still be written in the Keychain.
    case notSaved(accountMayRemain: Bool)
    /// The Keychain did not let go of the account: it is still connected, and "Disconnect" can be tried again.
    case notDisconnected
    case other
}

/// Where the account stands, as a screen draws it.
nonisolated enum AccountState: Equatable, Sendable {
    case notConnected
    /// The sign-in page is open. `cancel()` ends the sign-in.
    case waitingForBrowser
    /// The sign-in did not work and connected nothing. `cancel()` puts the row back.
    case failed(AccountProblem)
    /// The list of targets is open. `selectedID` is what starts marked: the picked one, or the only one; `nil` with
    /// several and none picked. An empty list is an account without any. Nothing is picked until `chooseTarget`.
    case choosingTarget(ConnectedAccount, targets: [AccountTarget], selectedID: String?)
    case connected(ConnectedAccount, AccountTarget)
    /// Connected, and Lintel writes nowhere until a target is picked.
    case connectedWithoutTarget(ConnectedAccount)
    /// The app no longer takes the sign-in. The account is the one to sign in again, when it is known.
    case expired(ConnectedAccount?)
}

/// What an account screen draws and what it asks for.
@MainActor
protocol AccountModel: AnyObject, Observable {
    var state: AccountState { get }
    /// Why the last list, pick or disconnect did not work; the state stays. A sign-in that did not work is the state
    /// `failed`.
    var problem: AccountProblem? { get }
    /// The list is being read, a pick stored or the account disconnected.
    var isBusy: Bool { get }
    /// Whether "Connect" and "Sign In Again" can do anything.
    var canConnect: Bool { get }
    /// A trial build: whatever is picked, writes go to the test target only. Known before anything is connected.
    var writesOnlyToTestTarget: Bool { get }

    /// Reads what is stored; asks the app nothing. A screen calls it when it appears.
    func load() async
    /// `load()`, and again after every change of a connection (a sign-in that expired at a card's click).
    func follow() async
    /// Opens the sign-in in the browser and, once through, the list of targets when none is picked.
    func connect() async
    /// `connect()`, for a sign-in that expired.
    func reconnect() async
    /// Opens the page of the sign-in under way once more. Only while the browser is waited for: it starts no second
    /// sign-in and gives no more time.
    func reopenBrowser() async
    /// Ends the sign-in under way, closes the list or the message of a failed sign-in. A sign-in under way is not
    /// kept, also once it got through and until its list is shown: what it stored is removed and the app is asked to
    /// revoke its keys. What the Keychain does not let go of stays connected, and `problem` says so.
    func cancel()
    /// Opens the list of targets of the connected account; with the list open, reads it again.
    func changeTarget() async
    /// Picks one target of the open list: from now on the only one Lintel writes to.
    func chooseTarget(_ id: String) async
    /// Deletes the sign-in and the picked target, also without a connection. What Lintel created stays written down.
    /// Where the Keychain refuses, the account stays connected and `problem` is set.
    func disconnect() async
}
