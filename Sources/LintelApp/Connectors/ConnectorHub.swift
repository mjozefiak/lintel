import Foundation
import LintelConnectors
import LintelKit
import Synchronization

/// The connected apps as plugins see them (`PluginContext.connectors`): finds the connector of a draft and turns its
/// answer into the contract's. No plugin knows a connector's type.
nonisolated struct ConnectorHub: ActionConnectors {
    private let registry: ConnectorRegistry
    /// The shell's plain change signal; nothing about languages.
    private let connectionChanges = SpeechLanguageChangeHub()
    /// What each app's connection was when the hub last looked.
    private let lastStatuses = LastStatuses()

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
            guard case .connected = await currentStatus(of: connector), let contents = try? await connector.targets()
            else {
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
        return type(of: connector).descriptor.hold.duration
    }

    /// An app that cannot invite gets the event, and the invitation then opens as an email draft. A draft that does
    /// not open changes nothing about the answer: the event exists, and a retry would add it twice.
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        guard let connector = registry[draft.connectorID] else { return .failed(.notConnected) }
        let descriptor = type(of: connector).descriptor
        guard descriptor.kinds.contains(draft.kind) else { return .failed(.unsupported) }
        let execution = await run(draft, in: connector, context: context)
        guard case .done(var receipt) = execution, descriptor.needsInvitationDraft(draft) else { return execution }
        if case .done = await openDraft(draft) { return execution }
        receipt.invitationMissing = true
        return .done(receipt)
    }

    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
        guard let connector = registry[connector] else { throw .notConnected }
        let descriptor = type(of: connector).descriptor
        guard descriptor.kinds.contains(kind) else { throw .unsupported }
        do {
            try await connector.revert(remoteID: remoteID, kind: kind)
            ConnectorLog.reverted(descriptor)
        } catch {
            ConnectorLog.failed(descriptor, error)
            throw error.failure
        }
    }

    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        guard let connector = registry[connector] else { return ConnectionStatusSummary(state: .notConnected) }
        let name = String(localized: type(of: connector).descriptor.copy.name)
        return switch await currentStatus(of: connector) {
        case .notConnected: ConnectionStatusSummary(state: .notConnected, appName: name)
        case .connected(let account): ConnectionStatusSummary(state: .connected, appName: name, account: account)
        case .expired: ConnectionStatusSummary(state: .expired, appName: name)
        case .needsUpdate: ConnectionStatusSummary(state: .needsUpdate, appName: name)
        }
    }

    func changes() -> AsyncStream<Void> { connectionChanges.makeStream() }

    /// Looks at every app's connection again. A permission is changed in System Settings, not through Lintel, so the
    /// app calls this each time it becomes active.
    func refreshConnections() async {
        for connector in registry.connectors { _ = await currentStatus(of: connector) }
    }

    /// Every look at a connection goes through here, so a change the hub sees is announced, whoever asked. Reads
    /// overlap and none waits for another, so a slow one holds nothing up; its answer is dropped when it is late.
    private func currentStatus(of connector: any Connector) async -> ConnectionStatus {
        let read = lastStatuses.begin()
        let answer = await connector.status()
        let kept = lastStatuses.keep(answer, from: read, of: type(of: connector).descriptor.id)
        if kept.changed { connectionChanges.notify() }
        return kept.status
    }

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
        // The kind and a native target say the same thing twice. An email with an event as its target would open an
        // invitation, so a draft that disagrees with itself reaches no app.
        if case .native(let native) = draft.target, native != draft.kind { return .failed(.unsupported) }
        let descriptor = type(of: connector).descriptor
        _ = await currentStatus(of: connector)
        let execution: ActionExecution
        do {
            execution = .done(try await connector.execute(draft, context: context))
            ConnectorLog.executed(descriptor)
        } catch {
            execution = .failed(error.failure)
            ConnectorLog.failed(descriptor, error)
        }
        // The first approve can end with the user refusing access.
        _ = await currentStatus(of: connector)
        return execution
    }
}

/// Shared by the copies of the hub.
private nonisolated final class LastStatuses: Sendable {
    private struct State {
        /// The reads started so far; each one's number is its place among them.
        var reads = 0
        var kept: [ConnectorID: (read: Int, status: ConnectionStatus)] = [:]
    }

    private let state = Mutex(State())

    /// The number of a read that starts now.
    func begin() -> Int {
        state.withLock {
            $0.reads += 1
            return $0.reads
        }
    }

    /// Keeps the answer of a read, unless one that started later has answered already: then that newer status is given
    /// back instead. `changed` is `true` when the kept status differs from the one before; the first answer about an app
    /// is not a change.
    func keep(
        _ status: ConnectionStatus, from read: Int, of connector: ConnectorID
    ) -> (status: ConnectionStatus, changed: Bool) {
        state.withLock {
            let before = $0.kept[connector]
            if let before, before.read > read { return (before.status, false) }
            $0.kept[connector] = (read, status)
            return (status, before != nil && before?.status != status)
        }
    }
}
