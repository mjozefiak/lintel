import Foundation
import LintelKit
import Synchronization
import Testing

@testable import LintelApp
@testable import LintelConnectors

/// The "Trial connections" page and the switch that offers it. Nothing reaches a server: the app is a fake and no
/// network is admitted.
@MainActor
@Suite struct TrialConnectionsTests {
    private static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func file(_ path: String) throws -> String {
        try String(contentsOf: repositoryRoot.appending(path: path), encoding: .utf8)
    }

    // MARK: A release offers nothing of it

    @Test func theSwitchIsOffWithoutTheBundlesKey() {
        #expect(!TrialConnectionsFlag.isOn(info: [:], arguments: ["/Applications/Lintel.app"]))
        #expect(!TrialConnectionsFlag.isOn(info: [TrialConnectionsFlag.infoKey: "yes"], arguments: []))
        #expect(!TrialConnectionsFlag.isOn(info: [TrialConnectionsFlag.infoKey: false], arguments: []))
        #expect(TrialConnectionsFlag.isOn(info: [TrialConnectionsFlag.infoKey: true], arguments: []))
    }

    @Test func noReleaseInputTurnsItOn() throws {
        #expect(!(try Self.file("Resources/Info.plist")).contains(TrialConnectionsFlag.infoKey))
        for workflow in [".github/workflows/release.yml", ".github/workflows/ci.yml"] {
            let text = try Self.file(workflow)
            #expect(!text.contains("TRIAL_CONNECTIONS") && !text.contains(TrialConnectionsFlag.infoKey))
        }
        #expect(try Self.file("scripts/make-app.sh").contains("\"${TRIAL_CONNECTIONS:-}\" == 1"))
    }

    @Test(arguments: [false, true])
    func thePaneExistsOnlyWithAppsOnTrial(_ includesTrialApps: Bool) throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-trial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var environment = env.environment
        environment.connectors = QAConnectorHub.make(dataRoot: root, includesTrialApps: includesTrialApps)
        let coordinator = AppCoordinator(
            environment: environment, pluginTypes: [], registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] },
            launchAtLogin: NoLaunchAtLogin())
        let ids = coordinator.mainWindowPluginPanes().map(\.id)
        let offers = includesTrialApps && !ConnectorRegistry.trial.isEmpty
        #expect(ids == (offers ? [TrialConnectionsPane.paneID] : []))
    }

    // MARK: The page

    @Test func connectStoresWhatWasTypedAndDisconnectForgetsTheSecretAndTheTarget() async {
        let app = FakeTrialApp(environment: Self.offline())
        let (model, environment) = model(of: app)
        #expect(model.rows.first?.canConnect == false)
        await model.load()

        await model.perform(.connect(FakeTrialApp.id, fields: ["clientID": " public ", "token": "s3cret"]))
        #expect(app.state.withLock { $0.connects } == 1)
        #expect(environment.trialSettings.field("clientID", for: FakeTrialApp.id) == "public")
        #expect(environment.trialSettings.field("token", for: FakeTrialApp.id) == "s3cret")
        var row = model.rows.first
        #expect(row?.status == .connected(nil))
        #expect(row?.fields.map(\.value) == ["public", ""], "a secret is never read back")
        #expect(row?.targets.map(\.id) == ["a", "b"])
        #expect(row?.pickedID == nil, "nothing is picked for the user")

        await model.perform(.pick(FakeTrialApp.id, target: "b"))
        #expect(environment.trialSettings.targets(for: FakeTrialApp.id) == [.team: "team-b"])
        #expect(model.rows.first?.pickedID == "b")
        await model.perform(.pick(FakeTrialApp.id, target: nil))
        #expect(environment.trialSettings.targets(for: FakeTrialApp.id).isEmpty)

        await model.perform(.pick(FakeTrialApp.id, target: "a"))
        await model.perform(.disconnect(FakeTrialApp.id))
        row = model.rows.first
        #expect(row?.status == .notConnected)
        #expect(environment.trialSettings.field("token", for: FakeTrialApp.id) == nil)
        #expect(environment.trialSettings.field("clientID", for: FakeTrialApp.id) == "public")
        #expect(environment.trialSettings.targets(for: FakeTrialApp.id).isEmpty)
    }

    @Test func aFailedConnectSaysWhyWithoutWhatWasTyped() async {
        let app = FakeTrialApp(environment: Self.offline())
        app.state.withLock { $0.failure = .portInUse(47_821) }
        let (model, _) = model(of: app)
        await model.perform(.connect(FakeTrialApp.id, fields: ["token": "s3cret"]))
        let problem = model.rows.first?.problem
        #expect(problem?.contains("47821") == true)
        #expect(problem?.contains("s3cret") == false)
        #expect(model.rows.first?.isBusy == false)
    }

    /// There is no button that removes what a failed Connect left, so a secret typed for it is not kept.
    @Test func aFailedConnectKeepsNoNewSecret() async throws {
        let app = FakeTrialApp(environment: Self.offline())
        app.state.withLock { $0.failure = .offline }
        let (model, environment) = model(of: app)
        await model.perform(.connect(FakeTrialApp.id, fields: ["clientID": "public", "token": "s3cret"]))
        #expect(environment.trialSettings.field("token", for: FakeTrialApp.id) == nil)
        #expect(environment.trialSettings.field("clientID", for: FakeTrialApp.id) == "public")
        // One that was there before a failed try stays as it was.
        try environment.trialSettings.save(fields: ["token": "kept"], for: FakeTrialApp.id)
        await model.perform(.connect(FakeTrialApp.id, fields: ["token": "wrong"]))
        #expect(environment.trialSettings.field("token", for: FakeTrialApp.id) == "kept")
    }

    /// Showing the page and coming back to the window ask no app, with connected accounts and tokens that ran out.
    @Test func showingThePageSendsNothing() async throws {
        let sent = Sent()
        let apps = [LinearConnector.descriptor.id, GoogleConnector.descriptor.id, JiraConnector.descriptor.id]
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: ConnectorNetwork(
                keychain: InMemoryKeychainClient(), admitted: Set(apps), makeTransport: { _ in sent },
                openBrowser: { _ in false }))
        for id in apps {
            try environment.tokens.save(
                StoredTokens(access: "old", refresh: "refresh", expiresAt: .distantPast, account: "ann@example.com"),
                for: id)
            try environment.trialSettings.save(fields: ["clientID": "client"], for: id)
            try environment.trialSettings.pick([.team: "team-a"], title: "A", for: id)
        }
        let model = TrialConnectionsModel(
            apps: [
                LinearConnector(environment: environment), GoogleConnector(environment: environment),
                JiraConnector(environment: environment),
            ], environment: environment)
        await model.load()
        await model.load()
        #expect(sent.count == 0)
        #expect(model.rows.map(\.pickedTitle) == ["A", "A", "A"])
        #expect(model.rows.allSatisfy { $0.targets.isEmpty })
    }

    /// The list comes with the click that asks for it.
    @Test func theListIsReadOnAClick() async {
        let app = FakeTrialApp(environment: Self.offline())
        app.state.withLock { $0.connected = true }
        let (model, _) = model(of: app)
        await model.load()
        #expect(app.state.withLock { $0.lists } == 0 && model.rows.first?.targets == [])
        await model.perform(.listTargets(FakeTrialApp.id))
        #expect(app.state.withLock { $0.lists } == 1)
        #expect(model.rows.first?.targets.map(\.id) == ["a", "b"])
        await model.load()
        #expect(app.state.withLock { $0.lists } == 1)
        #expect(model.rows.first?.targets.map(\.id) == ["a", "b"])
    }

    private static func offline() -> ConnectorEnvironment {
        ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel")),
            network: .offline(keychain: InMemoryKeychainClient()))
    }

    private func model(of app: FakeTrialApp) -> (TrialConnectionsModel, ConnectorEnvironment) {
        (TrialConnectionsModel(apps: [app], environment: app.environment), app.environment)
    }
}

/// A transport that only counts.
private nonisolated final class Sent: ConnectorTransport {
    private let requests = Mutex(0)
    var count: Int { requests.withLock { $0 } }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        requests.withLock { $0 += 1 }
        throw .offline
    }
}

private nonisolated final class FakeTrialApp: TrialConnector {
    struct State {
        var connected = false
        var connects = 0
        var lists = 0
        var failure: ConnectorError?
    }

    static let id = ConnectorID(rawValue: "fake")
    static let descriptor = ConnectorDescriptor(
        id: id, group: .workTools, kinds: [LintelKit.ActionKind.task], layout: .native(.task), auth: .apiToken,
        hosts: .none,
        hold: .none, copy: ConnectorCopy(name: "Fake", help: nil, via: "Fake"))
    static let trialFields = [
        TrialField(id: "clientID", label: "Client ID", isSecret: false),
        TrialField(id: "token", label: "Token", isSecret: true),
    ]

    let state = Mutex(State())

    let environment: ConnectorEnvironment

    init(environment: ConnectorEnvironment) { self.environment = environment }

    func status() async -> ConnectionStatus { state.withLock { $0.connected } ? .connected(nil) : .notConnected }

    func connect() async throws(ConnectorError) -> ConnectionStatus {
        let failure = state.withLock {
            $0.connects += 1
            $0.connected = $0.failure == nil
            return $0.failure
        }
        if let failure { throw failure }
        return await status()
    }

    func disconnect() async { state.withLock { $0.connected = false } }

    func trialTargets() async throws(ConnectorError) -> [TrialTarget] {
        state.withLock { $0.lists += 1 }
        return [
            TrialTarget(id: "a", title: "A", values: [.team: "team-a"]),
            TrialTarget(id: "b", title: "B", values: [.team: "team-b"]),
        ]
    }

    func targets() async throws(ConnectorError) -> [ConnectorTarget] { [] }
    func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] { [] }
    func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt { throw .unsupported }
    func takeBack(
        _ item: CreatedItem, kind: LintelKit.ActionKind, permit: WritePermit
    ) async throws(ConnectorError) { throw .unsupported }
}
