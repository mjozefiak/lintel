import Foundation
import LintelConnectors
import LintelKit
import Synchronization

/// The connected apps as plugins see them (`PluginContext.connectors`): finds the connector of a draft and turns its
/// answer into the contract's. No plugin knows a connector's type.
nonisolated struct ConnectorHub: ActionConnectors {
    /// The "Trial connections" page reads its apps and their environment from here.
    let registry: ConnectorRegistry
    /// The shell's plain change signal; nothing about languages.
    private let connectionChanges = SpeechLanguageChangeHub()
    /// What each app's connection was when the hub last looked.
    private let lastStatuses = LastStatuses()

    init(registry: ConnectorRegistry) {
        self.registry = registry
    }

    /// The user's mail app and calendar, Linear once it is released (`LinearRelease`), and in a trial build the apps on
    /// trial. What a trial's apps may reach is `TrialAdmission`'s to say.
    static func live(
        keychain: any KeychainClient = SystemKeychainClient(), includesTrialApps: Bool = false,
        invitationsRoot: URL? = nil
    ) -> ConnectorHub {
        let invitations = invitationsRoot.map { InvitationFolder(root: $0) } ?? InvitationFolder()
        Task { await invitations.resumeDeletions() }
        return ConnectorHub(
            registry: ConnectorRegistry(
                environment: ConnectorEnvironment(
                    mail: SystemMailComposer(), calendar: EventKitCalendarStore(), invitations: invitations,
                    network: .live(keychain: keychain, trial: includesTrialApps)),
                includesTrialApps: includesTrialApps))
    }

    /// Whether this run writes to Linear's test team only (a trial build), known before anything is connected.
    var writesOnlyToTestTeam: Bool { registry.environment?.network.writesOnlyToTestTeam ?? false }

    /// What a new card may be. A card made before keeps its connector, whatever this answers now.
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
        return Self.withoutReplacedDrafts(result)
    }

    /// While a Google account is connected, a new email or event goes to it, not to the drafts of this Mac, for the
    /// kinds its permissions cover. Detection would otherwise have two apps for one thing and might pick the draft.
    private static func withoutReplacedDrafts(_ targets: [ActionTarget]) -> [ActionTarget] {
        let google = targets.filter { $0.connectorID == GoogleConnector.descriptor.id }.map(\.content)
        let drafts = [MailDraftConnector.descriptor.id, CalendarOnThisMacConnector.descriptor.id]
        return targets.filter { !(drafts.contains($0.connectorID) && google.contains($0.content)) }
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
        // Never from another account than the card's, also for an app that would not check that itself; an account of
        // another app is none this one could send from.
        if let account = draft.account {
            guard account.connectorID == draft.connectorID else { return .failed(.notConnected) }
            if case .connected(let current) = await currentStatus(of: connector), current?.address != account.address {
                return .failed(.notConnected)
            }
        }
        let execution = await run(draft, in: connector, context: context)
        guard case .done(var receipt) = execution, descriptor.needsInvitationDraft(draft) else { return execution }
        if case .done = await openDraft(draft) { return execution }
        receipt.invitationMissing = true
        return .done(receipt)
    }

    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
        try await revert(kind: kind, connector: connector, remoteID: remoteID, account: nil)
    }

    func revert(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async throws(ActionFailure) {
        switch await removeUnlessChanged(kind: kind, connector: connector, remoteID: remoteID, account: account) {
        case .removed: return
        case .changedSince: throw .rejected
        case .failed(let failure): throw failure
        }
    }

    func removeUnlessChanged(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async -> ActionRemoval {
        guard let connector = registry[connector] else { return .failed(.notConnected) }
        let descriptor = type(of: connector).descriptor
        guard descriptor.kinds.contains(kind) else { return .failed(.unsupported) }
        if let account {
            switch await currentStatus(of: connector) {
            case .connected(let current) where current?.address == account: break
            case .expired: return .failed(.signInExpired)
            default: return .failed(.notConnected)
            }
        }
        do throws(ConnectorError) {
            try await connector.revert(remoteID: remoteID, kind: kind)
            ConnectorLog.reverted(descriptor)
            return .removed
        } catch {
            ConnectorLog.failed(descriptor, error)
            return error == .changedSince ? .changedSince : .failed(error.failure)
        }
    }

    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        guard let connector = registry[connector] else { return ConnectionStatusSummary(state: .notConnected) }
        let descriptor = type(of: connector).descriptor
        let name = String(localized: descriptor.copy.name)
        var summary =
            switch await currentStatus(of: connector) {
            case .notConnected:
                ConnectionStatusSummary(
                    state: .notConnected, appName: name,
                    needsSystemSettings: await connector.needsSystemSettings())
            case .connected(let account): ConnectionStatusSummary(state: .connected, appName: name, account: account)
            case .expired: ConnectionStatusSummary(state: .expired, appName: name)
            case .needsUpdate: ConnectionStatusSummary(state: .needsUpdate, appName: name)
            }
        summary.appURL = await connector.appLink()
        summary.sentNote = descriptor.copy.via
        summary.ownTaskNote = descriptor.copy.viaOwnTask
        return summary
    }

    /// Linear's records only: it is the one app of an ordinary build that writes such records down.
    func eraseCreatedRecords() async throws {
        try registry.environment?.ledger.erase(for: LinearConnector.descriptor.id)
    }

    func changes() -> AsyncStream<Void> { connectionChanges.makeStream() }

    /// Something a card is drawn from changed without any connection changing.
    func announceChange() { connectionChanges.notify() }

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

    // No connector has webhooks or suggestions yet.
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        .failed(.notConnected)
    }
    /// The first connected account that may send email. An account whose permissions leave email out is none, and
    /// neither is the mail app of this Mac, which only opens drafts.
    func preferredMailAccount() async -> ActionAccount? {
        for connector in registry.connectors {
            let descriptor = type(of: connector).descriptor
            guard descriptor.id != MailDraftConnector.descriptor.id, descriptor.kinds.contains(.mail),
                case .connected(let account?) = await currentStatus(of: connector),
                let contents = try? await connector.targets(), contents.contains(.native(.mail))
            else { continue }
            return account
        }
        return nil
    }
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
