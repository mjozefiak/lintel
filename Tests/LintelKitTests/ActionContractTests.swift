import Foundation
import LintelKit
import SwiftUI
import Synchronization
import Testing

/// A plugin written before post-meeting actions: it must compile unchanged and offer no actions.
@MainActor private final class PreActionsPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "pre-actions", displayName: "Before", symbolName: "1.circle", order: 1)
    init(context: PluginContext) {}
}

@MainActor private final class ActionsPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "meetings", displayName: "Actions", symbolName: "2.circle", order: 2)
    init(context: PluginContext) {}
    var actionSources: [any ActionSource] { [ScriptedActions()] }
}

/// The smallest source: it proves the protocol can be implemented outside `LintelKit` with plain values. That the
/// tests import `LintelKit` without `@testable` is part of what they check: a consumer compiles against the public
/// contract alone.
private struct ScriptedActions: ActionSource {
    struct NoSuchAction: Error {}

    var log = ActionLog()
    var pluginID: PluginID = "meetings"
    let detectorName = "This Mac"

    func actions(for note: NoteKey) async throws -> [ActionItem] { [] }
    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] { [] }
    func waitingCount() async -> Int { 0 }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    @discardableResult
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        card(revision: "1")
    }
    @discardableResult
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem { card(revision: "1") }
    @discardableResult
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem { card(revision: "1") }
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        log.add("approve \(revision) from \(shownAccountID ?? "no account")")
        return .ready
    }
    func undo(_ key: ActionKey) async throws {}
    func dismiss(_ key: ActionKey) async throws {}
    func restore(_ key: ActionKey) async throws {}
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        log.add("draft \(revision) from \(shownAccountID ?? "no account")")
        return .done(ActionReceiptSummary(line: "Draft open", completedAt: Date(timeIntervalSince1970: 0)))
    }
    func copyText(_ key: ActionKey) async throws {}
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        log.add("sent \(revision) to \(webhook)")
        return .running
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw NoSuchAction()
    }
    func markSeen(_ note: NoteKey) async {}
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { .none }
    func retryDetection(for note: NoteKey) async throws {}
}

/// One source with one card, as two windows show it: every change of the card moves the revision on, and a click
/// names the revision of the card its window still sees. A stale revision starts nothing, hands nothing over and
/// sends nothing, and the answer is the state the action is in.
private final class CardActions: ActionSource {
    struct NoSuchAction: Error {}

    let log: ActionLog
    let pluginID: PluginID = "meetings"
    let detectorName = "This Mac"
    /// The revision the card is at now; every change of the card moves it on.
    private let current = Mutex(1)

    init(log: ActionLog) { self.log = log }

    func actions(for note: NoteKey) async throws -> [ActionItem] {
        [card(note: note, revision: String(current.withLock { $0 }))]
    }
    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] { [] }
    func waitingCount() async -> Int { 0 }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

    @discardableResult
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        log.add("edit")
        return movedOn()
    }
    @discardableResult
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem {
        log.add("owner")
        return movedOn()
    }
    @discardableResult
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem {
        log.add("account")
        return movedOn()
    }
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }

    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        guard revision == String(current.withLock { $0 }) else {
            log.add("refused approve \(revision)")
            return .ready
        }
        log.add("approved \(revision)")
        return .holding(until: Date(timeIntervalSince1970: 60))
    }
    func undo(_ key: ActionKey) async throws {}
    func dismiss(_ key: ActionKey) async throws {}
    func restore(_ key: ActionKey) async throws {}
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        guard revision == String(current.withLock { $0 }) else {
            log.add("refused draft \(revision)")
            return .ready
        }
        log.add("draft \(revision) from \(shownAccountID ?? "no account")")
        return .done(ActionReceiptSummary(line: "Draft open", completedAt: Date(timeIntervalSince1970: 0)))
    }
    func copyText(_ key: ActionKey) async throws {}
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        guard revision == String(current.withLock { $0 }) else {
            log.add("refused send \(revision)")
            return .ready
        }
        log.add("sent \(revision) to \(webhook)")
        return .running
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw NoSuchAction()
    }
    func markSeen(_ note: NoteKey) async {}
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { .none }
    func retryDetection(for note: NoteKey) async throws {}

    /// The card as it is after a change: the revision moved on, so the window that made the change can click Send
    /// with what it gets back.
    private func movedOn() -> ActionItem {
        card(
            revision: String(
                current.withLock {
                    $0 += 1
                    return $0
                }))
    }
}

/// What happened, in order, on both sides of the port.
private final class ActionLog: Sendable {
    private let entries = Mutex<[String]>([])
    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// The card the test sources hand out, with `revision` filled in.
private func card(
    note: NoteKey = NoteKey(pluginID: "meetings", id: "m1"), revision: String
) -> ActionItem {
    ActionItem(
        key: ActionKey(pluginID: "meetings", id: "1"), noteKey: note, kind: .mail,
        connectorID: ConnectorID(rawValue: "google"), title: "Send the offer",
        quote: ActionQuote(text: "I'll send the offer.", startMs: 1_000),
        speaker: ActionSpeaker(name: "Ann", role: .self), fields: [], layout: .native(.mail),
        viaLine: "Via Gmail", revision: revision, state: .ready, createdAt: Date(timeIntervalSince1970: 0))
}

/// A connector with no checkpoint: it does not use the context.
private struct PlainConnectors: ActionConnectors {
    let log: ActionLog

    func targets() async -> [ActionTarget] { [] }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] {
        request.picked.values.sorted { $0.id < $1.id }
    }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        log.add("hold for \(automation ?? "the card's app")")
        return automation == nil ? .seconds(6) : .seconds(10)
    }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        log.add("plain run")
        return .failed(.rejected)
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary { .init(state: .connected) }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution { .failed(.unsupported) }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution { .failed(.unsupported) }
    func preferredMailAccount() async -> ActionAccount? { nil }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notFound)
    }
}

/// A connector whose inspection after the hold finds the suggested action turned off. It turns the action on only when
/// the call may enable, as the card that said "Enable and Run in Zapier" does, and keeps the order the contract asks
/// for before it runs it. The failure it answers when it may not is the double's own choice; the contract leaves the
/// code open.
private struct EnablingConnectors: ActionConnectors {
    let plain: PlainConnectors
    var log: ActionLog { plain.log }

    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        log.add("found off")
        guard context.mayEnable else {
            log.add("turned nothing on, ran nothing")
            return .failed(.notFound)
        }
        log.add("turned on")
        let stored = await context.reached(.enabledInZapier)
        log.add("enabledInZapier \(stored)")
        let trace = ActionFailureTrace(enabledInZapier: true)
        if Task.isCancelled { return .failed(.unknownOutcome, trace) }
        log.add("run")
        return .failed(.rejected, trace)
    }

    func targets() async -> [ActionTarget] { await plain.targets() }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] {
        try await plain.choices(request)
    }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        await plain.hold(for: draft, automation: automation)
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary { await plain.status(of: connector) }
    func changes() -> AsyncStream<Void> { plain.changes() }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution { await plain.openDraft(draft) }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution { .failed(.unsupported) }
    func preferredMailAccount() async -> ActionAccount? { nil }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notFound)
    }
}

@Suite struct ActionContractTests {
    // MARK: Defaults

    @MainActor @Test func aPluginWrittenBeforeActionsOffersNone() {
        let plugin: any LintelPlugin = PreActionsPlugin(context: TestContext.make())
        #expect(plugin.actionSources.isEmpty)
    }

    @MainActor @Test func anOverrideIsReachedThroughTheProtocol() {
        let plugin: any LintelPlugin = ActionsPlugin(context: TestContext.make())
        #expect(plugin.actionSources.map(\.pluginID) == ["meetings"])
    }

    @Test func aQuestionThatSaysNothingAboutTheQuoteNamesNobodyElse() {
        #expect(!ActionQuestion(kind: .maybeTwoMatters, names: ["Ola"]).quoteNamesSomebodyElse)
    }

    @Test func aSourceThatSaysNothingLooksForActions() {
        let source: any ActionSource = ScriptedActions()
        #expect(source.looksForActions)
    }

    /// `TestContext.make` does not pass the three values, so these are the defaults of `PluginContext.init`.
    @MainActor @Test func aContextWithoutAHostHasNoActionsAndNothingConnected() async {
        let context = TestContext.make()
        #expect(context.actionSources().isEmpty)
        #expect(context.connectors is NoConnectors)
        // A view cannot be compared, so only whether there is one.
        let drawsConnectedApps = context.makeConnectedApps(true) != nil
        #expect(!drawsConnectedApps)
        context.setMenuBarAttention(.actionsWaiting)
        context.setMenuBarAttention(.none)
    }

    @MainActor @Test func aContextKeepsWhatTheHostGivesIt() async {
        let seen = Mutex<[MenuBarAttention]>([])
        let log = ActionLog()
        let context = PluginContext(
            storageDirectory: FileManager.default.temporaryDirectory.appending(path: "lintel-kit-tests"),
            settings: PluginSettings(pluginID: "host", store: TestContext.MemorySettings()),
            usage: TestContext.NoUsage(), logger: .init(subsystem: "com.lintelapp.tests", category: "kit"),
            keychain: TestContext.NoKeychain(), pasteboard: TestContext.NoPasteboard(),
            events: TestContext.NoEvents(), workspace: TestContext.NoWorkspace(),
            permissions: TestContext.NoPermissions(), clock: ContinuousClock(),
            actionSources: { [ScriptedActions()] },
            connectors: PlainConnectors(log: log),
            setMenuBarAttention: { attention in seen.withLock { $0.append(attention) } })
        #expect(context.actionSources().count == 1)
        context.setMenuBarAttention(.actionsWaiting)
        #expect(seen.withLock { $0 } == [.actionsWaiting])
        // The context hands the host's connectors to whoever runs an approved action.
        #expect(context.connectors is PlainConnectors)
        #expect(await context.connectors.hold(for: Self.suggestion, automation: "hook-1") == .seconds(10))
        #expect(log.all == ["hold for hook-1"])
    }

    // MARK: NoConnectors

    @Test func nothingIsEverSentWithoutConnectors() async {
        let connectors: any ActionConnectors = NoConnectors()
        let draft = ActionDraft(
            kind: .mail, connectorID: ConnectorID(rawValue: "google"), target: .native(.mail), values: [])
        let context = ActionAutomationContext(
            actionTitle: "Send", meetingTitle: nil, meetingDate: Date(timeIntervalSince1970: 0))
        #expect(await connectors.execute(draft) == .failed(.notConnected))
        #expect(
            await connectors.sendToAutomation(draft, context: context, automation: "hook") == .failed(.notConnected))
        #expect(await connectors.openDraft(draft) == .failed(.notConnected))
        #expect(
            await connectors.prepareSuggestion(ActionSuggestionProposal(app: "Notion", action: "Create page"))
                == .drop(.notConnected))
    }

    @Test func noConnectorsOffersNothing() async {
        let connectors: any ActionConnectors = NoConnectors()
        let google = ConnectorID(rawValue: "google")
        #expect(await connectors.targets().isEmpty)
        #expect(await connectors.automations().isEmpty)
        #expect(await connectors.preferredMailAccount() == nil)
        #expect(await connectors.fieldSpecs(kind: .mail, connector: google).isEmpty)
        #expect(await connectors.status(of: google) == ConnectionStatusSummary(state: .notConnected))
        let request = ActionChoiceRequest(
            connectorID: google, kind: .mail, field: ActionFieldID(rawValue: "to"), query: "a")
        await #expect(throws: ActionFailure.notConnected) { try await connectors.choices(request) }
        var changes = 0
        for await _ in connectors.changes() { changes += 1 }
        #expect(changes == 0)
    }

    /// A host written before removal compiles unchanged and removes nothing; `NoConnectors` says, as for everything
    /// that would reach an app, that none is connected. A card starts without the warning of an unanswered try.
    @Test func removalAndTheWarningOfATryAreOffByDefault() async {
        let google = ConnectorID(rawValue: "google")
        let older: any ActionConnectors = PlainConnectors(log: ActionLog())
        await #expect(throws: ActionFailure.unsupported) {
            try await older.revert(kind: .task, connector: google, remoteID: "r")
        }
        let none: any ActionConnectors = NoConnectors()
        await #expect(throws: ActionFailure.notConnected) {
            try await none.revert(kind: .task, connector: google, remoteID: "r")
        }
        #expect(card(revision: "r").unconfirmedEarlierTry == false)
    }

    /// A source written before the confirmation has none to give.
    @Test func aSourceWithoutPromisesConfirmsNothing() async {
        let source: any ActionSource = ScriptedActions()
        await #expect(throws: ActionFailure.unsupported) {
            _ = try await source.confirmPromise(ActionKey(pluginID: "meetings", id: "1"))
        }
    }

    /// A source written before cards of other models were asked about has nothing to check.
    @Test func aSourceWithoutModelQuestionsChecksNothing() async {
        let source: any ActionSource = ScriptedActions()
        await #expect(throws: ActionFailure.unsupported) {
            _ = try await source.confirmChecked(ActionKey(pluginID: "meetings", id: "1"))
        }
    }

    /// A source written before two lists of people were asked about has nothing to answer.
    @Test func aSourceWithoutTheQuestionAboutTwoMattersAnswersNothing() async {
        let source: any ActionSource = ScriptedActions()
        await #expect(throws: ActionFailure.unsupported) {
            _ = try await source.confirmMergedPeople(ActionKey(pluginID: "meetings", id: "1"))
        }
    }

    /// It runs nothing, so nothing waits.
    @Test func noConnectorsHoldsNothing() async {
        let connectors: any ActionConnectors = NoConnectors()
        #expect(await connectors.hold(for: Self.suggestion, automation: nil) == nil)
        #expect(await connectors.hold(for: Self.suggestion, automation: "hook") == nil)
    }

    @Test func aHoldIsAskedForTheAutomationTheCardGoesTo() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = PlainConnectors(log: log)
        #expect(await connectors.hold(for: Self.suggestion, automation: nil) == .seconds(6))
        #expect(await connectors.hold(for: Self.suggestion, automation: "hook-1") == .seconds(10))
        #expect(log.all == ["hold for the card's app", "hold for hook-1"])
    }

    // MARK: Pickers

    @Test func aChoiceRequestKeepsWhatWasPickedOnTheCard() async throws {
        let project = ActionChoice(id: "10001", title: "Sales", value: .number(10001))
        let type = ActionChoice(id: "task", title: "Task")
        let request = ActionChoiceRequest(
            connectorID: ConnectorID(rawValue: "jira"), kind: .task, field: ActionFieldID(rawValue: "component"),
            query: "bill",
            picked: [ActionFieldID(rawValue: "project"): project, ActionFieldID(rawValue: "type"): type])
        #expect(request.connectorID.rawValue == "jira")
        #expect(request.kind == .task)
        #expect(request.field.rawValue == "component")
        #expect(request.query == "bill")
        #expect(
            request.picked == [ActionFieldID(rawValue: "project"): project, ActionFieldID(rawValue: "type"): type])
        let connectors: any ActionConnectors = PlainConnectors(log: ActionLog())
        #expect(try await connectors.choices(request) == [project, type])
    }

    @Test func aChoiceRequestStartsWithNothingPicked() {
        let request = ActionChoiceRequest(
            connectorID: ConnectorID(rawValue: "jira"), kind: .task, field: ActionFieldID(rawValue: "project"),
            query: "")
        #expect(request.picked.isEmpty)
    }

    // MARK: Approval

    @Test func approvingNamesTheAccountTheCardShowed() async throws {
        let log = ActionLog()
        let source: any ActionSource = ScriptedActions(log: log)
        let key = ActionKey(pluginID: "meetings", id: "1")
        _ = try await source.approve(key, revision: "1", shownAccountID: "google:ann@example.com")
        _ = try await source.approve(key, revision: "2", shownAccountID: nil)
        #expect(log.all == ["approve 1 from google:ann@example.com", "approve 2 from no account"])
    }

    // MARK: Revision

    /// Two windows can show the same action: the other one's edit moves the revision on, and a click that names the
    /// revision of a card no longer current starts nothing, holds nothing and sends nothing. The answer is the state
    /// the action is in, and the card redraws from `changes()`.
    @Test func anApprovalOfAStaleRevisionStartsNothing() async throws {
        let log = ActionLog()
        let source: any ActionSource = CardActions(log: log)
        let key = ActionKey(pluginID: "meetings", id: "1")
        let shown = try #require(try await source.actions(for: Self.note).first)
        // The other window edits the recipient.
        try await source.edit(key, field: ActionFieldID(rawValue: "to"), value: .text("bob@example.com"))
        // This window still shows revision 1: nothing starts, and the answer is the state the action is in.
        #expect(try await source.approve(key, revision: shown.revision, shownAccountID: nil) == .ready)
        #expect(log.all == ["edit", "refused approve 1"])
        // Redrawn, the card approves with the revision it now has.
        #expect(
            try await source.approve(key, revision: "2", shownAccountID: nil)
                == .holding(until: Date(timeIntervalSince1970: 60)))
        #expect(log.all == ["edit", "refused approve 1", "approved 2"])
    }

    @Test func aSendToAnAutomationOfAStaleRevisionSendsNothing() async throws {
        let log = ActionLog()
        let source: any ActionSource = CardActions(log: log)
        let key = ActionKey(pluginID: "meetings", id: "1")
        let shown = try #require(try await source.actions(for: Self.note).first)
        try await source.edit(key, field: ActionFieldID(rawValue: "to"), value: .text("bob@example.com"))
        #expect(try await source.sendToAutomation(key, webhook: "hook-1", revision: shown.revision) == .ready)
        #expect(try await source.sendToAutomation(key, webhook: "hook-1", revision: "2") == .running)
        #expect(log.all == ["edit", "refused send 1", "sent 2 to hook-1"])
    }

    /// Open as Draft hands the card to the mail app, so a stale one is refused like a stale approval: nothing is
    /// handed over and nothing is marked done, and the answer is the state the action is in.
    @Test func anOpenAsDraftOfAStaleRevisionHandsNothingOver() async throws {
        let log = ActionLog()
        let source: any ActionSource = CardActions(log: log)
        let key = ActionKey(pluginID: "meetings", id: "1")
        let shown = try #require(try await source.actions(for: Self.note).first)
        try await source.edit(key, field: ActionFieldID(rawValue: "to"), value: .text("bob@example.com"))
        #expect(
            try await source.openAsDraft(key, revision: shown.revision, shownAccountID: nil) == .ready)
        #expect(log.all == ["edit", "refused draft 1"])
        #expect(
            try await source.openAsDraft(key, revision: "2", shownAccountID: "google:ann@example.com")
                == .done(ActionReceiptSummary(line: "Draft open", completedAt: shown.createdAt)))
        #expect(log.all == ["edit", "refused draft 1", "draft 2 from google:ann@example.com"])
    }

    /// The window that made a change gets the card back with its new revision, so it can click Send in the same
    /// turn without reading the action again.
    @Test func theWindowThatChangedTheCardApprovesWithWhatItGetsBack() async throws {
        let log = ActionLog()
        let source: any ActionSource = CardActions(log: log)
        let key = ActionKey(pluginID: "meetings", id: "1")
        let edited = try await source.edit(key, field: ActionFieldID(rawValue: "to"), value: .text("bob@example.com"))
        #expect(edited.revision == "2")
        let owned = try await source.chooseOwner(key, "ann")
        #expect(owned.revision == "3")
        let picked = try await source.chooseAccount(key, "google:ann@example.com")
        #expect(picked.revision == "4")
        #expect(
            try await source.approve(key, revision: picked.revision, shownAccountID: "google:ann@example.com")
                == .holding(until: Date(timeIntervalSince1970: 60)))
        #expect(log.all == ["edit", "owner", "account", "approved 4"])
    }

    // MARK: Checkpoints

    private static let suggestion = ActionDraft(
        kind: .tool, connectorID: ConnectorID(rawValue: "mcp.zapier.suggestions"),
        target: .tool(name: "notion.create_page", schemaFingerprint: "f1"), values: [])

    /// The plugin's write is slow here: the connector must still wait for the answer before it runs.
    @Test func aCheckpointIsStoredBeforeTheActionRuns() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let context = ActionExecutionContext(
            reached: { checkpoint in
                for _ in 0..<20 { await Task.yield() }
                log.add("stored \(checkpoint.rawValue)")
                return true
            }, mayEnable: true)
        let execution = await connectors.execute(Self.suggestion, context: context)
        #expect(execution == .failed(.rejected, ActionFailureTrace(enabledInZapier: true)))
        #expect(log.all == ["found off", "turned on", "stored enabledInZapier", "enabledInZapier true", "run"])
    }

    /// The receiver could not store the flag: the answer `false` reaches the connector, and for `enabledInZapier` the
    /// run goes on, because the next try inspects the action again before it turns anything on.
    @Test func aCheckpointThatCouldNotBeStoredStillReachesTheConnector() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let execution = await connectors.execute(
            Self.suggestion, context: ActionExecutionContext(reached: { _ in false }, mayEnable: true))
        #expect(execution == .failed(.rejected, ActionFailureTrace(enabledInZapier: true)))
        #expect(log.all == ["found off", "turned on", "enabledInZapier false", "run"])
    }

    /// Lintel stops between the two calls: nothing ran, and what was turned on is known.
    @Test func anInterruptionAfterTheCheckpointLeavesItStored() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let call = Task {
            await connectors.execute(
                Self.suggestion,
                context: ActionExecutionContext(
                    reached: { checkpoint in
                        log.add("stored \(checkpoint.rawValue)")
                        withUnsafeCurrentTask { $0?.cancel() }
                        return true
                    }, mayEnable: true))
        }
        #expect(await call.value == .failed(.unknownOutcome, ActionFailureTrace(enabledInZapier: true)))
        #expect(log.all == ["found off", "turned on", "stored enabledInZapier", "enabledInZapier true"])
    }

    /// `execute(_:)` is the same call with an empty context, which may not enable.
    @Test func theCallWithoutAContextEnablesNothing() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let execution = await connectors.execute(Self.suggestion)
        #expect(execution == .failed(.notFound))
        #expect(log.all == ["found off", "turned nothing on, ran nothing"])
    }

    /// A context without a receiver answers the connector `false`: nothing was stored, and the run goes on.
    @Test func aContextWithoutAReceiverAnswersFalse() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let execution = await connectors.execute(Self.suggestion, context: ActionExecutionContext(mayEnable: true))
        #expect(execution == .failed(.rejected, ActionFailureTrace(enabledInZapier: true)))
        #expect(log.all == ["found off", "turned on", "enabledInZapier false", "run"])
    }

    /// The default of a context without a host answers `false` for every checkpoint.
    @Test func aReceiverlessContextAnswersFalse() async {
        #expect(await ActionExecutionContext().reached(.enabledInZapier) == false)
        #expect(await ActionExecutionContext().reached(ActionCheckpoint(rawValue: "later")) == false)
        #expect(ActionExecutionContext().mayEnable == false)
    }

    /// Two cards, one inspection: only the call whose card said "Enable and Run in Zapier" (`mayEnable`) may turn the
    /// action on. Without it the connector turns nothing on, runs nothing and answers a failure; the card is
    /// prepared again and asks anew. The failure's code here is the double's choice.
    @Test func onlyTheCardThatSaysEnableMayEnable() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = EnablingConnectors(plain: PlainConnectors(log: log))
        let enabled = await connectors.execute(Self.suggestion, context: ActionExecutionContext(mayEnable: true))
        #expect(enabled == .failed(.rejected, ActionFailureTrace(enabledInZapier: true)))
        #expect(log.all == ["found off", "turned on", "enabledInZapier false", "run"])
        let refused = await connectors.execute(Self.suggestion, context: ActionExecutionContext(mayEnable: false))
        #expect(refused == .failed(.notFound))
        #expect(
            log.all == [
                "found off", "turned on", "enabledInZapier false", "run", "found off",
                "turned nothing on, ran nothing",
            ])
    }

    @Test func aConnectorWithoutCheckpointsStillRuns() async {
        let log = ActionLog()
        let connectors: any ActionConnectors = PlainConnectors(log: log)
        let context = ActionExecutionContext { _ in
            log.add("stored")
            return true
        }
        #expect(await connectors.execute(Self.suggestion, context: context) == .failed(.rejected))
        #expect(log.all == ["plain run"])
        #expect(await NoConnectors().execute(Self.suggestion, context: context) == .failed(.notConnected))
        #expect(log.all == ["plain run"])
    }

    @Test func anUnknownCheckpointIsKept() {
        #expect(ActionCheckpoint.enabledInZapier.rawValue == "enabledInZapier")
        #expect(ActionCheckpoint(rawValue: "later") != .enabledInZapier)
    }

    // MARK: ActionKey

    @Test func anActionKeyRoundTrips() throws {
        let key = ActionKey(pluginID: "meetings", id: "a:b")
        #expect(key.rawValue == "meetings:a:b")
        #expect(key.pluginID == "meetings")
        #expect(key.id == "a:b")
        #expect(ActionKey(rawValue: key.rawValue) == key)
        let data = try JSONEncoder().encode([key])
        #expect(String(decoding: data, as: UTF8.self) == #"["meetings:a:b"]"#)
        #expect(try JSONDecoder().decode([ActionKey].self, from: Data(#"["meetings:a:b"]"#.utf8)) == [key])
    }

    @Test(arguments: ["", "meetings", ":id", "meetings:"])
    func aMalformedActionKeyIsRefused(_ raw: String) throws {
        #expect(ActionKey(rawValue: raw) == nil)
        let data = try JSONEncoder().encode([raw])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([ActionKey].self, from: data) }
    }

    /// The parts are checked like the raw value. They come from code, so the result is an empty key, not `nil`: it
    /// belongs to no plugin and cannot be stored.
    @Test(arguments: [("", ""), ("meetings", ""), ("", "1"), ("meetings:x", "1"), (":", "1")])
    func malformedPartsNeverMakeAKeyThatCanBeStored(_ pluginID: String, _ id: String) {
        let key = ActionKey(pluginID: PluginID(rawValue: pluginID), id: id)
        #expect(key.rawValue == "")
        #expect(key.pluginID == "")
        #expect(ActionKey(rawValue: key.rawValue) == nil)
        #expect(throws: EncodingError.self) { try JSONEncoder().encode([key]) }
    }

    /// The `:` and an id that begins with a combining mark or an emoji modifier are one Swift character, so the parts
    /// split on Unicode scalars: whatever `init(pluginID:id:)` builds reads back with the same parts.
    @Test(arguments: ["\u{301}", "\u{1F3FB}", "\u{301}\u{1F3FB}"])
    func aKeyWhoseIdBeginsWithAMarkReadsBackWithItsParts(_ mark: String) throws {
        let id = "\(mark)1"
        let key = ActionKey(pluginID: "meetings", id: id)
        #expect(key.rawValue == "meetings:\(id)")
        let read = try #require(ActionKey(rawValue: key.rawValue))
        #expect(read == key)
        #expect(read.pluginID == "meetings")
        #expect(read.id == id)
        #expect(try JSONDecoder().decode([ActionKey].self, from: JSONEncoder().encode([key])) == [key])
    }

    /// The separator can hide inside a Swift character (`:` plus a combining mark), and a plugin id built from such a
    /// string would give a key whose first scalar is the separator: the parts are checked on scalars too, so it is
    /// refused instead of stored unreadable.
    @Test func aPluginIDThatHidesASeparatorInACharacterIsRefused() {
        let key = ActionKey(pluginID: PluginID(rawValue: ":\u{301}"), id: "1")
        #expect(key.rawValue == "")
        #expect(key.pluginID == "")
        #expect(ActionKey(rawValue: key.rawValue) == nil)
    }

    // MARK: Sets and values

    @Test func theKindsKeepTheirRawValuesAndAnUnknownOneIsKept() throws {
        let kinds: [ActionKind] = [.mail, .event, .task, .record, .message, .tool]
        #expect(kinds.map(\.rawValue) == ["mail", "event", "task", "record", "message", "tool"])
        let data = Data(#"["somethingNew"]"#.utf8)
        let read = try JSONDecoder().decode([ActionKind].self, from: data)
        #expect(read == [ActionKind(rawValue: "somethingNew")])
        #expect(try JSONEncoder().encode(read) == data)
    }

    @Test func theStoredClosedSetsKeepTheirRawValues() {
        #expect(ActionOrigin.allCases.map(\.rawValue) == ["detected", "manual"])
        #expect(ActionSpeaker.Role.allCases.map(\.rawValue) == ["self", "other", "unsure"])
    }

    /// A source written before `isAsked` keeps its cards asking who said the words.
    @Test func anUnsureSpeakerIsAskedUnlessTheSourceSaysNot() {
        var speaker = ActionSpeaker(name: "?", role: .unsure)
        #expect(speaker.isAsked && speaker.awaitsChoice)
        speaker.isAsked = false
        #expect(!speaker.awaitsChoice)
        #expect(!ActionSpeaker(name: "?", role: .unsure, chosenCandidateID: "1").awaitsChoice)
        #expect(!ActionSpeaker(name: "Ann", role: .other).awaitsChoice)
    }

    @Test func aFieldStartsEmptyOptionalAndEditable() {
        let field = ActionField(id: ActionFieldID(rawValue: "cycle"), label: .verbatim("Cycle"), type: .choice)
        #expect(field.value == .empty)
        #expect(!field.isRequired)
        #expect(field.isEditable)
        #expect(!field.isVendorAI)
        #expect(field.hint == nil)
        #expect(field.constraints == ActionFieldConstraints())
    }

    /// A schema's `integer` and `number` are both `ActionFieldType.number`; only the limit tells them apart, on the spec
    /// and on the card's field alike.
    @Test func anIntegerFieldIsNotTheSameAsANumberField() {
        let id = ActionFieldID(rawValue: "quantity")
        let integer = ActionFieldConstraints(minimum: 1, maximum: 10, integerOnly: true)
        let number = ActionFieldConstraints(minimum: 1, maximum: 10)
        #expect(!number.integerOnly)
        #expect(integer != number)
        let spec = ActionFieldSpec(id: id, label: .verbatim("Quantity"), type: .number, constraints: integer)
        let field = ActionField(id: id, label: spec.label, type: spec.type, constraints: spec.constraints)
        #expect(spec.constraints.integerOnly && field.constraints.integerOnly)
        #expect(!field.constraints.allows(2.5))
    }

    @Test(arguments: ["2.5", "0.1", "-1.5", "3.0000000000000000001"])
    func anIntegerFieldRefusesAFractionAndANumberFieldTakesIt(_ text: String) throws {
        let fraction = try #require(Decimal(string: text))
        #expect(!ActionFieldConstraints(integerOnly: true).allows(fraction))
        #expect(ActionFieldConstraints().allows(fraction))
    }

    /// `2.0` is the integer 2 in a JSON Schema too.
    @Test(arguments: ["0", "2", "-7", "2.0", "1e30", "99999999999999999999999999999999999999"])
    func anIntegerFieldTakesAWholeNumber(_ text: String) throws {
        let whole = try #require(Decimal(string: text))
        #expect(ActionFieldConstraints(integerOnly: true).allows(whole))
        #expect(ActionFieldConstraints().allows(whole))
    }

    @Test(arguments: [false, true])
    func theRangeHoldsForBothKindsOfNumber(integerOnly: Bool) {
        let limits = ActionFieldConstraints(minimum: 1, maximum: 3, integerOnly: integerOnly)
        #expect(limits.allows(1) && limits.allows(2) && limits.allows(3))
        #expect(!limits.allows(0) && !limits.allows(4))
        #expect(!ActionFieldConstraints(integerOnly: integerOnly).allows(.nan))
    }

    @Test func theOpenIdentifiersAreStoredAsPlainStrings() throws {
        func json(_ value: some Encodable) throws -> String {
            String(decoding: try JSONEncoder().encode([value]), as: UTF8.self)
        }
        #expect(try json(ActionKind.mail) == #"["mail"]"#)
        #expect(try json(ConnectorID(rawValue: "mcp.linear")) == #"["mcp.linear"]"#)
        #expect(try json(ActionFieldID(rawValue: "title")) == #"["title"]"#)
        #expect(try json(ActionFieldType.longText) == #"["longText"]"#)
    }

    /// Stored with every action, and the values belong to the connectors and to other people's schemas: one that this
    /// build has never heard of is read and written back unchanged.
    @Test func anUnknownConnectorOrFieldNameIsReadAndKept() throws {
        let connectors = Data(#"["mcp.not-known-yet","Some App:2",""]"#.utf8)
        let connectorIDs = try JSONDecoder().decode([ConnectorID].self, from: connectors)
        #expect(connectorIDs.map(\.rawValue) == ["mcp.not-known-yet", "Some App:2", ""])
        #expect(try JSONEncoder().encode(connectorIDs) == connectors)

        let fields = Data(#"["Deal size","x-Kwota_ż",""]"#.utf8)
        let fieldIDs = try JSONDecoder().decode([ActionFieldID].self, from: fields)
        #expect(fieldIDs.map(\.rawValue) == ["Deal size", "x-Kwota_ż", ""])
        #expect(try JSONEncoder().encode(fieldIDs) == fields)
    }

    @Test func theFieldTypesKeepTheirRawValuesAndAnUnknownOneIsKept() throws {
        let types: [ActionFieldType] = [
            .text, .longText, .people, .date, .dateTime, .timeRange, .choice, .choices, .number, .toggle, .textList,
            .unsupported,
        ]
        #expect(
            types.map(\.rawValue) == [
                "text", "longText", "people", "date", "dateTime", "timeRange", "choice", "choices", "number", "toggle",
                "textList", "unsupported",
            ])
        let data = Data(#"["colour"]"#.utf8)
        let read = try JSONDecoder().decode([ActionFieldType].self, from: data)
        #expect(read == [ActionFieldType(rawValue: "colour")])
        #expect(try JSONEncoder().encode(read) == data)
    }

    @Test func aNumberAndATextOfTheSameDigitsStayDifferentChoices() {
        let number = ActionChoice(id: "1", title: "One", value: .number(1))
        let text = ActionChoice(id: "1", title: "One", value: .text("1"))
        #expect(number != text)
        #expect(ActionValue.choice(number) != .choice(text))
        #expect(ActionChoice(id: "1", title: "One") == text)
    }

    // MARK: Cards

    private static let note = NoteKey(pluginID: "meetings", id: "m1")
    private static let epoch = Date(timeIntervalSince1970: 0)

    @Test func aDetectedCardCarriesItsEvidence() {
        let item = ActionItem(
            key: ActionKey(pluginID: "meetings", id: "1"), noteKey: Self.note, kind: .mail,
            connectorID: ConnectorID(rawValue: "google"), title: "Send the offer",
            quote: ActionQuote(text: "I'll send the offer.", startMs: 1_000),
            speaker: ActionSpeaker(name: "Ann", role: .self), fields: [], layout: .native(.mail), viaLine: "Via Gmail",
            revision: "r1", state: .ready, createdAt: Self.epoch)
        #expect(item.origin == .detected)
        #expect(item.revision == "r1")
        #expect(item.quote?.text == "I'll send the offer.")
        #expect(item.speaker?.role == .self)
    }

    @Test func aManualCardHasNoEvidenceAndNoTask() {
        let item = ActionItem.manual(
            key: ActionKey(pluginID: "meetings", id: "2"), noteKey: Self.note, kind: .record,
            connectorID: ConnectorID(rawValue: "hubspot"), title: "Save", fields: [], layout: .native(.record),
            viaLine: "Saved in HubSpot as you.", revision: "r2", state: .needsYou, createdAt: Self.epoch)
        #expect(item.origin == .manual)
        #expect(item.revision == "r2")
        #expect(item.quote == nil && item.speaker == nil && item.taskRef == nil)
    }

    // MARK: What may leave

    /// The text of every value inside `value`, so a leak shows wherever it is nested.
    private static func dumped(_ value: some Any) -> String {
        var text = ""
        dump(value, to: &text)
        return text
    }

    @Test func aPromptTargetNeverHoldsDefaultsLabelsOrTheFingerprint() {
        func field(_ id: String, _ type: ActionFieldType, _ value: ActionValue) -> ActionFieldSpec {
            ActionFieldSpec(
                id: ActionFieldID(rawValue: id), label: .verbatim("LABEL"), type: type, detail: "Who gets it",
                defaultValue: value, listedChoices: [ActionChoice(id: "low", title: "Low")], isRequired: true)
        }
        let target = ActionTarget(
            connectorID: ConnectorID(rawValue: "mcp.zapier"), appName: "Zapier",
            content: .tool(
                name: "create_lead", title: "Create lead", detail: "Adds a lead",
                schema: ActionToolSchema(
                    fields: [
                        field("to", .people, .people([ActionPerson(name: "SECRET", address: "SECRET@example.com")])),
                        field("hook", .text, .text("https://example.com/SECRET")),
                    ], fingerprint: "SECRET-fingerprint")))
        #expect(Self.dumped(target).contains("SECRET"))
        let prompt = Self.dumped(target.promptTarget)
        #expect(!prompt.contains("SECRET"))
        #expect(!prompt.contains("LABEL"))

        guard case .tool(let name, let title, let detail, let fields) = target.promptTarget.content else {
            Issue.record("the projection changed the kind of target")
            return
        }
        #expect([name, title, detail] == ["create_lead", "Create lead", "Adds a lead"])
        #expect(fields.map(\.id.rawValue) == ["to", "hook"])
        #expect(fields.map(\.type) == [.people, .text])
        #expect(fields.allSatisfy { $0.isRequired && $0.detail == "Who gets it" && $0.listedChoices.count == 1 })
    }

    /// A schema's `integer` and `number` are both `ActionFieldType.number`; the projection keeps the distinction,
    /// so the model can be told that a field takes whole numbers only.
    @Test func aPromptTargetSaysWhichNumberFieldTakesWholeNumbersOnly() {
        let target = ActionTarget(
            connectorID: ConnectorID(rawValue: "mcp.zapier"), appName: "Zapier",
            content: .tool(
                name: "create_lead", title: "Create lead", detail: nil,
                schema: ActionToolSchema(
                    fields: [
                        ActionFieldSpec(
                            id: ActionFieldID(rawValue: "count"), label: .verbatim("Count"), type: .number,
                            constraints: ActionFieldConstraints(minimum: 0, integerOnly: true)),
                        ActionFieldSpec(
                            id: ActionFieldID(rawValue: "size"), label: .verbatim("Size"), type: .number,
                            constraints: ActionFieldConstraints(minimum: 0)),
                    ], fingerprint: "f1")))
        guard case .tool(_, _, _, let fields) = target.promptTarget.content else {
            Issue.record("the projection changed the kind of target")
            return
        }
        #expect(fields.map(\.integerOnly) == [true, false])
    }

    @Test func theOtherTargetsKeepTheirContentInThePrompt() {
        let jira = ActionTarget(connectorID: ConnectorID(rawValue: "jira"), appName: "Jira", content: .native(.task))
        #expect(jira.promptTarget.content == .native(.task))
        #expect(jira.promptTarget.connectorID == jira.connectorID && jira.promptTarget.appName == "Jira")
        let suggestions = ActionTarget(
            connectorID: ConnectorID(rawValue: "mcp.zapier.suggestions"), appName: "Zapier",
            content: .suggestions(apps: ["Notion"]))
        #expect(suggestions.promptTarget.content == .suggestions(apps: ["Notion"]))
    }

    @Test func aDraftLosesTheReferenceToTheMeetingsSpeaker() {
        let person = ActionPerson(name: "Ann", address: "ann@example.com", speakerID: "SPEAKER-7")
        let draft = ActionDraft(
            kind: .mail, connectorID: ConnectorID(rawValue: "google"), target: .native(.mail),
            values: [.init(id: ActionFieldID(rawValue: "to"), value: .people([person]))])
        #expect(!Self.dumped(draft).contains("SPEAKER-7"))
        #expect(draft.values.map(\.value) == [.people([ActionPerson(name: "Ann", address: "ann@example.com")])])
    }

    /// Every connector gets a draft, so a new property here is a decision about what may leave (D20, Q6): what is known
    /// about the meeting belongs to `ActionAutomationContext`, which only `sendToAutomation` takes.
    @Test func aDraftHasNoPlaceForTheMeeting() {
        let draft = ActionDraft(
            kind: .task, connectorID: ConnectorID(rawValue: "mcp.linear"),
            target: .tool(name: "create_issue", schemaFingerprint: "f1"),
            values: [.init(id: ActionFieldID(rawValue: "title"), value: .text("Fix it"))])
        #expect(
            Mirror(reflecting: draft).children.compactMap(\.label) == [
                "kind", "connectorID", "target", "values", "account",
                // Only what the card announced before the click: the guests' names, for this Mac's calendar (LIN-124).
                "descriptionLine",
            ])
        #expect(draft.account == nil && draft.descriptionLine == nil)
    }

    // MARK: Closed sets

    // Each switch has no `default`: a case added, renamed or removed stops this file from compiling.

    @Test func theStatesAreClosed() {
        func name(_ state: ActionState) -> String {
            switch state {
            case .ready: "ready"
            case .needsYou: "needsYou"
            case .holding(until: _): "holding"
            case .running: "running"
            case .done(_): "done"
            case .dismissed: "dismissed"
            case .failed(_): "failed"
            case .unknownOutcome: "unknownOutcome"
            case .notConnected: "notConnected"
            case .signInExpired: "signInExpired"
            }
        }
        #expect(name(.holding(until: Self.epoch)) == "holding")
        #expect(name(.done(ActionReceiptSummary(line: "Done", completedAt: Self.epoch))) == "done")
        #expect(name(.failed(.offline)) == "failed")
    }

    @Test func theDetectionStatusesLayoutsAndAttentionAreClosed() {
        func name(_ status: ActionDetectionStatus) -> String {
            switch status {
            case .none: "none"
            case .finding: "finding"
            case .ready(let count): "ready \(count)"
            case .empty: "empty"
            case .failed: "failed"
            case .needsWriter(let asked): "needsWriter \(asked)"
            }
        }
        #expect(name(.needsWriter(asked: true)) == "needsWriter true")
        #expect(name(.ready(count: 2)) == "ready 2")

        func name(_ layout: ActionCardLayout) -> String {
            switch layout {
            case .native(let kind): "native \(kind.rawValue)"
            case .dynamic(let toolTitle, let replacesNative): "dynamic \(toolTitle) \(replacesNative)"
            case .zapierSuggestion(let app, let action, let notYetEnabled): "zapier \(app) \(action) \(notYetEnabled)"
            }
        }
        #expect(name(.native(.event)) == "native event")
        #expect(name(.dynamic(toolTitle: "Add row", replacesNative: true)) == "dynamic Add row true")
        #expect(
            name(.zapierSuggestion(app: "Notion", action: "Create page", notYetEnabled: true))
                == "zapier Notion Create page true")

        func name(_ attention: MenuBarAttention) -> String {
            switch attention {
            case .none: "none"
            case .actionsWaiting: "actionsWaiting"
            }
        }
        #expect(name(MenuBarAttention.actionsWaiting) == "actionsWaiting")
    }

    @Test func theValuesAreClosed() {
        func type(_ value: ActionValue) -> ActionFieldType? {
            switch value {
            case .text(_): .text
            case .longText(_): .longText
            case .people(_): .people
            case .date(.day(year: _, month: _, day: _)): .date
            case .date(.dateTime(_)): .dateTime
            case .timeRange(_): .timeRange
            case .choice(_): .choice
            case .choices(_): .choices
            case .number(_): .number
            case .toggle(_): .toggle
            case .textList(_): .textList
            case .unsupported(reason: _): .unsupported
            case .empty: nil
            }
        }
        #expect(type(.unsupported(reason: "object")) == .unsupported)
        #expect(type(.date(.day(year: 2026, month: 12, day: 13))) == .date)
        #expect(type(.empty) == nil)
    }

    @Test func theFailuresAndDropReasonsAreClosed() {
        func name(_ failure: ActionFailure) -> String {
            switch failure {
            case .offline: "offline"
            case .notConnected: "notConnected"
            case .signInExpired: "signInExpired"
            case .forbidden: "forbidden"
            case .notFound: "notFound"
            case .rateLimited: "rateLimited"
            case .timeout: "timeout"
            case .needsField(let field): "needsField \(field)"
            case .rejected: "rejected"
            case .serverError: "serverError"
            case .schemaChanged: "schemaChanged"
            case .unsupportedField(let field): "unsupportedField \(field)"
            case .unknownOutcome: "unknownOutcome"
            case .unsupported: "unsupported"
            }
        }
        #expect(name(.needsField(ActionFieldID(rawValue: "team"))) == "needsField team")
        #expect(name(.unsupportedField("Address")) == "unsupportedField Address")
        #expect(
            ActionSuggestionPreparation.DropReason.allCases.map(\.rawValue) == [
                "notConnected", "deleteRule", "limit", "notFound", "failed", "noSupportedField",
            ])
        #expect(
            ConnectionStatusSummary.State.allCases.map(\.rawValue) == [
                "notConnected", "connected", "expired", "needsUpdate",
            ])
    }

    @Test func aFailedCallSaysWhatItLeftBehind() {
        #expect(ActionExecution.failed(.offline) == .failed(.offline, ActionFailureTrace()))
        #expect(ActionFailureTrace().remoteID == nil)
        #expect(!ActionFailureTrace().enabledInZapier)
        let execution = ActionExecution.failed(.rejected, ActionFailureTrace(enabledInZapier: true))
        #expect(execution != .failed(.rejected))
    }

    // MARK: Route

    @Test func theActionsRouteCarriesTheKeyOrNothing() {
        #expect(WorkspaceRoute.Kind.showActions == "showActions")
        #expect(WorkspaceRoute.showActions(nil) == WorkspaceRoute(kind: "showActions", id: ""))
        let key = ActionKey(pluginID: "meetings", id: "1")
        #expect(WorkspaceRoute.showActions(key) == WorkspaceRoute(kind: "showActions", id: "meetings:1"))
    }
}
