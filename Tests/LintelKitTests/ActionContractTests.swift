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
    struct NoSuchAction: Error {}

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
    func approve(_ key: ActionKey) async throws -> ActionState { throw NoSuchAction() }
    func undo(_ key: ActionKey) async throws {}
    func dismiss(_ key: ActionKey) async throws {}
    func restore(_ key: ActionKey) async throws {}
    func openAsDraft(_ key: ActionKey) async throws {}
    func copyText(_ key: ActionKey) async throws {}
    func sendToAutomation(_ key: ActionKey, webhook: String) async throws -> ActionState { .notConnected }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw NoSuchAction()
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

    /// `TestContext.make` does not pass the three values, so these are the defaults of `PluginContext.init`.
    @MainActor @Test func aContextWithoutAHostHasNoActionsAndNothingConnected() async {
        let context = TestContext.make()
        #expect(context.actionSources().isEmpty)
        #expect(context.connectors is NoConnectors)
        context.setMenuBarAttention(.actionsWaiting)
        context.setMenuBarAttention(.none)
    }

    @MainActor @Test func aContextKeepsWhatTheHostGivesIt() {
        let seen = Mutex<[MenuBarAttention]>([])
        let context = PluginContext(
            storageDirectory: FileManager.default.temporaryDirectory.appending(path: "lintel-kit-tests"),
            settings: PluginSettings(pluginID: "host", store: TestContext.MemorySettings()),
            usage: TestContext.NoUsage(), logger: .init(subsystem: "com.lintelapp.tests", category: "kit"),
            keychain: TestContext.NoKeychain(), pasteboard: TestContext.NoPasteboard(),
            events: TestContext.NoEvents(), workspace: TestContext.NoWorkspace(),
            permissions: TestContext.NoPermissions(), clock: ContinuousClock(),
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
        #expect(try JSONDecoder().decode([ActionFieldType].self, from: data) == [ActionFieldType(rawValue: "colour")])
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
            state: .ready, createdAt: Self.epoch)
        #expect(item.origin == .detected)
        #expect(item.quote?.text == "I'll send the offer.")
        #expect(item.speaker?.role == .self)
    }

    @Test func aManualCardHasNoEvidenceAndNoTask() {
        let item = ActionItem.manual(
            key: ActionKey(pluginID: "meetings", id: "2"), noteKey: Self.note, kind: .record,
            connectorID: ConnectorID(rawValue: "hubspot"), title: "Save", fields: [], layout: .native(.record),
            viaLine: "Saved in HubSpot as you.", state: .needsYou, createdAt: Self.epoch)
        #expect(item.origin == .manual)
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
            ])
        #expect(draft.account == nil)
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
