import Foundation
import LintelKit

/// The one switch of the trial: the apps that may reach their real servers. Empty until the owner's go-ahead for the
/// live trial; the lead names them here and nowhere else.
public enum TrialAdmission {
    public static let live: Set<ConnectorID> = []
}

/// The trial's second lock, in code (2026-12-28): a live write to Linear goes to the team "Lintel Test" (LTEST) and to
/// no other, whatever was picked. An ordinary build does not have it.
enum TrialConfinement {
    static let linearTeam = "70e638b5-d97d-4102-a8ad-09e56b191b80"
    static let targets: [ConnectorID: [TargetKey: String]] = [LinearConnector.descriptor.id: [.team: linearTeam]]
}

/// Where Linear's client id comes from.
enum LinearOffer: Sendable, Equatable {
    /// Typed on the "Trial connections" page (a trial build, the pretend Linear, tests).
    case typed
    /// Linear is released as an ordinary app, with Lintel's own registration. Empty: nobody can sign in.
    case released(clientID: String)
}

/// What a networked connector reaches the outside through: the Keychain, a transport for its own hosts and the
/// browser for its sign-in. An app that is not admitted gets a transport that refuses everything and no browser, so it
/// has no way out.
public struct ConnectorNetwork: Sendable {
    public let keychain: any KeychainClient
    private let admitted: Set<ConnectorID>
    private let makeTransport: @Sendable (HostAllowlist) -> any ConnectorTransport
    private let openBrowser: BrowserOpener
    private let signsIn: Bool
    let linear: LinearOffer
    /// The only values a write of an app may carry, whatever was picked: the trial's second lock.
    let confined: [ConnectorID: [TargetKey: String]]

    init(
        keychain: any KeychainClient, admitted: Set<ConnectorID>,
        makeTransport: @escaping @Sendable (HostAllowlist) -> any ConnectorTransport,
        openBrowser: @escaping BrowserOpener, signsIn: Bool = true, linear: LinearOffer = .typed,
        confined: [ConnectorID: [TargetKey: String]] = [:]
    ) {
        self.keychain = keychain
        self.admitted = admitted
        self.makeTransport = makeTransport
        self.openBrowser = openBrowser
        self.signsIn = signsIn
        self.linear = linear
        self.confined = confined
    }

    /// The app's own network.
    /// - Parameter trial: a trial build (`TrialConnectionsFlag`). It admits what `TrialAdmission` names and nothing
    ///   else, and its Linear writes to the test team only. An ordinary build admits a released Linear that has its
    ///   client id, and nothing else.
    public static func live(
        keychain: any KeychainClient, trial: Bool, linear release: LinearRelease = .shipped
    ) -> ConnectorNetwork {
        build(
            keychain: keychain, trial: trial, linear: release,
            makeTransport: { HTTPSConnectorTransport(hosts: $0) }, openBrowser: systemBrowser)
    }

    /// `live` with the way out given, so a test counts what would have left.
    static func build(
        keychain: any KeychainClient, trial: Bool, linear release: LinearRelease,
        makeTransport: @escaping @Sendable (HostAllowlist) -> any ConnectorTransport,
        openBrowser: @escaping BrowserOpener
    ) -> ConnectorNetwork {
        let released = !trial && release.isOn
        let admitted: Set<ConnectorID> =
            if trial {
                TrialAdmission.live
            } else if released, !release.clientID.isEmpty {
                [LinearConnector.descriptor.id]
            } else {
                []
            }
        return ConnectorNetwork(
            keychain: keychain, admitted: self.admitted(admitted, arguments: CommandLine.arguments),
            makeTransport: makeTransport, openBrowser: openBrowser,
            linear: released ? .released(clientID: release.clientID) : .typed,
            // Asked of the trial alone: the release switch and where the client id comes from change nothing here.
            confined: trial ? TrialConfinement.targets : [:])
    }

    /// Whether writes to Linear go to the test team only, whatever is picked: a trial build.
    public var writesOnlyToTestTeam: Bool { confined[LinearConnector.descriptor.id]?[.team] != nil }

    /// A run with a pretend app never meets the real one, whatever else it asks for (DEBUG only).
    static func admitted(_ admitted: Set<ConnectorID>, arguments: [String]) -> Set<ConnectorID> {
        var admitted = admitted
        #if DEBUG
        if arguments.contains(LinearDemo.argument) || arguments.contains("--qa-linear-mode") {
            admitted.remove(LinearConnector.descriptor.id)
        }
        if arguments.contains(GoogleDemo.argument) || arguments.contains(GoogleDemo.modeArgument) {
            admitted.remove(GoogleConnector.descriptor.id)
        }
        if arguments.contains(JiraDemo.argument) || arguments.contains(JiraDemo.modeArgument) {
            admitted.remove(JiraConnector.descriptor.id)
        }
        #endif
        return admitted
    }

    /// No app is admitted, whatever `TrialAdmission` says: QA runs and the design gallery.
    public static func offline(keychain: any KeychainClient) -> ConnectorNetwork {
        ConnectorNetwork(
            keychain: keychain, admitted: [], makeTransport: { _ in RefusingTransport() },
            openBrowser: { _ in false })
    }

    /// Of an environment without networked apps: nothing is stored and nothing goes out.
    public static let none = offline(keychain: NoKeychain())

    /// Whether the app may reach its server at all.
    public func isAdmitted(_ connector: ConnectorID) -> Bool { admitted.contains(connector) }

    /// Whether the user may sign in: "Connect" is off while not. A pretend server is reached and never signed in to.
    public func mayConnect(_ connector: ConnectorID) -> Bool { signsIn && isAdmitted(connector) }

    /// The transport of one app: its hosts only, writes only with a permit, and nothing while it is not admitted.
    /// - Parameter hosts: for an app whose host the user types (Jira's site): read again at every request.
    func transport(
        for descriptor: ConnectorDescriptor, hosts: (@Sendable () -> HostAllowlist)? = nil
    ) -> any ConnectorTransport {
        let base: any ConnectorTransport =
            if !isAdmitted(descriptor.id) {
                RefusingTransport()
            } else if let hosts {
                CurrentHostsTransport(hosts: hosts, make: makeTransport)
            } else {
                makeTransport(descriptor.hosts)
            }
        return LockedTransport(
            connector: descriptor.id,
            lock: TargetLock(settings: TrialSettingsStore(keychain: keychain), confined: confined), base: base)
    }

    func browser(for connector: ConnectorID) -> BrowserOpener {
        if mayConnect(connector) { return openBrowser }
        return { _ in false }
    }
}

/// A transport for the hosts as they are at each request.
private struct CurrentHostsTransport: ConnectorTransport {
    let hosts: @Sendable () -> HostAllowlist
    let make: @Sendable (HostAllowlist) -> any ConnectorTransport

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        try await make(hosts()).send(request)
    }
}

/// Sends nothing.
struct RefusingTransport: ConnectorTransport {
    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        throw .rejected(httpStatus: nil)
    }
}

/// Holds nothing and takes nothing.
private struct NoKeychain: KeychainClient {
    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data { throw .itemNotFound }
    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        throw .accessDenied
    }
    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {}
    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        throw .itemNotFound
    }
}
