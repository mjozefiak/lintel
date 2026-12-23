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

    /// What a failed store call means; it says nothing about the content.
    init(storeFailure error: any Error) {
        switch error {
        case let refusal as MeetingActionSourceError: self = refusal
        case MeetingsStoreError.schemaNewer: self = .readOnly
        default: self = .storeUnavailable
        }
    }
}

/// The meetings' post-meeting actions for the Notes section (spec `2026-12-09-post-meeting-actions`, steps 1.5 and
/// 2.4). **Nothing leaves Lintel without a click**: only `approve`, `openAsDraft`, `copyText` and `undo` reach an app or
/// the pasteboard, and every hold and call goes through `ActionRuns`. `sendToAutomation` still answers `notConnected`:
/// there are no webhooks yet.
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
    private let pasteboard: any PasteboardClient
    private let runs: ActionRuns

    init(
        library: MeetingsLibrary, settings: MeetingsSettings, connectors: any ActionConnectors, board: ActionsBoard,
        hub: NoteChangeHub, retry: @escaping @MainActor @Sendable (Int64) async -> Bool,
        changed: @escaping @Sendable () -> Void, now: @escaping @Sendable () -> Date = { Date() },
        pasteboard: any PasteboardClient, runs: ActionRuns
    ) {
        self.library = library
        self.settings = settings
        self.connectors = connectors
        self.board = board
        self.hub = hub
        self.retry = retry
        self.changed = changed
        self.now = now
        self.pasteboard = pasteboard
        self.runs = runs
    }

    /// The plugin is on: clicks start again.
    func start() async { await runs.open() }

    /// The app is quitting: nothing new leaves the Mac from here on (`ActionRuns.quit`).
    nonisolated func prepareForQuit() { runs.quit() }

    /// For tests (`ActionRuns.settleTimers`).
    func settleTimers() async { await runs.settleTimers() }

    /// The plugin goes off or the app quits. Nothing held is sent (`ActionRuns.shutDown`).
    func shutDown() async { await runs.shutDown() }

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
    /// card that has no such question. Nothing calls it before the screen that offers it is built (LIN-58), which
    /// reaches it through `confirmPromise`.
    @discardableResult
    func confirmReportedWithdrawal(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, answersReportedWithdrawal: true, changesCard: false) { _, reason in
            guard reason == .withdrawalReported else { throw MeetingActionSourceError.unavailable }
        } write: { _ in
            true
        }
    }

    @discardableResult
    func confirmPromise(_ key: ActionKey) async throws -> ActionItem { try await confirmReportedWithdrawal(key) }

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

    // MARK: Approving and undoing

    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        let card = try await card(key)
        let item = card.item
        guard item.revision == revision else { return item.state }
        switch item.state {
        case .holding, .running, .done, .dismissed, .needsYou: return item.state
        // The card offers Copy Text and the app, not another try.
        case .failed(.notFound), .failed(.schemaChanged), .failed(.unsupportedField): return item.state
        case .ready, .failed, .unknownOutcome, .notConnected, .signInExpired: break
        }
        // A retry is checked like the first click.
        guard !MeetingActionMapping.needsUser(fields: item.fields, speaker: item.speaker, specs: card.specs) else {
            return .needsYou
        }
        switch await connectors.status(of: item.connectorID).state {
        case .connected: break
        case .expired: return .signInExpired
        case .notConnected, .needsUpdate: return .notConnected
        }
        // The account the user picked is gone: nothing is sent, neither from another one nor from none.
        if let chosen = item.chosenAccountID, !item.accountChoices.contains(where: { $0.id == chosen }) {
            return .notConnected
        }
        var account: ActionAccount?
        if let wanted = shownAccountID ?? item.chosenAccountID {
            // Never another account than the one the user saw, or picked.
            guard let found = item.accountChoices.first(where: { $0.id == wanted }) else { return .notConnected }
            account = found
        }
        let draft = Self.draft(of: item, target: card.target, account: account)
        let hold = await connectors.hold(for: draft, automation: nil)
        let (context, selfName, pluginID) = (card.context, settings.selfName, pluginID)
        return try await runs.start(key.id, draft: draft, hold: hold) { change in
            guard let (action, speakers) = try change.read() else { throw MeetingActionSourceError.notFound }
            let now = MeetingActionMapping.item(
                action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID)
            return (now.revision == revision, now.state)
        }
    }

    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        let item = try await card(key).item
        guard item.revision == revision else { return item.state }
        switch item.state {
        case .holding, .running, .done, .dismissed, .needsYou: return item.state
        case .ready, .failed, .unknownOutcome, .notConnected, .signInExpired: return .notConnected
        }
    }

    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        let uuid = try uuid(of: key)
        // Claimed before the card is read, so a second click or an approve meanwhile finds it taken.
        guard await runs.claim(uuid) else { return try await card(key).item.state }
        do {
            let state = try await handOver(key, revision: revision, shownAccountID: shownAccountID)
            await runs.release(uuid)
            return state
        } catch {
            await runs.release(uuid)
            throw error
        }
    }

    private func handOver(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        let card = try await card(key)
        let item = card.item
        guard item.revision == revision else { return item.state }
        if card.lacksInvitation { return try await openInvitation(key, card) }
        switch item.state {
        case .holding, .running, .done, .dismissed: return item.state
        case .ready, .needsYou, .failed, .unknownOutcome, .notConnected, .signInExpired: break
        }
        guard item.kind == .mail else { throw MeetingActionSourceError.unavailable }
        let account = item.accountChoices.first { $0.id == shownAccountID }
        let draft = Self.draft(of: item, target: .native(.mail), account: account)
        // A draft that could not be recorded would be opened again by every click.
        try await requireWritableLibrary()
        guard !runs.hasQuit else { return item.state }
        switch await connectors.openDraft(draft) {
        case .failed(.notConnected, _): return .notConnected
        case .failed(.signInExpired, _): return .signInExpired
        case .failed(.unknownOutcome, _): return .unknownOutcome
        case .failed(let failure, _): return .failed(failure)
        case .done: break
        }
        let (uuid, date) = (key.id, now())
        try await Self.perform(in: openStore) { store in
            _ = try store.finishActionAsDraft(uuid, at: date)
        }
        changed()
        return try await self.card(key).item.state
    }

    /// The event of a finished card is there and its invitation is not: only the draft is opened, and the card stays
    /// done whether it opens or not.
    private func openInvitation(_ key: ActionKey, _ card: Card) async throws -> ActionState {
        let draft = Self.draft(of: card.item, target: .native(.event), account: nil)
        try await requireWritableLibrary()
        guard !runs.hasQuit else { return card.item.state }
        guard case .done = await connectors.openDraft(draft) else { return card.item.state }
        let uuid = key.id
        try await Self.perform(in: openStore) { store in
            _ = try store.actionInvitationOpened(uuid)
        }
        changed()
        return try await self.card(key).item.state
    }

    private func requireWritableLibrary() async throws {
        try await Self.perform(in: openStore) { store in
            guard try store.read({ try MeetingsStore.actionsAreWritable(in: $0) }) else {
                throw MeetingActionSourceError.readOnly
            }
        }
    }

    func undo(_ key: ActionKey) async throws {
        let uuid = try uuid(of: key)
        if try await runs.cancel(uuid) { return }
        guard await runs.claim(uuid) else { throw MeetingActionSourceError.unavailable }
        do {
            try await revert(uuid)
            await runs.release(uuid)
        } catch {
            await runs.release(uuid)
            throw error
        }
    }

    /// Undo of a finished card: the app removes what the card created, where it offers that, and the card comes back.
    private func revert(_ uuid: String) async throws {
        let store = try openStore
        let action = try await Self.perform(in: store) { store in
            guard let action = try store.action(uuid: uuid) else { throw MeetingActionSourceError.notFound }
            // Asked first: a removal the database cannot record would leave a card that says it is done.
            guard try store.read({ try MeetingsStore.actionsAreWritable(in: $0) }) else {
                throw MeetingActionSourceError.readOnly
            }
            return action
        }
        guard action.state == .done, let remoteID = action.receipt?.revertibleID else {
            throw MeetingActionSourceError.unavailable
        }
        do {
            try await connectors.revert(kind: action.kind, connector: action.connector, remoteID: remoteID)
        } catch {
            throw MeetingActionSourceError.unavailable
        }
        try await Self.perform(in: store) { store in
            guard try store.reopenRevertedAction(uuid) else { throw MeetingActionSourceError.notEditable }
        }
        changed()
    }

    // MARK: Dismissing and copying

    func dismiss(_ key: ActionKey) async throws {
        let (uuid, date) = (try uuid(of: key), now())
        try await Self.perform(in: openStore) { store in
            guard try store.action(uuid: uuid) != nil else { throw MeetingActionSourceError.notFound }
            guard try store.dismissAction(uuid, at: date) else { throw MeetingActionSourceError.notEditable }
        }
        changed()
    }

    func restore(_ key: ActionKey) async throws {
        let card = try await card(key)
        guard card.item.state == .dismissed else { throw MeetingActionSourceError.notEditable }
        let asks = MeetingActionMapping.needsUser(
            fields: card.item.fields, speaker: card.item.speaker, specs: card.specs)
        let (uuid, readiness): (String, ActionReadiness) = (key.id, asks ? .needsYou : .ready)
        try await Self.perform(in: openStore) { store in
            guard try store.restoreAction(uuid, as: readiness) else { throw MeetingActionSourceError.notEditable }
        }
        changed()
    }

    func copyText(_ key: ActionKey) async throws {
        let text = ActionCardText.text(of: try await card(key).item)
        await write(text)
    }

    /// Meeting content, so marked like the notes: clipboard histories leave it out.
    @MainActor private func write(_ text: String) {
        MeetingPasteboard.writeMarkdown(text, to: pasteboard)
    }

    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw MeetingActionSourceError.unavailable
    }

    /// What is sent: the card's values as they are drawn, without what this build cannot read.
    private static func draft(of item: ActionItem, target: ActionDraft.Target, account: ActionAccount?) -> ActionDraft {
        let values = item.fields.compactMap { field -> ActionDraft.FieldValue? in
            if case .unsupported = field.value { return nil }
            return ActionDraft.FieldValue(id: field.id, value: field.value)
        }
        return ActionDraft(
            kind: item.kind, connectorID: item.connectorID, target: target, values: values, account: account)
    }

    // MARK: Private

    private struct Card: Sendable {
        var item: ActionItem
        /// What the card was drawn with.
        var context: ActionCardContext
        var target: ActionDraft.Target
        var askReason: ActionAskReason?
        /// A finished event whose invitation draft did not open.
        var lacksInvitation: Bool

        var specs: [ActionFieldSpec] { context.specs }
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
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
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
            var target = ActionDraft.Target.native(action.kind)
            if let tool = action.toolName, let fingerprint = action.schemaFingerprint {
                target = .tool(name: tool, schemaFingerprint: fingerprint)
            }
            result.append(
                Card(
                    item: item, context: context, target: target,
                    askReason: MeetingActionMapping.askReason(of: action),
                    lacksInvitation: action.state == .done && action.receipt?.invitationMissing == true))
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
            accounts: accounts, connection: status.state)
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
        let (selfName, pluginID, runs) = (settings.selfName, pluginID, runs)
        let item = try await Self.perform(in: store) { store in
            try store.changeAction(uuid) { card in
                // What is on its way stays as it left. Asked inside the transaction: a draft claims the card before it
                // reads it, so it reads what was written here or this is refused.
                guard !runs.isBusy(uuid) else { throw MeetingActionSourceError.notEditable }
                func read(changedByUser: Bool) throws -> (action: StoredAction, item: ActionItem) {
                    guard let (action, speakers) = try card.read() else { throw MeetingActionSourceError.notFound }
                    return (
                        action,
                        MeetingActionMapping.item(
                            action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID,
                            changedByUser: changedByUser)
                    )
                }
                let before = try read(changedByUser: false)
                guard before.action.isEditable else { throw MeetingActionSourceError.notEditable }
                try check(before.item, MeetingActionMapping.askReason(of: before.action))
                guard try write(card) else { throw MeetingActionSourceError.notEditable }
                if answersReportedWithdrawal, MeetingActionMapping.askReason(of: before.action) != nil {
                    guard try card.answerReportedWithdrawal() else { throw MeetingActionSourceError.notEditable }
                }
                // A confirmation changes nothing on the card, so what else the card asks about stays open.
                let after = try read(changedByUser: changesCard || !before.action.flags.asksBesides)
                if let readiness = MeetingActionMapping.newReadiness(of: after.action, shown: after.item.state),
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
