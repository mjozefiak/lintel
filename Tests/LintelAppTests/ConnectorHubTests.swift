import AppKit
import Foundation
import LintelConnectors
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelApp

private let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// `ConnectorHub`: what plugins get behind `PluginContext.connectors`.
@Suite struct ConnectorHubTests {
    /// Remembers the drafts it is given; what it answers is up to the test.
    nonisolated final class Record: Sendable {
        struct State {
            var drafts: [ActionDraft] = []
            var status = ConnectionStatus.connected(nil)
            var statusAfterExecute: ConnectionStatus?
            var failure: ConnectorError?
            /// What each `execute` got as its context: the permission, and the answer of a checkpoint.
            var mayEnable: [Bool] = []
            var stored: [Bool] = []
            var actionIDs: [String?] = []
            var removed: [String] = []
            var isRefused = false
        }
        let state = Mutex(State())
        var drafts: [ActionDraft] { state.withLock { $0.drafts } }
    }

    nonisolated struct Spy<Real: Connector>: Connector {
        static var descriptor: ConnectorDescriptor { Real.descriptor }
        let record: Record

        init(record: Record) { self.record = record }
        init(environment: ConnectorEnvironment) { record = Record() }
        func status() async -> ConnectionStatus { record.state.withLock { $0.status } }
        func needsSystemSettings() async -> Bool { record.state.withLock { $0.isRefused } }
        func connect() async throws(ConnectorError) -> ConnectionStatus { await status() }
        func disconnect() async {}
        func targets() async throws(ConnectorError) -> [ConnectorTarget] {
            Self.descriptor.kinds.map { .native($0) }
        }
        func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] { [] }
        /// The field and the query it was asked for, then what was already picked.
        func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] {
            if let failure = record.state.withLock({ $0.failure }) { throw failure }
            return [ActionChoice(id: request.field.rawValue, title: request.query)] + request.picked.values
        }
        func execute(
            _ draft: ActionDraft, context: ActionExecutionContext
        ) async throws(ConnectorError) -> ConnectorReceipt {
            let stored = await context.reached(.enabledInZapier)
            record.state.withLock { state in
                state.mayEnable.append(context.mayEnable)
                state.actionIDs.append(context.actionID)
                state.stored.append(stored)
            }
            let failure = record.state.withLock { state in
                state.drafts.append(draft)
                state.status = state.statusAfterExecute ?? state.status
                return state.failure
            }
            if let failure { throw failure }
            return ActionReceipt(remoteID: Self.descriptor.id.rawValue, completedAt: .distantPast)
        }
        func revert(remoteID: String, kind: LintelKit.ActionKind) async throws(ConnectorError) {
            if let failure = record.state.withLock({ $0.failure }) { throw failure }
            record.state.withLock { $0.removed.append(remoteID) }
        }
    }

    private static let mailID = ConnectorID(rawValue: "mail.draft")
    private static let calendarID = ConnectorID(rawValue: "calendar.mac")
    private let mail = Record()
    private let calendar = Record()

    private var hub: ConnectorHub {
        ConnectorHub(
            registry: ConnectorRegistry([
                Spy<MailDraftConnector>(record: mail), Spy<CalendarOnThisMacConnector>(record: calendar),
            ]))
    }

    private func draft(_ kind: LintelKit.ActionKind, _ connector: ConnectorID) -> ActionDraft {
        ActionDraft(
            kind: kind, connectorID: connector, target: .native(kind),
            values: [
                .init(id: .to, value: .people([ActionPerson(name: "Ingrid", address: "i@x.example", speakerID: "S7")]))
            ])
    }

    // MARK: Routing

    @Test func aDraftGoesToTheConnectorItNames() async {
        let event = draft(.event, Self.calendarID)
        #expect(
            await hub.execute(event) == .done(ActionReceipt(remoteID: "calendar.mac", completedAt: .distantPast)))
        #expect(calendar.drafts == [event])
        #expect(mail.drafts.isEmpty)
    }

    @Test func anUnknownAppOrAnotherKindReachesNoConnector() async {
        #expect(
            await hub.execute(draft(.task, ConnectorID(rawValue: "jira"))) == .failed(.notConnected))
        #expect(await hub.execute(draft(.mail, Self.calendarID)) == .failed(.unsupported))
        #expect(await hub.execute(draft(.event, Self.mailID)) == .failed(.unsupported))
        #expect(mail.drafts.isEmpty && calendar.drafts.isEmpty)
    }

    /// "Open as Draft" of an email for Google, and the invitation of an event, both go to the mail app.
    @Test func openingADraftAlwaysGoesToTheMailApp() async {
        let drafts = [draft(.mail, ConnectorID(rawValue: "google")), draft(.event, Self.calendarID)]
        for draft in drafts {
            #expect(
                await hub.openDraft(draft) == .done(ActionReceipt(remoteID: "mail.draft", completedAt: .distantPast)))
        }
        #expect(mail.drafts == drafts)
        #expect(calendar.drafts.isEmpty)
    }

    /// An app that cannot invite gets the event; the invitation then opens as an email draft. Only for an event that
    /// was added and has a guest with an address, and a draft that does not open leaves the answer as it was.
    @Test func anEventWithGuestsIsFollowedByAnInvitationDraft() async {
        func event(_ guest: ActionPerson) -> ActionDraft {
            ActionDraft(
                kind: .event, connectorID: Self.calendarID, target: .native(.event),
                values: [.init(id: .guests, value: .people([guest]))])
        }
        let invited = event(ActionPerson(name: "Ingrid", address: "ingrid@example.com"))
        let added = ActionExecution.done(ActionReceipt(remoteID: "calendar.mac", completedAt: .distantPast))
        #expect(await hub.execute(event(ActionPerson(name: "Ingrid"))) == added)
        #expect(mail.drafts.isEmpty, "nobody to draft it to: the event alone")
        #expect(await hub.execute(invited) == added)
        #expect(mail.drafts == [invited])

        mail.state.withLock { $0.failure = .unsupported }
        let undrafted = ActionExecution.done(
            ActionReceipt(remoteID: "calendar.mac", completedAt: .distantPast, invitationMissing: true))
        #expect(await hub.execute(invited) == undrafted, "the event exists: a retry would add it twice")
        #expect(mail.drafts.count == 2)

        _ = await hub.execute(draft(.event, Self.calendarID))
        calendar.state.withLock { $0.failure = .forbidden }
        #expect(await hub.execute(invited) == .failed(.forbidden))
        #expect(mail.drafts.count == 2, "no draft without an event, and none without guests")
    }

    @Test func aRemovalGoesToTheAppThatMadeIt() async throws {
        try await hub.revert(kind: .event, connector: Self.calendarID, remoteID: "r-1")
        #expect(calendar.state.withLock { $0.removed } == ["r-1"] && mail.state.withLock { $0.removed }.isEmpty)
        await #expect(throws: ActionFailure.notConnected) {
            try await hub.revert(kind: .task, connector: ConnectorID(rawValue: "jira"), remoteID: "r")
        }
        await #expect(throws: ActionFailure.unsupported) {
            try await hub.revert(kind: .mail, connector: Self.calendarID, remoteID: "r")
        }
        calendar.state.withLock { $0.failure = .offline }
        await #expect(throws: ActionFailure.offline) {
            try await hub.revert(kind: .event, connector: Self.calendarID, remoteID: "r-2")
        }
        #expect(calendar.state.withLock { $0.removed } == ["r-1"])
    }

    @Test func theStatusSaysARefusalAndTheAppsLink() async {
        calendar.state.withLock { $0.status = .notConnected }
        var status = await hub.status(of: Self.calendarID)
        #expect(!status.needsSystemSettings && status.appURL == URL(string: "ical://"))
        calendar.state.withLock { $0.isRefused = true }
        status = await hub.status(of: Self.calendarID)
        #expect(status.state == .notConnected && status.needsSystemSettings)
        #expect(await hub.status(of: Self.mailID).appURL == nil)
    }

    /// A draft made for one account reaches no app that is connected with another.
    @Test func aDraftOfAnotherAccountReachesNoApp() async {
        func account(_ address: String) -> ActionAccount {
            ActionAccount(id: address, connectorID: Self.calendarID, appName: "Calendar", address: address)
        }
        var event = draft(.event, Self.calendarID)
        event.account = account("a@x.example")
        for current in [account("b@x.example"), nil] {
            calendar.state.withLock { $0.status = .connected(current) }
            #expect(await hub.execute(event) == .failed(.notConnected))
        }
        #expect(calendar.drafts.isEmpty)
        calendar.state.withLock { $0.status = .connected(account("a@x.example")) }
        var borrowed = event
        borrowed.account?.connectorID = Self.mailID
        #expect(await hub.execute(borrowed) == .failed(.notConnected))
        #expect(calendar.drafts.isEmpty)
        _ = await hub.execute(event)
        #expect(calendar.drafts == [event])
    }

    @Test func aThingThatChangedSinceIsSaidApartFromAFailure() async {
        func remove() async -> ActionRemoval {
            await hub.removeUnlessChanged(kind: .event, connector: Self.calendarID, remoteID: "r-1", account: nil)
        }
        #expect(await remove() == .removed)
        calendar.state.withLock { $0.failure = .changedSince }
        #expect(await remove() == .changedSince)
        calendar.state.withLock { $0.failure = .offline }
        #expect(await remove() == .failed(.offline))
        #expect(calendar.state.withLock { $0.removed } == ["r-1"])
    }

    /// What was made with an account is removed only while that account is the one connected.
    @Test func aRemovalIsHeldToTheAccountThatMadeIt() async throws {
        func remove(_ account: String?) async throws(ActionFailure) {
            try await hub.revert(kind: .event, connector: Self.calendarID, remoteID: "r-1", account: account)
        }
        let other = ActionAccount(id: "2", connectorID: Self.calendarID, appName: "Calendar", address: "b@x.example")
        for status in [ConnectionStatus.connected(nil), .connected(other), .notConnected, .needsUpdate] {
            calendar.state.withLock { $0.status = status }
            await #expect(throws: ActionFailure.notConnected) { try await remove("a@x.example") }
        }
        calendar.state.withLock { $0.status = .expired }
        await #expect(throws: ActionFailure.signInExpired) { try await remove("a@x.example") }
        #expect(calendar.state.withLock { $0.removed }.isEmpty)
        calendar.state.withLock { $0.status = .connected(other) }
        try await remove("b@x.example")
        try await remove(nil)
        #expect(calendar.state.withLock { $0.removed } == ["r-1", "r-1"])
    }

    @Test func aConnectorsErrorIsTheCardsFailure() async throws {
        calendar.state.withLock { $0.failure = .rejected(httpStatus: 400) }
        #expect(await hub.execute(draft(.event, Self.calendarID)) == .failed(.rejected))
        func request(_ connector: ConnectorID) -> ActionChoiceRequest {
            ActionChoiceRequest(connectorID: connector, kind: .event, field: .when, query: "a")
        }
        await #expect(throws: ActionFailure.rejected) { try await hub.choices(request(Self.calendarID)) }
        await #expect(throws: ActionFailure.notConnected) {
            try await hub.choices(request(ConnectorID(rawValue: "jira")))
        }
        // The spy answers with the field and the query it was asked for.
        #expect(try await hub.choices(request(Self.mailID)) == [ActionChoice(id: "when", title: "a")])
    }

    @Test func aPickerGetsWhatIsAlreadyPicked() async throws {
        let project = ActionChoice(id: "SALES", title: "Sales")
        let request = ActionChoiceRequest(
            connectorID: Self.mailID, kind: .mail, field: .subject, query: "a",
            picked: [ActionFieldID(rawValue: "project"): project])
        #expect(try await hub.choices(request) == [ActionChoice(id: "subject", title: "a"), project])
    }

    // MARK: The context of a click

    @Test func theConnectorGetsThePermissionAndTheAnswerOfTheCheckpoint() async {
        let reached = Mutex<[ActionCheckpoint]>([])
        let context = ActionExecutionContext(
            reached: { checkpoint in
                reached.withLock { $0.append(checkpoint) }
                return true
            }, mayEnable: true, actionID: "card-1")
        _ = await hub.execute(draft(.event, Self.calendarID), context: context)
        #expect(reached.withLock { $0 } == [.enabledInZapier])
        #expect(calendar.state.withLock { $0.mayEnable } == [true])
        #expect(calendar.state.withLock { $0.stored } == [true])
        #expect(calendar.state.withLock { $0.actionIDs } == ["card-1"])
    }

    /// Neither a draft nor a call without a context says that the card announced turning something on.
    @Test func withoutAContextNothingMayBeTurnedOn() async {
        _ = await hub.execute(draft(.mail, Self.mailID))
        _ = await hub.openDraft(draft(.mail, Self.mailID))
        #expect(mail.state.withLock { $0.mayEnable } == [false, false])
        #expect(mail.state.withLock { $0.stored } == [false, false])
    }

    @Test func theHoldIsTheOneOfTheDraftsApp() async {
        func event(guests: [ActionPerson], _ connector: ConnectorID = Self.calendarID) -> ActionDraft {
            ActionDraft(
                kind: .event, connectorID: connector, target: .native(.event),
                values: [.init(id: .guests, value: .people(guests))])
        }
        let guest = ActionPerson(name: "Ingrid")
        #expect(await hub.hold(for: event(guests: [guest]), automation: nil) == .seconds(6))
        #expect(await hub.hold(for: event(guests: []), automation: nil) == .seconds(6))
        #expect(await hub.hold(for: draft(.mail, Self.mailID), automation: nil) == nil)
        #expect(
            await hub.hold(for: event(guests: [guest], ConnectorID(rawValue: "jira")), automation: nil) == nil)
        #expect(calendar.drafts.isEmpty, "asking runs nothing")
    }

    /// The webhook's 10 s replace the card's own hold: longer than a guest event's, and also where the app holds
    /// nothing or is not known.
    @Test func aSendToAnAutomationWaitsTenSecondsWhateverTheCard() async {
        let guests = ActionDraft(
            kind: .event, connectorID: Self.calendarID, target: .native(.event),
            values: [.init(id: .guests, value: .people([ActionPerson(name: "Ingrid")]))])
        let drafts = [
            guests, draft(.event, Self.calendarID), draft(.mail, Self.mailID),
            draft(.task, ConnectorID(rawValue: "jira")),
        ]
        for draft in drafts {
            #expect(await hub.hold(for: draft, automation: "hook") == .seconds(10))
        }
        #expect(mail.drafts.isEmpty && calendar.drafts.isEmpty, "asking runs nothing")
    }

    // MARK: What is offered

    @Test func onlyConnectedAppsAreOffered() async {
        #expect(
            await hub.targets() == [
                ActionTarget(connectorID: Self.mailID, appName: "Email", content: .native(.mail)),
                ActionTarget(
                    connectorID: Self.calendarID, appName: "Calendar on this Mac", content: .native(.event)),
            ])
        calendar.state.withLock { $0.status = .notConnected }
        #expect(await hub.targets().map(\.connectorID) == [Self.mailID])
    }

    @Test func theStatusNamesTheAppWhenItIsKnown() async {
        let account = ActionAccount(id: "1", connectorID: Self.mailID, appName: "Google", address: "a@x.example")
        let states: [(ConnectionStatus, ConnectionStatusSummary.State, ActionAccount?)] = [
            (.notConnected, .notConnected, nil), (.connected(account), .connected, account),
            (.expired, .expired, nil), (.needsUpdate, .needsUpdate, nil),
        ]
        for (status, state, account) in states {
            mail.state.withLock { $0.status = status }
            var summary = ConnectionStatusSummary(state: state, appName: "Email", account: account)
            summary.sentNote = MailDraftConnector.descriptor.copy.via
            #expect(await hub.status(of: Self.mailID) == summary)
        }
        #expect(
            await hub.status(of: ConnectorID(rawValue: "jira")) == ConnectionStatusSummary(state: .notConnected))
    }

    /// The time limit ends the wait when nothing is announced; without it a broken signal would hang the run.
    @Test(.timeLimit(.minutes(5))) func aRefusalDuringAnApproveIsAnnounced() async {
        let hub = hub
        let quiet = hub.changes()
        _ = await hub.execute(draft(.event, Self.calendarID))
        // A cancelled reader gets what is waiting, or `nil` at once.
        let announced = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var iterator = quiet.makeAsyncIterator()
            return await iterator.next() != nil
        }
        #expect(await announced.value == false, "the status stayed, so there is nothing to announce")

        calendar.state.withLock {
            $0.statusAfterExecute = .notConnected
            $0.failure = .forbidden
        }
        let changes = hub.changes()
        _ = await hub.execute(draft(.event, Self.calendarID))
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() != nil)
    }

    /// Whether a signal is waiting in the stream. A cancelled reader gets it, or `nil` at once.
    private func isAnnounced(_ stream: AsyncStream<Void>) async -> Bool {
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() != nil
        }.value
    }

    /// The user takes the calendar away in System Settings and gives it back: no draft is involved.
    @Test func aChangeMadeOutsideLintelIsAnnouncedOnTheNextLook() async {
        let hub = hub
        let changes = hub.changes()
        await hub.refreshConnections()
        #expect(await isAnnounced(changes) == false, "the first look is not a change")
        let again = hub.changes()
        await hub.refreshConnections()
        #expect(await isAnnounced(again) == false, "nothing changed")

        for status in [ConnectionStatus.notConnected, .connected(nil)] {
            calendar.state.withLock { $0.status = status }
            let changes = hub.changes()
            await hub.refreshConnections()
            #expect(await isAnnounced(changes), "\(status)")
        }
        #expect(mail.drafts.isEmpty && calendar.drafts.isEmpty)
    }

    /// A status read between two looks is compared too, so a change and its reversal are both heard.
    @Test func aReadThatFindsAnotherStatusAnnouncesIt() async {
        let hub = hub
        await hub.refreshConnections()
        for status in [ConnectionStatus.notConnected, .connected(nil)] {
            calendar.state.withLock { $0.status = status }
            let changes = hub.changes()
            _ = await hub.status(of: Self.calendarID)
            #expect(await isAnnounced(changes), "\(status)")
        }
    }

    @Test func anExecuteThatLeavesTheStatusAnnouncesNothing() async {
        let hub = hub
        await hub.refreshConnections()
        let changes = hub.changes()
        _ = await hub.execute(draft(.event, Self.calendarID))
        _ = await hub.openDraft(draft(.mail, Self.mailID))
        await hub.refreshConnections()
        #expect(await isAnnounced(changes) == false)
    }

    @MainActor
    @Test func appActivationReadsTheConnectionsAgain() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        var environment = env.environment
        let hub = hub
        environment.connectors = hub
        let coordinator = AppCoordinator(
            environment: environment, pluginTypes: [], registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] },
            launchAtLogin: NoLaunchAtLogin())
        let center = NotificationCenter()
        coordinator.activationCenter = center
        await coordinator.observeActivationForConnections()?.value
        let changes = hub.changes()
        calendar.state.withLock { $0.status = .notConnected }

        let announced = Latch()
        let reader = Task {
            for await _ in changes {
                announced.open()
                break
            }
        }
        defer { reader.cancel() }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await announced.wait("the activation announces the change")
    }

    /// Status reads that answer, each in turn, when the test lets them.
    nonisolated final class Reads: Sendable {
        private let script: Mutex<[(answer: ConnectionStatus, release: Latch)]>
        let started = CountLatch()

        init(_ script: [(answer: ConnectionStatus, release: Latch)]) { self.script = Mutex(script) }

        func next() async -> ConnectionStatus {
            let read = script.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            started.increment()
            guard let read else { return .needsUpdate }
            await read.release.wait("the read to be answered")
            return read.answer
        }
    }

    /// The calendar, with a status that `Reads` answers.
    nonisolated struct Slow: Connector {
        static var descriptor: ConnectorDescriptor { CalendarOnThisMacConnector.descriptor }
        let reads: Reads

        init(reads: Reads) { self.reads = reads }
        init(environment: ConnectorEnvironment) { reads = Reads([]) }
        func status() async -> ConnectionStatus { await reads.next() }
        func connect() async throws(ConnectorError) -> ConnectionStatus { await status() }
        func disconnect() async {}
        func targets() async throws(ConnectorError) -> [ConnectorTarget] { [] }
        func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] { [] }
        func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] { [] }
        func execute(
            _ draft: ActionDraft, context: ActionExecutionContext
        ) async throws(ConnectorError) -> ConnectorReceipt {
            throw .unsupported
        }
    }

    private static func open() -> Latch {
        let latch = Latch()
        latch.open()
        return latch
    }

    /// The second read starts first and answers last: what it saw is older than what the third one saw.
    @Test func aReadThatAnswersLateNeitherRestoresAnOldStatusNorAnnouncesOne() async {
        let late = Latch()
        let reads = Reads([
            (.connected(nil), Self.open()), (.connected(nil), late), (.notConnected, Self.open()),
            (.notConnected, Self.open()),
        ])
        let hub = ConnectorHub(registry: ConnectorRegistry([Slow(reads: reads)]))
        await hub.refreshConnections()
        let older = Task { await hub.status(of: Self.calendarID).state }
        await reads.started.wait(atLeast: 2)

        var changes = hub.changes()
        await hub.refreshConnections()
        #expect(await isAnnounced(changes), "a slow read holds no other one up")

        changes = hub.changes()
        late.open()
        #expect(await older.value == .notConnected, "the caller gets the newer status")
        #expect(await isAnnounced(changes) == false, "the old status is not back")

        changes = hub.changes()
        await hub.refreshConnections()
        #expect(await isAnnounced(changes) == false, "and the revocation is not announced twice")
    }

    /// The launch registers its shortcuts and goes on while a status is still being read.
    @MainActor
    @Test func observingTheConnectionsWaitsForNoRead() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let answered = Latch()
        let reads = Reads([(.connected(nil), answered)])
        var environment = env.environment
        environment.connectors = ConnectorHub(registry: ConnectorRegistry([Slow(reads: reads)]))
        let coordinator = AppCoordinator(
            environment: environment, pluginTypes: [], registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] },
            launchAtLogin: NoLaunchAtLogin())
        coordinator.activationCenter = NotificationCenter()
        let first = coordinator.observeActivationForConnections()
        #expect(!answered.isOpen)
        answered.open()
        await first?.value
        #expect(reads.started.count == 1)
    }

    // MARK: A draft that disagrees with itself

    @Test func aKindThatDoesNotMatchTheNativeTargetReachesNoApp() async {
        let email = ActionDraft(kind: .mail, connectorID: Self.mailID, target: .native(.event), values: [])
        #expect(await hub.execute(email) == .failed(.unsupported))
        #expect(await hub.openDraft(email) == .failed(.unsupported))
        let event = ActionDraft(kind: .event, connectorID: Self.calendarID, target: .native(.mail), values: [])
        #expect(await hub.execute(event) == .failed(.unsupported))
        #expect(await hub.openDraft(event) == .failed(.unsupported))
        #expect(mail.drafts.isEmpty && calendar.drafts.isEmpty)
    }

    // MARK: Nothing about the meeting

    /// The context of an automation is the only value that tells where an action came from, and no connector gets it.
    /// The speaker a person came from is gone from the draft, too.
    @Test func noConnectorGetsAnythingAboutTheMeeting() async {
        let context = ActionAutomationContext(
            actionTitle: "MARK-title", meetingTitle: "MARK-meeting", meetingDate: .distantPast,
            source: .init(quote: "MARK-quote", speaker: "MARK-speaker"))
        let mailDraft = draft(.mail, Self.mailID)
        #expect(
            await hub.sendToAutomation(mailDraft, context: context, automation: "hook") == .failed(.notConnected))
        #expect(mail.drafts.isEmpty && calendar.drafts.isEmpty)

        _ = await hub.execute(mailDraft)
        _ = await hub.openDraft(mailDraft)
        _ = await hub.execute(draft(.event, Self.calendarID))
        let given = mail.drafts + calendar.drafts
        #expect(given.count == 3)
        for draft in given {
            var text = ""
            dump(draft, to: &text)
            #expect(text.contains("i@x.example"), "the dump shows the draft's values")
            #expect(!text.contains("MARK") && !text.contains("S7"))
            // A field added to the draft later has to be looked at here.
            #expect(
                Mirror(reflecting: draft).children.compactMap(\.label)
                    == ["kind", "connectorID", "target", "values", "account", "descriptionLine"])
        }
    }

    // MARK: Wiring

    /// A QA run has the real connectors over fakes: nothing of the tester's is opened or changed.
    @Test func aQARunUsesTheFakes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-hub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = try AppEnvironment.qa(QAOptions(dataRoot: root))
        let start = Date(timeIntervalSince1970: 1_799_744_400)
        let event = ActionDraft(
            kind: .event, connectorID: Self.calendarID, target: .native(.event),
            values: [.init(id: .when, value: .timeRange(.init(start: start, end: start + 60)))])
        guard case .done(let receipt) = await environment.connectors.execute(event) else {
            Issue.record("the fake calendar takes the event")
            return
        }
        // `done` alone proves the fake: the real store adds nothing without the usage text. No id, so no Undo.
        #expect(receipt.remoteID == nil)
        guard case .done = await environment.connectors.openDraft(event) else {
            Issue.record("the fake mail app takes the invitation")
            return
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "invitations").path)
        #expect(files.count == 1, "the file stays under the QA data root")
    }

    /// A data root that is used again keeps no invitation of the run before for longer than its hour.
    @Test func aQARunTakesOverTheFilesOfTheRunBefore() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-hub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "invitations/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "invite.ics"))
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: folder.path)
        _ = QAConnectorHub.make(dataRoot: root)
        await pollUntil("the old invitation is gone") { !FileManager.default.fileExists(atPath: folder.path) }
    }

    @Test func pluginsGetTheEnvironmentsConnectors() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-hub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = try AppEnvironment.qa(QAOptions(dataRoot: root))
        let manifest = try #require(PluginRegistry.all.first).manifest
        #expect(environment.makeContext(for: manifest).connectors is ConnectorHub)
    }

    // MARK: Texts and entitlement

    /// The Polish of the accepted prototype (`.ai/prototypes/lintel-actions/actions-v5.js`); the calendar's help is of the
    /// later mock-up of guests' names.
    private static let acceptedPolish = [
        "connectors.calendarMac.name": "Kalendarz na tym Macu",
        "connectors.calendarMac.help":
            "Dodaje wydarzenia do domyślnego kalendarza, z imionami gości w opisie. Zaproszenie otwiera jako szkic maila.",
        "connectors.calendarMac.via": "Trafi do Twojego domyślnego kalendarza. Nikt inny nie jest zapraszany.",
        "connectors.mailDraft.name": "Mail",
        "connectors.mailDraft.via":
            "Mail otworzy się jako szkic w Twojej aplikacji pocztowej.",
        "connectors.field.to": "Do",
        "connectors.field.cc": "DW",
        "connectors.field.subject": "Temat",
        "connectors.field.body": "Treść",
        "connectors.field.title": "Tytuł",
        "connectors.field.when": "Kiedy",
        "connectors.field.guests": "Goście",
        "connectors.field.description": "Opis",
        "connectors.field.calendar": "Kalendarz",
    ]

    @Test func theConnectorsTextsAreInTheCatalog() throws {
        let data = try Data(contentsOf: repositoryRoot.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try JSONDecoder().decode(StringCatalogTests.Catalog.self, from: data)
        let registry = ConnectorRegistry(
            environment: ConnectorEnvironment(
                mail: QAMailComposer(), calendar: QACalendarStore(), invitations: InvitationFolder()))
        var texts: [LocalizedStringResource] = []
        for connector in registry.connectors {
            let descriptor = type(of: connector).descriptor
            texts += [descriptor.copy.name, descriptor.copy.via]
            if let help = descriptor.copy.help { texts.append(help) }
            for spec in descriptor.kinds.flatMap({ connector.fieldSpecs(for: .native($0)) }) {
                if case .localized(let label) = spec.label { texts.append(label) }
            }
        }
        #expect(texts.count == 14)
        #expect(Set(texts.map(\.key)) == Set(Self.acceptedPolish.keys))
        for text in texts {
            let english = catalog.strings[text.key]?.localizations?["en"]?.stringUnit?.value
            #expect(english == String(localized: text), "\(text.key)")
            let polish = catalog.strings[text.key]?.localizations?["pl"]?.stringUnit?.value
            #expect(polish == Self.acceptedPolish[text.key], "\(text.key)")
        }
    }

    @Test func bothSignaturesMayUseTheCalendar() throws {
        for name in ["Lintel", "Lintel-adhoc"] {
            let data = try Data(contentsOf: repositoryRoot.appending(path: "Resources/\(name).entitlements"))
            let entitlements = try #require(
                try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            #expect(entitlements["com.apple.security.personal-information.calendars"] as? Bool == true, "\(name)")
        }
    }
}
