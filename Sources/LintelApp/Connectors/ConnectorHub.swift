import Foundation
import LintelConnectors
import LintelKit

/// The connected apps as plugins see them (`PluginContext.connectors`): finds the connector of a draft and turns its
/// answer into the contract's. No plugin knows a connector's type.
nonisolated struct ConnectorHub: ActionConnectors {
    private let registry: ConnectorRegistry
    /// The shell's plain change signal; nothing about languages.
    private let connectionChanges = SpeechLanguageChangeHub()

    init(registry: ConnectorRegistry) {
        self.registry = registry
    }

    /// The user's mail app and calendar.
    static func live() -> ConnectorHub {
        let invitations = InvitationFolder()
        Task { await invitations.resumeDeletions() }
        return ConnectorHub(
            registry: ConnectorRegistry(
                environment: ConnectorEnvironment(
                    mail: SystemMailComposer(), calendar: EventKitCalendarStore(), invitations: invitations)))
    }

    func targets() async -> [ActionTarget] {
        var result: [ActionTarget] = []
        for connector in registry.connectors {
            guard case .connected = await connector.status(), let contents = try? await connector.targets() else {
                continue
            }
            let descriptor = type(of: connector).descriptor
            let name = String(localized: descriptor.copy.name)
            result += contents.map { ActionTarget(connectorID: descriptor.id, appName: name, content: $0) }
        }
        return result
    }

    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] {
        registry[connector]?.fieldSpecs(for: .native(kind)) ?? []
    }

    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] {
        guard let connector = registry[request.connectorID] else { throw .notConnected }
        do {
            return try await connector.choices(request)
        } catch {
            throw error.failure
        }
    }

    /// An automation is asked about first: it holds also for a card whose app Lintel does not know. Without one the
    /// answer is `nil` for an unknown app, too: `execute` refuses its draft, so there is nothing to wait for.
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        if automation != nil { return HoldPolicy.automation }
        guard let connector = registry[draft.connectorID] else { return nil }
        return type(of: connector).descriptor.hold.duration(for: draft)
    }

    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        guard let connector = registry[draft.connectorID] else { return .failed(.notConnected) }
        guard type(of: connector).descriptor.kinds.contains(draft.kind) else { return .failed(.unsupported) }
        return await run(draft, in: connector, context: context)
    }

    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        guard let connector = registry[connector] else { return ConnectionStatusSummary(state: .notConnected) }
        let name = String(localized: type(of: connector).descriptor.copy.name)
        return switch await connector.status() {
        case .notConnected: ConnectionStatusSummary(state: .notConnected, appName: name)
        case .connected(let account): ConnectionStatusSummary(state: .connected, appName: name, account: account)
        case .expired: ConnectionStatusSummary(state: .expired, appName: name)
        case .needsUpdate: ConnectionStatusSummary(state: .needsUpdate, appName: name)
        }
    }

    func changes() -> AsyncStream<Void> { connectionChanges.makeStream() }

    /// Every app's email and event can be opened as a draft: the mail app gets it, not the app of the card. It gets an
    /// empty context, so opening a draft never turns anything on.
    func openDraft(_ draft: ActionDraft) async -> ActionExecution {
        guard let connector = registry[MailDraftConnector.descriptor.id] else { return .failed(.notConnected) }
        return await run(draft, in: connector, context: ActionExecutionContext())
    }

    // No connector has webhooks, a mail account or suggestions yet.
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        .failed(.notConnected)
    }
    func preferredMailAccount() async -> ActionAccount? { nil }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notConnected)
    }

    private func run(
        _ draft: ActionDraft, in connector: any Connector, context: ActionExecutionContext
    ) async -> ActionExecution {
        let descriptor = type(of: connector).descriptor
        let before = await connector.status()
        let execution: ActionExecution
        do {
            execution = .done(try await connector.execute(draft, context: context))
            ConnectorLog.executed(descriptor)
        } catch {
            execution = .failed(error.failure)
            ConnectorLog.failed(descriptor, error)
        }
        // The first approve can end with the user refusing access.
        if await connector.status() != before { connectionChanges.notify() }
        return execution
    }
}
