#if DEBUG
import Foundation
import LintelKit
import Testing

@testable import LintelApp
@testable import LintelConnectors

/// The whole way to Google in a `--qa-google` run, through `ConnectorHub` and without a screen: what a new card may
/// be, the hold, the click, the result and Undo. Every name and address is invented.
@Suite struct GoogleWholeWayTests {
    private static let id = GoogleConnector.descriptor.id
    private static let mailDraft = MailDraftConnector.descriptor.id
    private static let calendarOnThisMac = CalendarOnThisMacConnector.descriptor.id

    private struct Run {
        let hub: ConnectorHub
        let google: GoogleDemoServer
        let root: URL
        let environment: ConnectorEnvironment
    }

    private func run(_ arguments: [String] = ["--qa-google"]) throws -> Run {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-google-\(UUID().uuidString)")
        let options = try #require(try QAOptions.parse(["Lintel", "--qa-data-root", root.path] + arguments))
        let hub = QAConnectorHub.make(dataRoot: root, google: options.google)
        let environment = try #require(hub.registry.environment)
        let transport = environment.transport(for: GoogleConnector.descriptor) as? LockedTransport
        return Run(
            hub: hub, google: try #require(transport?.base as? GoogleDemoServer), root: root,
            environment: environment)
    }

    private static func person(_ address: String = GoogleDemo.account) -> ActionValue {
        .people([ActionPerson(name: "Ola", address: address)])
    }

    private func mail(to address: String = GoogleDemo.account) -> ActionDraft {
        ActionDraft(
            kind: .mail, connectorID: Self.id, target: .native(.mail),
            values: [
                .init(id: .to, value: Self.person(address)), .init(id: .subject, value: .text("Ustalenia")),
                .init(id: .body, value: .longText("Cześć")),
            ])
    }

    /// The draft of a click on an event card: the calendar the card shows, and what the meeting gave.
    private func event(_ hub: ConnectorHub) async throws -> ActionDraft {
        let specs = await hub.fieldSpecs(kind: .event, connector: Self.id)
        let calendar = try #require(specs.first { $0.id == .calendar }?.defaultValue)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return ActionDraft(
            kind: .event, connectorID: Self.id, target: .native(.event),
            values: [
                .init(id: .title, value: .text("Przegląd wydania")),
                .init(id: .when, value: .timeRange(ActionTimeRange(start: start, end: start + 1800))),
                .init(id: .calendar, value: calendar),
            ])
    }

    private func offered(_ hub: ConnectorHub, _ kind: LintelKit.ActionKind) async -> [ConnectorID] {
        await hub.targets().filter { $0.content == .native(kind) }.map(\.connectorID)
    }

    @Test func oneClickSendsOneMail() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(await run.hub.status(of: Self.id).state == .connected)
        #expect(await run.hub.status(of: Self.id).account?.address == GoogleDemo.account)
        #expect(await run.hub.hold(for: mail(), automation: nil) == .seconds(10))
        guard case .done(let receipt) = await run.hub.execute(mail(), context: ActionExecutionContext()) else {
            Issue.record("not sent")
            return
        }
        #expect(receipt.remoteID == nil && receipt.link?.host() == "mail.google.com")
        #expect(run.google.state.withLock { $0.mails } == 1)
        // Another address than the account's own reaches nothing.
        let other = await run.hub.execute(mail(to: "bob@example.net"), context: ActionExecutionContext())
        #expect(other == .failed(.rejected))
        #expect(run.google.state.withLock { $0.mails } == 1)
    }

    @Test func oneClickAddsOneEventAndUndoDeletesIt() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        let draft = try await event(run.hub)
        guard case .done(let receipt) = await run.hub.execute(draft, context: ActionExecutionContext()) else {
            Issue.record("not added")
            return
        }
        let id = try #require(receipt.remoteID)
        #expect(receipt.link?.host() == "www.google.com")
        #expect(run.google.state.withLock { Array($0.events.keys) } == [id])
        try await run.hub.revert(kind: .event, connector: Self.id, remoteID: id)
        #expect(run.google.state.withLock { $0.events }.isEmpty)
    }

    @Test(arguments: [
        ("offline", ActionFailure.offline), ("401", ActionFailure.signInExpired),
        ("unknown", ActionFailure.unknownOutcome),
    ])
    func theRunShowsWhatGoesWrong(_ mode: String, _ failure: ActionFailure) async throws {
        let run = try run(["--qa-google-mode", mode])
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(await run.hub.execute(mail(), context: ActionExecutionContext()) == .failed(failure))
        let draft = try await event(run.hub)
        #expect(await run.hub.execute(draft, context: ActionExecutionContext()) == .failed(failure))
    }

    /// The lost answer again: the second try finds the event and makes no second one.
    @Test func afterALostAnswerTheSecondTryFindsTheEvent() async throws {
        let run = try run(["--qa-google-mode", "unknown"])
        defer { try? FileManager.default.removeItem(at: run.root) }
        let draft = try await event(run.hub)
        _ = await run.hub.execute(draft, context: ActionExecutionContext())
        guard case .done = await run.hub.execute(draft, context: ActionExecutionContext()) else {
            Issue.record("not found")
            return
        }
        #expect(run.google.state.withLock { $0.creations } == 1)
    }

    // MARK: Which app a new card goes to

    @Test func whileGoogleIsConnectedNewCardsGoThereAndNotToTheDrafts() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(await offered(run.hub, .mail) == [Self.id])
        #expect(await offered(run.hub, .event) == [Self.id])
    }

    /// Only the kind the account was allowed takes the place of its draft.
    @Test(arguments: [(GoogleAPI.gmailScope, true), (GoogleAPI.calendarScope, false)])
    func aDraftStaysForTheKindGoogleWasNotAllowed(_ scope: String, _ isMail: Bool) async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        var tokens = try run.environment.tokens.load(Self.id)
        tokens.scopes = [scope]
        try run.environment.tokens.save(tokens, for: Self.id)
        #expect(await offered(run.hub, .mail) == [isMail ? Self.id : Self.mailDraft])
        #expect(await offered(run.hub, .event) == [isMail ? Self.calendarOnThisMac : Self.id])
    }

    // MARK: The account a mail card sends from

    /// Without it a mail card only offers "Open as Draft".
    @Test func theConnectedAccountIsTheOneMailGoesFrom() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(await run.hub.preferredMailAccount()?.address == GoogleDemo.account)
        await run.hub.registry[Self.id]?.disconnect()
        #expect(await run.hub.preferredMailAccount() == nil)
    }

    @Test func anAccountThatMayNotSendMailIsNoMailAccount() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        var tokens = try run.environment.tokens.load(Self.id)
        tokens.scopes = [GoogleAPI.calendarScope]
        try run.environment.tokens.save(tokens, for: Self.id)
        #expect(await run.hub.preferredMailAccount() == nil)
    }

    /// The mail app of this Mac only opens drafts.
    @Test func withoutAnAccountThereIsNothingToSendFrom() async {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-google-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await QAConnectorHub.make(dataRoot: root).preferredMailAccount() == nil)
    }

    /// A card made before the connection keeps its app and works there.
    @Test func aCardOfADraftStillOpensWhileGoogleIsConnected() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(await run.hub.status(of: Self.mailDraft).state == .connected)
        let draft = ActionDraft(
            kind: .mail, connectorID: Self.mailDraft, target: .native(.mail),
            values: [.init(id: .to, value: Self.person("bob@example.net"))])
        guard case .done = await run.hub.execute(draft, context: ActionExecutionContext()) else {
            Issue.record("not opened")
            return
        }
        guard case .done = await run.hub.openDraft(mail()) else {
            Issue.record("a Google card can still be opened as a draft")
            return
        }
        #expect(run.google.state.withLock { $0.mails } == 0)
    }

    @Test func disconnectBringsTheDraftsBack() async throws {
        let run = try run()
        defer { try? FileManager.default.removeItem(at: run.root) }
        await run.hub.registry[Self.id]?.disconnect()
        #expect(await offered(run.hub, .mail) == [Self.mailDraft])
        #expect(await offered(run.hub, .event) == [Self.calendarOnThisMac])
    }

    // MARK: Arguments

    @Test func theArgumentsAreReadAndAnUnknownModeIsRefused() throws {
        func options(_ arguments: [String]) throws -> QAOptions? { try QAOptions.parse(["Lintel"] + arguments) }
        #expect(try options(["--qa"])?.google == nil)
        #expect(try options(["--qa-google"])?.google == .ok)
        #expect(try options(["--qa-google-mode", "401", "--qa-google"])?.google == .expired)
        #expect(throws: QAOptions.ParseError.self) { try options(["--qa-google-mode", "slow"]) }
    }

    @Test func theRealGoogleIsNeverAdmittedInARunWithThePretendOne() {
        let linear = LinearConnector.descriptor.id
        for argument in [["--qa-google"], ["--qa-google-mode", "ok"]] {
            #expect(ConnectorNetwork.admitted([Self.id, linear], arguments: ["Lintel"] + argument) == [linear])
        }
        let network = GoogleDemo.network(keychain: InMemoryKeychainClient(), mode: .ok)
        #expect(!network.mayConnect(Self.id))
        #expect(!network.isAdmitted(linear))
    }

    /// Without the argument a QA run has no trial app and no pretend connection.
    @Test func aQARunWithoutTheArgumentDoesNotKnowGoogle() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-google-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = QAConnectorHub.make(dataRoot: root)
        #expect(await hub.status(of: Self.id).state == .notConnected)
        #expect(await offered(hub, .mail) == [Self.mailDraft])
    }
}
#endif
