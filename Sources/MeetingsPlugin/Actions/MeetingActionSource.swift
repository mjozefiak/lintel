import Foundation
import LintelKit

/// Why a `MeetingActionSource` call changed nothing. Content-free, like everything this source throws.
enum MeetingActionSourceError: Error, Equatable {
    /// The library is closed, unavailable or could not be read or written.
    case storeUnavailable
    /// A newer Lintel migrated the library: its actions are shown and never changed.
    case readOnly
    /// The key is not `meetings:<uuid>`, or the value, the owner or the account is none the card offers.
    case invalidArgument
    case notFound
    /// What was approved, or is finished, stays as it is.
    case notEditable
    /// It cannot be done now, or not in this version.
    case unavailable
}

/// The meetings' post-meeting actions for the Notes section (spec `2026-12-09-post-meeting-actions`, step 1.5): **read
/// and edit only**. Nothing leaves Lintel through it: `approve` and `sendToAutomation` answer `notConnected`, and it
/// asks `ActionConnectors` only for what a card is drawn from, never to send, hold, open or look up anything.
///
/// Reads follow the open library, like `MeetingNoteSource`, and run off the main actor. No title, quote, name or field
/// value is logged or put in an error.
final class MeetingActionSource: ActionSource {
    /// The most cards of one inbox page.
    static let maxPageSize = 200

    let pluginID: PluginID = MeetingLibraryPresentation.pluginID
    private let library: MeetingsLibrary
    private let settings: MeetingsSettings
    private let connectors: any ActionConnectors
    private let board: ActionsBoard
    private let hub: NoteChangeHub
    private let retry: @MainActor @Sendable (Int64) async -> Bool
    private let changed: @Sendable () -> Void
    private let now: @Sendable () -> Date

    init(
        library: MeetingsLibrary, settings: MeetingsSettings, connectors: any ActionConnectors, board: ActionsBoard,
        hub: NoteChangeHub, retry: @escaping @MainActor @Sendable (Int64) async -> Bool,
        changed: @escaping @Sendable () -> Void, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.settings = settings
        self.connectors = connectors
        self.board = board
        self.hub = hub
        self.retry = retry
        self.changed = changed
        self.now = now
    }

    /// The writer of the notes finds the actions too (D8).
    var detectorName: String {
        settings.notesProviderSelection.flatMap { ProviderMark.shortName(of: $0.provider.rawValue) }
            ?? String(
                localized: "This Mac", comment: "Settings → Dictation, Tidy up with: the built-in model on this Mac")
    }

    // MARK: Reading

    func actions(for note: NoteKey) async throws -> [ActionItem] {
        let uuid = try uuid(of: note)
        return await cards(
            try await Self.perform(in: openStore) { store in
                guard let id = try store.meetingID(uuid: uuid) else { throw MeetingActionSourceError.notFound }
                return try Self.loaded(try store.actions(meetingID: id), in: store)
            })
    }

    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] {
        let last = try after.map(uuid(of:))
        let size = min(max(0, limit), Self.maxPageSize)
        return await cards(
            try await Self.perform(in: openStore) { store in
                try Self.loaded(try store.actionInbox(after: last, limit: size), in: store)
            })
    }

    func waitingCount() async -> Int {
        (try? await Self.perform(in: openStore) { try $0.waitingActionCount() }) ?? 0
    }

    func changes() -> AsyncStream<Void> { hub.makeStream() }

    /// Why the card asks, where its fields do not say (`ActionAskReason`): from the stored flag, so it is the same after
    /// every read, until the user answers. `nil` for a card with nothing to say, and for one that is past asking. Not
    /// part of `ActionSource`, and the Notes section sees a plugin only through that protocol (`PluginContext.actionSources`):
    /// no screen can ask for the reason before `LintelKit` gets an additive field for it (a follow-up, not this PR).
    func askReason(of key: ActionKey) async throws -> ActionAskReason? { try await card(key).askReason }

    /// The user confirms the promise a reported withdrawal took back, as the card shows it. It asks no more about that;
    /// the card is `ready` when nothing else is missing, and stays `needsYou` when something is. `unavailable` for a
    /// card that has no such question. Nothing calls it before the screen that offers it is built (LIN-58).
    @discardableResult
    func confirmReportedWithdrawal(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, answersReportedWithdrawal: true) { _, reason in
            guard reason == .withdrawalReported else { throw MeetingActionSourceError.unavailable }
        } write: { _ in
            true
        }
    }

    /// The user says the card may go although Lintel adds no file to it (assumption of 2026-12-23). It asks no more
    /// about that; what else it asks stays. No other change answers it. `unavailable` for a card with no such question.
    /// Nothing calls it before the screen that offers it is built (LIN-58); "Open as Draft" needs no answer.
    @discardableResult
    func confirmNeededFile(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, answersReportedWithdrawal: false, changesCard: false) { _, reason in
            guard reason == .fileNeeded else { throw MeetingActionSourceError.unavailable }
        } write: { card in
            try card.confirmNeededFile()
        }
    }

    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus {
        guard let uuid = try? uuid(of: note) else { return .none }
        return board.status(of: uuid)
    }

    // MARK: Editing

    @discardableResult
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        try await change(key, answersReportedWithdrawal: true) { item, _ in
            guard let target = item.fields.first(where: { $0.id == field }), target.isEditable, target.accepts(value)
            else { throw MeetingActionSourceError.invalidArgument }
        } write: { card in
            try card.edit(field, to: value)
        }
    }

    @discardableResult
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem {
        try await change(key, answersReportedWithdrawal: true) { item, _ in
            // Only a speaker who is not certain has candidates.
            guard item.speaker?.candidates.contains(where: { $0.id == candidateID }) == true else {
                throw MeetingActionSourceError.invalidArgument
            }
        } write: { card in
            try card.chooseOwner(candidateID)
        }
    }

    @discardableResult
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem {
        // The account says nothing of the promise: picking it does not answer the question of a reported withdrawal.
        try await change(key, answersReportedWithdrawal: false) { item, _ in
            guard item.accountChoices.contains(where: { $0.id == accountID }) else {
                throw MeetingActionSourceError.invalidArgument
            }
        } write: { card in
            try card.chooseAccount(accountID)
        }
    }

    /// Only the entries the field lists itself. One that has to be looked up in the app is not asked for here.
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] {
        let card = try await card(key)
        guard let spec = card.specs.first(where: { $0.id == field }), !spec.listedChoices.isEmpty else {
            throw MeetingActionSourceError.unavailable
        }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty
            ? spec.listedChoices : spec.listedChoices.filter { $0.title.localizedStandardContains(words) }
    }

    func markSeen(_ note: NoteKey) async {
        guard let uuid = try? uuid(of: note) else { return }
        let date = now()
        let seen: Void? = try? await Self.perform(in: openStore) { store in
            guard let id = try store.meetingID(uuid: uuid) else { throw MeetingActionSourceError.notFound }
            try store.markActionsSeen(id, at: date)
        }
        if seen != nil { changed() }
    }

    func retryDetection(for note: NoteKey) async throws {
        let uuid = try uuid(of: note)
        let id = try await Self.perform(in: openStore) { try $0.meetingID(uuid: uuid) }
        guard let id else { throw MeetingActionSourceError.notFound }
        guard await retry(id) else { throw MeetingActionSourceError.unavailable }
    }

    // MARK: Not in this step

    /// Nothing is connected before Phase 2, so a click on the current card starts nothing, holds nothing and writes
    /// nothing.
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        try await answer(key, revision: revision)
    }

    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        try await answer(key, revision: revision)
    }

    /// Nothing goes to the mail app, so the card stays where it is.
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        try await card(key).item.state
    }

    func undo(_ key: ActionKey) async throws { throw MeetingActionSourceError.unavailable }
    func dismiss(_ key: ActionKey) async throws { throw MeetingActionSourceError.unavailable }
    func restore(_ key: ActionKey) async throws { throw MeetingActionSourceError.unavailable }
    func copyText(_ key: ActionKey) async throws { throw MeetingActionSourceError.unavailable }

    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw MeetingActionSourceError.unavailable
    }

    /// The rules of `ActionSource.approve` that come before anything is sent: a click on a card that has moved on, on
    /// one that is under way or finished, or on one that still asks something answers with its state.
    private func answer(_ key: ActionKey, revision: String) async throws -> ActionState {
        let item = try await card(key).item
        guard item.revision == revision else { return item.state }
        switch item.state {
        case .holding, .running, .done, .dismissed, .needsYou: return item.state
        case .ready, .failed, .unknownOutcome, .notConnected, .signInExpired: return .notConnected
        }
    }

    // MARK: Private

    private struct Card: Sendable {
        var item: ActionItem
        var specs: [ActionFieldSpec]
        var askReason: ActionAskReason?
    }

    private var openStore: MeetingsStore {
        get throws {
            guard let store = library.storeBox.withLock({ $0 }) else { throw MeetingActionSourceError.storeUnavailable }
            return store
        }
    }

    private func uuid(of key: NoteKey) throws -> String {
        guard key.pluginID == pluginID, !key.id.isEmpty else { throw MeetingActionSourceError.invalidArgument }
        return key.id
    }

    private func uuid(of key: ActionKey) throws -> String {
        guard key.pluginID == pluginID, !key.id.isEmpty else { throw MeetingActionSourceError.invalidArgument }
        return key.id
    }

    /// Runs database work off the main actor; what it throws says nothing about the content.
    @concurrent private static func perform<T: Sendable>(
        in store: MeetingsStore, _ body: @Sendable (MeetingsStore) throws -> T
    ) async throws -> T {
        do {
            return try body(store)
        } catch let error as MeetingActionSourceError {
            throw error
        } catch MeetingsStoreError.schemaNewer {
            throw MeetingActionSourceError.readOnly
        } catch {
            throw MeetingActionSourceError.storeUnavailable
        }
    }

    private typealias Loaded = (action: StoredAction, speakers: [MeetingsStore.SpeakerRow])

    private static func loaded(_ actions: [StoredAction], in store: MeetingsStore) throws -> [Loaded] {
        var speakers: [Int64: [MeetingsStore.SpeakerRow]] = [:]
        return try actions.map { action in
            if speakers[action.meetingID] == nil {
                speakers[action.meetingID] = try store.speakers(meetingID: action.meetingID)
            }
            return (action, speakers[action.meetingID] ?? [])
        }
    }

    private func card(_ key: ActionKey) async throws -> Card {
        let uuid = try uuid(of: key)
        let loaded = try await Self.perform(in: openStore) { store in
            guard let action = try store.action(uuid: uuid) else { throw MeetingActionSourceError.notFound }
            return try Self.loaded([action], in: store)
        }
        guard let card = await cards(of: loaded).first else { throw MeetingActionSourceError.notFound }
        return card
    }

    private func cards(_ loaded: [Loaded]) async -> [ActionItem] { await cards(of: loaded).map(\.item) }

    private func cards(of loaded: [Loaded]) async -> [Card] {
        struct Form: Hashable {
            var kind: ActionKind
            var connector: ConnectorID
        }
        var forms: [Form: ActionCardContext] = [:]
        let selfName = settings.selfName
        var result: [Card] = []
        for (action, speakers) in loaded {
            let form = Form(kind: action.kind, connector: action.connector)
            if forms[form] == nil { forms[form] = await context(kind: form.kind, connector: form.connector) }
            let context = forms[form] ?? ActionCardContext()
            let item = MeetingActionMapping.item(
                action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID)
            result.append(
                Card(item: item, specs: context.specs, askReason: MeetingActionMapping.askReason(of: action)))
        }
        return result
    }

    /// The accounts are all `ActionConnectors` names without a lookup in an app: the one of the card's app and the
    /// preferred one. With more mail apps connected a chosen account can be missing.
    private func context(kind: ActionKind, connector: ConnectorID) async -> ActionCardContext {
        let status = await connectors.status(of: connector)
        var accounts: [ActionAccount] = []
        if kind == .mail {
            for account in [status.account, await connectors.preferredMailAccount()].compactMap({ $0 })
            where !accounts.contains(where: { $0.id == account.id }) {
                accounts.append(account)
            }
        }
        return ActionCardContext(
            specs: await connectors.fieldSpecs(kind: kind, connector: connector), appName: status.appName,
            accounts: accounts)
    }

    /// One change of a card. What the connected app says of its fields is asked first; the rest is one transaction:
    /// `check` sees the card as it is then, `write` is guarded again by the store, and the answer is the card afterwards.
    /// A card that now has everything it needs becomes `ready` in the database too, and one that lost something
    /// `needsYou`. So whatever throws here has changed nothing, and two changes never store a state made from each
    /// other's past. A card that asks about a reported withdrawal keeps the question through everything except a change
    /// that `answersReportedWithdrawal` (an edit of a field, the owner answer, the confirmation): that one clears it in
    /// the same transaction, before the readiness is worked out again, so the card may become `ready` and never earlier.
    private func change(
        _ key: ActionKey, answersReportedWithdrawal: Bool, changesCard: Bool = true,
        check: @escaping @Sendable (ActionItem, ActionAskReason?) throws -> Void,
        write: @escaping @Sendable (ActionCardChange) throws -> Bool
    ) async throws -> ActionItem {
        let store = try openStore
        let uuid = try uuid(of: key)
        let form = try await Self.perform(in: store) { store in
            guard let action = try store.action(uuid: uuid) else { throw MeetingActionSourceError.notFound }
            return (kind: action.kind, connector: action.connector)
        }
        let context = await context(kind: form.kind, connector: form.connector)
        let (selfName, pluginID) = (settings.selfName, pluginID)
        let item = try await Self.perform(in: store) { store in
            try store.changeAction(uuid) { card in
                func read(changedByUser: Bool, asksOnRead: Bool = true) throws
                    -> (action: StoredAction, item: ActionItem)
                {
                    guard let (action, speakers) = try card.read() else { throw MeetingActionSourceError.notFound }
                    return (
                        action,
                        MeetingActionMapping.item(
                            action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID,
                            changedByUser: changedByUser, asksOnRead: asksOnRead)
                    )
                }
                let before = try read(changedByUser: false)
                guard before.action.isEditable else { throw MeetingActionSourceError.notEditable }
                try check(before.item, MeetingActionMapping.askReason(of: before.action))
                guard try write(card) else { throw MeetingActionSourceError.notEditable }
                if answersReportedWithdrawal,
                    MeetingActionMapping.askReason(of: before.action) == .withdrawalReported
                {
                    guard try card.answerReportedWithdrawal() else { throw MeetingActionSourceError.notEditable }
                }
                // A confirmation changes nothing on the card, so what the detection asked about stays open.
                let after = try read(changedByUser: changesCard)
                let row = try read(changedByUser: changesCard, asksOnRead: false)
                if let readiness = MeetingActionMapping.newReadiness(of: row.action, shown: row.item.state),
                    try !card.setReadiness(readiness)
                {
                    throw MeetingActionSourceError.notEditable
                }
                return after.item
            }
        }
        changed()
        return item
    }
}
