import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import LintelKit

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

/// The smallest source: it proves the protocol can be implemented outside `LintelKit` with plain values.
private struct ScriptedActions: ActionSource {
    var pluginID: PluginID = "meetings"
    let detectorName = "This Mac"

    func actions(for note: NoteKey) async throws -> [ActionItem] { [] }
    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] { [] }
    func waitingCount() async -> Int { 0 }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws {}
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws {}
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws {}
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }
    func approve(_ key: ActionKey) async throws -> ActionState { throw ActionSourceError.notFound }
    func undo(_ key: ActionKey) async throws {}
    func dismiss(_ key: ActionKey) async throws {}
    func restore(_ key: ActionKey) async throws {}
    func openAsDraft(_ key: ActionKey) async throws {}
    func copyText(_ key: ActionKey) async throws {}
    func sendToAutomation(_ key: ActionKey, webhook: String) async throws -> ActionState { .notConnected }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw ActionSourceError.notFound
    }
    func markSeen(_ note: NoteKey) async {}
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { .none }
    func retryDetection(for note: NoteKey) async throws {}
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

    @MainActor @Test func aContextWithoutAHostHasNoActionsAndNothingConnected() async {
        let context = TestContext.make()
        #expect(context.actionSources().isEmpty)
        #expect(context.connectors is NoConnectors)
        context.setMenuBarAttention(.actionsWaiting)
        context.setMenuBarAttention(.none)
    }

    @MainActor @Test func aContextKeepsWhatTheHostGivesIt() {
        let seen = Mutex<[MenuBarAttention]>([])
        let context = TestContext.make(
            actionSources: { [ScriptedActions()] },
            setMenuBarAttention: { attention in seen.withLock { $0.append(attention) } })
        #expect(context.actionSources().count == 1)
        context.setMenuBarAttention(.actionsWaiting)
        #expect(seen.withLock { $0 } == [.actionsWaiting])
    }

    // MARK: NoConnectors

    @Test func nothingIsEverSentWithoutConnectors() async {
        let connectors: any ActionConnectors = NoConnectors()
        let draft = ActionDraft(
            kind: .mail, connectorID: ConnectorID(rawValue: "google"), target: .native(.mail), values: [])
        #expect(await connectors.execute(draft) == .failed(.notConnected))
        #expect(await connectors.sendToAutomation(draft, automation: "hook") == .failed(.notConnected))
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
        await #expect(throws: ActionFailure.notConnected) {
            try await connectors.choices(connector: google, field: ActionFieldID(rawValue: "to"), query: "a")
        }
        var changes = 0
        for await _ in connectors.changes() { changes += 1 }
        #expect(changes == 0)
    }

    // MARK: ActionKey

    @Test func anActionKeyRoundTrips() throws {
        let key = ActionKey(pluginID: "meetings", id: "a:b")
        #expect(key.rawValue == "meetings:a:b")
        #expect(key.pluginID == "meetings")
        #expect(key.id == "a:b")
        #expect(ActionKey(rawValue: key.rawValue) == key)
        let decoded = try JSONDecoder().decode([ActionKey].self, from: JSONEncoder().encode([key]))
        #expect(decoded == [key])
    }

    @Test(arguments: ["", "meetings", ":id", "meetings:"])
    func aMalformedActionKeyIsRefused(_ raw: String) throws {
        #expect(ActionKey(rawValue: raw) == nil)
        let data = try JSONEncoder().encode([raw])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([ActionKey].self, from: data) }
    }

    // MARK: Sets and values

    @Test func theKindsKeepTheirRawValuesAndAnUnknownOneIsKept() throws {
        let kinds: [ActionKind] = [.mail, .event, .task, .record, .message, .tool]
        #expect(kinds.map(\.rawValue) == ["mail", "event", "task", "record", "message", "tool"])
        let data = Data(#"["somethingNew"]"#.utf8)
        #expect(try JSONDecoder().decode([ActionKind].self, from: data) == [ActionKind(rawValue: "somethingNew")])
    }

    @Test func theStoredClosedSetsKeepTheirRawValues() {
        #expect(ActionOrigin.allCases.map(\.rawValue) == ["detected", "manual"])
        #expect(ActionSpeaker.Role.allCases.map(\.rawValue) == ["self", "other", "unsure"])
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

    @Test func aDraftCarriesNothingAboutTheMeetingUnlessAsked() {
        let draft = ActionDraft(
            kind: .task, connectorID: ConnectorID(rawValue: "mcp.linear"),
            target: .tool(name: "create_issue", schemaFingerprint: "f1"),
            values: [.init(id: ActionFieldID(rawValue: "title"), value: .text("Fix it"))])
        #expect(draft.automationContext == nil)
        #expect(draft.account == nil)
    }

    @Test func aManualCardNeedsNoQuoteAndNoSpeaker() {
        let item = ActionItem(
            key: ActionKey(pluginID: "meetings", id: "1"), noteKey: NoteKey(pluginID: "meetings", id: "m1"),
            kind: .record, origin: .manual, connectorID: ConnectorID(rawValue: "hubspot"), title: "Save",
            layout: .native(.record), createdAt: Date(timeIntervalSince1970: 0))
        #expect(item.quote == nil && item.speaker == nil)
        #expect(item.state == .ready)
        #expect(!item.isEdited)
        #expect(item.chosenAccountID == nil)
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
