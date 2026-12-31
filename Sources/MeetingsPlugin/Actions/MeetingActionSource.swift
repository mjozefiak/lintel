import Foundation
import LintelKit
import LintelProviders
import LintelUI
import Synchronization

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

/// `ActionsService.choiceOffer`, `chooseAssistant` and `declineChoice`; with none, no meeting offers the choice.
struct ActionsChoiceHooks: Sendable {
    var offer: @MainActor @Sendable (Int64) async -> ActionAssistant? = { _ in nil }
    var choose: @MainActor @Sendable (Int64, ActionAssistant, Int) async throws -> Bool = { _, _, _ in false }
    /// Takes the number of a click that says who finds actions (`MeetingsSettings.actionsClicks`), before the first
    /// wait of what it does.
    var click: @Sendable () -> Int = { 0 }
    var decline: @MainActor @Sendable () async -> Void = {}
    /// Stored before it returns; the task ends when the rest is told. `nil` with no plugin behind it.
    var declineAtOnce: @MainActor @Sendable () -> Task<Void, Never>? = { nil }
    /// `ActionsService.onlyAssistant`.
    var only: @MainActor @Sendable () -> ActionOnlyAssistant? = { nil }
}

/// The model on this Mac as the choice of a meeting's tab offers it (`MeetingActionsSettingsModel`, which owns the one
/// download); with none, no tab offers it.
struct ActionsModelHooks: Sendable {
    var offer: @MainActor @Sendable (Int64) async -> ActionModelChoice? = { _ in nil }
    var download: @MainActor @Sendable (Int64, Int) async -> Void = { _, _ in }
    var cancel: @MainActor @Sendable () -> Void = {}
    var use: @MainActor @Sendable (Int64, Int) async -> Void = { _, _ in }
}

/// `ActionsService.firstSearch` and `findFirstActions`; with none, no meeting nobody searched offers a click.
struct ActionsFirstSearchHooks: Sendable {
    var offer: @MainActor @Sendable (Int64) async -> ActionFirstSearch? = { _ in nil }
    var ask: @MainActor @Sendable (Int64, ActionAssistant?) async throws -> Bool = { _, _ in false }
}

/// `ActionsService.searchNotice`, `searchNoticeWasShown`, `dismissSearchNotice` and `searchWait`; with none, there is
/// nothing to tell.
struct ActionsNoticeHooks: Sendable {
    var read: @MainActor @Sendable () -> ActionAssistant? = { nil }
    var shown: @MainActor @Sendable () async -> Void = {}
    var dismiss: @MainActor @Sendable () -> Void = {}
    var wait: @MainActor @Sendable (Int64) async -> ActionSearchWait? = { _ in nil }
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
    private let notesConsent: ClaudeNotesConsent
    private let readiesFileMail: Bool
    private let connectors: any ActionConnectors
    private let board: ActionsBoard
    private let hub: NoteChangeHub
    private let retry: @MainActor @Sendable (Int64) async -> Bool
    /// `ActionsService.searchOffer` and `ActionsService.findActions`.
    private let offer: @MainActor @Sendable (Int64) async -> ActionAssistant?
    private let ask: @MainActor @Sendable (Int64, ActionAssistant) async throws -> Bool
    /// `ActionsService.consentOffer` and `ActionsService.allowActions`.
    private let question: @MainActor @Sendable (Int64) async -> ActionAssistant?
    private let allow: @MainActor @Sendable (Int64, ActionAssistant, Int) async throws -> Bool
    private let choice: ActionsChoiceHooks
    private let notice: ActionsNoticeHooks
    private let first: ActionsFirstSearchHooks
    private let model: ActionsModelHooks
    /// `ActionsService.searchesNewMeetings`.
    private let searchesNew: @MainActor @Sendable () async -> Bool
    private let changed: @Sendable () -> Void
    private let now: @Sendable () -> Date
    private let pasteboard: any PasteboardClient
    private let runs: ActionRuns
    /// Every decision is pressed there before anything else is done (`ActionGate`).
    private let gate: ActionGate
    /// For tests: where a draft or an Undo waits between reading the card and asking the gate for the last time before
    /// it reaches the app.
    private let beforeAppCall: @Sendable () async -> Void
    /// A test's look between a click and the read of its meeting.
    private let beforeMeetingRead: @Sendable () async -> Void
    /// The address each card was last shown or approved with, by uuid. In memory: after a start nothing was approved.
    private let shownAccounts = Mutex<[String: String]>([:])

    init(
        library: MeetingsLibrary, settings: MeetingsSettings, connectors: any ActionConnectors, board: ActionsBoard,
        hub: NoteChangeHub, retry: @escaping @MainActor @Sendable (Int64) async -> Bool,
        offer: @escaping @MainActor @Sendable (Int64) async -> ActionAssistant? = { _ in nil },
        ask: @escaping @MainActor @Sendable (Int64, ActionAssistant) async throws -> Bool = { _, _ in false },
        question: @escaping @MainActor @Sendable (Int64) async -> ActionAssistant? = { _ in nil },
        allow: @escaping @MainActor @Sendable (Int64, ActionAssistant, Int) async throws -> Bool = { _, _, _ in false },
        choice: ActionsChoiceHooks = ActionsChoiceHooks(), notice: ActionsNoticeHooks = ActionsNoticeHooks(),
        first: ActionsFirstSearchHooks = ActionsFirstSearchHooks(), model: ActionsModelHooks = ActionsModelHooks(),
        searchesNew: @escaping @MainActor @Sendable () async -> Bool = { false },
        changed: @escaping @Sendable () -> Void, now: @escaping @Sendable () -> Date = { Date() },
        pasteboard: any PasteboardClient, runs: ActionRuns, beforeAppCall: @escaping @Sendable () async -> Void = {},
        beforeMeetingRead: @escaping @Sendable () async -> Void = {},
        notesConsent: ClaudeNotesConsent = .current, readiesFileMail: Bool = ActionFileReady.isEnabled
    ) {
        self.readiesFileMail = readiesFileMail
        self.notesConsent = notesConsent
        self.library = library
        self.settings = settings
        self.connectors = connectors
        self.board = board
        self.hub = hub
        self.retry = retry
        self.offer = offer
        self.ask = ask
        self.question = question
        self.allow = allow
        self.choice = choice
        self.notice = notice
        self.first = first
        self.model = model
        self.searchesNew = searchesNew
        self.changed = changed
        self.now = now
        self.pasteboard = pasteboard
        self.runs = runs
        gate = library.actionGate
        self.beforeAppCall = beforeAppCall
        self.beforeMeetingRead = beforeMeetingRead
    }

    /// The plugin is on: clicks start again.
    func start() async { await runs.open() }

    /// The app is quitting: nothing new leaves the Mac from here on. With actions on it can wait a moment for a start
    /// that is being written.
    nonisolated func prepareForQuit() { gate.press(.quit) }

    /// Meetings is being switched off: nothing clicked so far starts, from this call on. `shutDown` then puts the held
    /// cards back.
    nonisolated func switchOff() { gate.press(.off) }

    /// The Mac is going to sleep: nothing clicked so far is sent, and the cards that count down go back
    /// (`ActionRuns.macWillSleep`).
    @discardableResult
    nonisolated func willSleep() -> Task<Void, Never> { runs.macWillSleep() }

    /// For tests (`ActionRuns.settleTimers`).
    func settleTimers() async { await runs.settleTimers() }

    /// For tests (`ActionRuns.holdCount`, `ActionRuns.settleCalls`).
    func holdCount() async -> Int { await runs.holdCount }
    func settleCalls(except held: Set<String> = []) async { await runs.settleCalls(except: held) }

    /// The plugin goes off or the app quits. Nothing held is sent (`ActionRuns.shutDown`).
    func shutDown() async { await runs.shutDown() }

    /// Who looks for the actions of new meetings: the choice made for actions, else whoever writes the notes (D8),
    /// as `ActionsWriterResolver.choice` has it.
    var detectorName: String {
        let thisMac = String(
            localized: "This Mac (writer)", defaultValue: "This Mac",
            comment: "Connected apps: the built-in model named in the footer")
        let claude = ProviderMark.shortName(of: ProviderID.claudeCode.rawValue) ?? thisMac
        return switch settings.actionsWriterChoice {
        case .claude: claude
        case .server:
            String(localized: "My server", comment: "Dictation settings choice of the user's formatting server")
        case .thisMac: thisMac
        // Without a choice the provider of the notes is named only where that choice covers the actions.
        case .none:
            settings.notesChoiceCoversActions(notesConsent)
                ? settings.notesProviderSelection.flatMap { ProviderMark.shortName(of: $0.provider.rawValue) }
                    ?? thisMac
                : thisMac
        }
    }

    /// The search starts from the finished notes, so without notes nobody looks.
    var looksForActions: Bool { settings.actionsEnabled && settings.notesEnabled }

    func findsActionsOfNewMeetings() async -> Bool { await searchesNew() }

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

    /// The first reason the card asks that its row names (`ActionAskReason`). `nil` for a card with nothing to say, and
    /// for one that is past asking. A screen reads all of them from `ActionItem.questions`.
    func askReason(of key: ActionKey) async throws -> ActionAskReason? { try await card(key).askReason }

    /// The user confirms the promise a reported withdrawal took back, or one that has a condition, as the card shows it.
    /// The one answer to that question: no change of the card is. It asks no more about that; the card is `ready` when
    /// nothing else is missing, and stays `needsYou` when something is. `unavailable` for a card that has no such
    /// question. A screen reaches it through `confirmPromise`.
    @discardableResult
    func confirmReportedWithdrawal(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, confirmsPromise: true, changesCard: false) { _, reason in
            guard reason == .withdrawalReported else { throw MeetingActionSourceError.unavailable }
        } write: { card in
            try card.answerReportedWithdrawal()
        }
    }

    @discardableResult
    func confirmPromise(_ key: ActionKey) async throws -> ActionItem { try await confirmReportedWithdrawal(key) }

    /// The user says the card may go although Lintel adds no file to it (assumption of 2026-12-23). It asks no more
    /// about that; what else it asks stays. No other change answers it. `unavailable` for a card with no such question.
    /// Until the answer the card is not opened as a draft either.
    @discardableResult
    func confirmNeededFile(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, changesCard: false) { item, _ in
            // Asked of what the card shows, not of its first reason: beside a reported withdrawal it asks both.
            guard item.questions.contains(where: { $0.kind == .missingFile }) else {
                throw MeetingActionSourceError.unavailable
            }
        } write: { card in
            // A mail that keeps its question (`ActionFileReady`) answers it again for every draft.
            if try card.confirmNeededFile() { return true }
            return try card.read()?.0.flags.fileConfirmed == true
        }
    }

    /// The user says they checked a card Claude did not write (`MeetingActionMapping.writerQuestion`). It answers
    /// that question only: what else the card asks stays, and no other change answers it. `unavailable` for a card
    /// with no such question.
    @discardableResult
    func confirmChecked(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, changesCard: false) { item, _ in
            let kinds: [ActionQuestion.Kind] = [.modelOnThisMac, .modelOnServer, .modelNotRecorded]
            guard item.questions.contains(where: { kinds.contains($0.kind) }) else {
                throw MeetingActionSourceError.unavailable
            }
        } write: { card in
            try card.confirmChecked()
        }
    }

    /// The user says they checked a card made of mentions with different people
    /// (`ActionQuestion.Kind.maybeTwoMatters`). It answers that question only: what else the card asks stays, no
    /// other confirmation answers it and no change of the card does. `unavailable` for a card with no such question.
    @discardableResult
    func confirmMergedPeople(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, changesCard: false) { item, _ in
            guard item.questions.contains(where: { $0.kind == .maybeTwoMatters }) else {
                throw MeetingActionSourceError.unavailable
            }
        } write: { card in
            try card.confirmMergedPeople()
        }
    }

    /// The user says what a try that got no answer may have left is not there: the mail not in the Sent folder, the
    /// issue not in the tracker. It answers that question only, sends nothing and leaves the warning of the try.
    /// `unavailable` for a card with no such question.
    @discardableResult
    func confirmNotSent(_ key: ActionKey) async throws -> ActionItem {
        try await change(key, changesCard: false) { item, _ in
            let kinds: Set<ActionQuestion.Kind> = [.unconfirmedSend, .unconfirmedIssue]
            guard item.questions.contains(where: { kinds.contains($0.kind) }) else {
                throw MeetingActionSourceError.unavailable
            }
        } write: { card in
            try card.confirmNotSent()
        }
    }

    /// The user says an event has nobody to invite, or takes that back (LIN-124). It answers about the guests only:
    /// it may make the card `ready` only where its row waits for a person (`ActionFlags.personUnconfirmed`), as an
    /// edit of that field would, and never for another doubt the row keeps. `unavailable` for a card that does not
    /// ask, and for taking back an answer it does not have.
    @discardableResult
    func answerNoGuests(_ key: ActionKey, _ isNone: Bool) async throws -> ActionItem {
        try await change(key, answersPeople: isNone, changesCard: false) { item, _ in
            let asks = item.questions.contains { $0.kind == .emptyGuestList }
            guard isNone ? asks : item.hasNoGuestsAnswer else { throw MeetingActionSourceError.unavailable }
        } write: { card in
            try card.answerNoGuests(isNone)
        }
    }

    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus {
        guard let uuid = try? uuid(of: note) else { return .none }
        return board.status(of: uuid)
    }

    // MARK: Editing

    @discardableResult
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        // The text as it stands, sent back while the card asks about an old name in it, is the user saying that it is
        // right: nothing of the card is edited, so what else it asks stays.
        if try await confirmsText(key, field: field, value: value) {
            return try await confirmText(key, field: field, value: value)
        }
        return try await change(key) { item, _ in
            guard let target = item.fields.first(where: { $0.id == field }), target.isEditable, target.accepts(value)
            else { throw MeetingActionSourceError.invalidArgument }
        } write: { card in
            try card.edit(field, to: value)
        }
    }

    private func confirmsText(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> Bool {
        let uuid = try uuid(of: key)
        return try await Self.perform(in: openStore) { store in
            guard let action = try store.action(uuid: uuid), action.isEditable,
                let (row, speakers) = try Self.loaded([action], in: store).first
            else { return false }
            return ActionOldNames.confirmation(of: field, value: value, in: row, speakers: speakers) != nil
        }
    }

    private func confirmText(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        try await change(key, changesCard: false) { _, _ in
        } write: { card in
            guard let (action, speakers) = try card.read(),
                let found = ActionOldNames.confirmation(of: field, value: value, in: action, speakers: speakers)
            else { return false }
            return try card.confirmText(found.key)
        }
    }

    @discardableResult
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem {
        try await change(key) { item, _ in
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
        var card = try await change(key) { item, _ in
            guard item.accountChoices.contains(where: { $0.id == accountID }) else {
                throw MeetingActionSourceError.invalidArgument
            }
        } write: { card in
            try card.chooseAccount(accountID)
        }
        // The user's own change of account is no news to them.
        shownAccounts.withLock { $0[key.id] = nil }
        card.notice = nil
        return card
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

    func searchWasInterrupted(for note: NoteKey) -> Bool {
        guard settings.actionsEnabled, let uuid = try? uuid(of: note) else { return false }
        return board.isInterrupted(uuid)
    }

    func retryDetection(for note: NoteKey) async throws {
        // Here and below, where a search would go is taken before the first wait (`ActionsDestination`).
        try await ActionsDestination.$atClick.withValue(ActionsDestination(settings: settings)) {
            guard await retry(try await meeting(of: note)) else { throw MeetingActionSourceError.unavailable }
        }
    }

    private func meeting(of note: NoteKey) async throws -> Int64 {
        let uuid = try uuid(of: note)
        await beforeMeetingRead()
        let id = try await Self.perform(in: openStore) { try $0.meetingID(uuid: uuid) }
        guard let id else { throw MeetingActionSourceError.notFound }
        return id
    }

    func searchOffer(for note: NoteKey) async -> ActionAssistant? {
        guard let id = try? await meeting(of: note) else { return nil }
        return await offer(id)
    }

    func findActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        try await ActionsDestination.$atClick.withValue(ActionsDestination(settings: settings)) {
            guard try await ask(try await meeting(of: note), assistant) else {
                throw MeetingActionSourceError.unavailable
            }
        }
    }

    func firstSearch(for note: NoteKey) async -> ActionFirstSearch? {
        guard let id = try? await meeting(of: note) else { return nil }
        return await first.offer(id)
    }

    func findFirstActions(for note: NoteKey, with assistant: ActionAssistant?) async throws {
        try await ActionsDestination.$atClick.withValue(ActionsDestination(settings: settings)) {
            guard try await first.ask(try await meeting(of: note), assistant) else {
                throw MeetingActionSourceError.unavailable
            }
        }
    }

    func consentOffer(for note: NoteKey) async -> ActionAssistant? {
        guard let id = try? await meeting(of: note) else { return nil }
        return await question(id)
    }

    func allowActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        // Here and below the click is taken before the first wait: the last one says who finds actions.
        let click = choice.click()
        guard try await allow(try await meeting(of: note), assistant, click) else {
            throw MeetingActionSourceError.unavailable
        }
    }

    func choiceOffer(for note: NoteKey) async -> ActionAssistant? {
        guard let id = try? await meeting(of: note) else { return nil }
        return await choice.offer(id)
    }

    func onlyAssistant(for note: NoteKey) async -> ActionOnlyAssistant? { await choice.only() }

    func chooseAssistant(_ assistant: ActionAssistant, for note: NoteKey) async throws {
        let click = choice.click()
        guard try await choice.choose(try await meeting(of: note), assistant, click) else {
            throw MeetingActionSourceError.unavailable
        }
    }

    func declineAssistantChoice(for note: NoteKey) async { await choice.decline() }

    func declineAssistantChoiceAtOnce(for note: NoteKey) -> Task<Void, Never>? { choice.declineAtOnce() }

    func modelChoice(for note: NoteKey) async -> ActionModelChoice? {
        guard case .needsWriter = detectionStatus(for: note), let id = try? await meeting(of: note) else { return nil }
        return await model.offer(id)
    }

    func downloadModel(for note: NoteKey) async {
        let click = choice.click()
        guard let id = try? await meeting(of: note) else { return }
        await model.download(id, click)
    }

    func cancelModelDownload() async { await model.cancel() }

    func useModel(for note: NoteKey) async {
        let click = choice.click()
        guard let id = try? await meeting(of: note) else { return }
        await model.use(id, click)
    }

    func searchedByTheModelOnThisMac(_ note: NoteKey) async -> Bool {
        guard let id = try? await meeting(of: note) else { return false }
        let mark = (try? await Self.perform(in: openStore) { try $0.actionsWriter(of: id) }) ?? nil
        return mark.flatMap(ActionCardWriter.init(mark:)) == .thisMac
    }

    func searchNotice() async -> ActionAssistant? { await notice.read() }

    func searchNoticeWasShown() async { await notice.shown() }

    func dismissSearchNotice() async { await notice.dismiss() }

    func searchWait(for note: NoteKey) async -> ActionSearchWait? {
        guard let id = try? await meeting(of: note) else { return nil }
        return await notice.wait(id)
    }

    func assistantProblem(for note: NoteKey) async -> ActionAssistantProblem? {
        guard let uuid = try? uuid(of: note) else { return nil }
        return board.problem(of: uuid)
    }

    // MARK: Approving and undoing

    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        // Before anything is awaited: what the user or the Mac does from here on voids the click.
        let click = gate.click(try uuid(of: key), revision: revision)
        let card = try await card(key)
        let item = card.item
        guard item.revision == revision else {
            // The screen still shows the card as it was: it redraws, and reads what changed.
            if item.notice != nil { changed() }
            return item.state
        }
        switch item.state {
        case .holding, .running, .done, .dismissed, .needsYou: return item.state
        // The card offers Copy Text and the app, not another try.
        case .failed(.notFound), .failed(.schemaChanged), .failed(.unsupportedField): return item.state
        case .ready, .failed, .unknownOutcome, .notConnected, .signInExpired: break
        }
        // A retry is checked like the first click. A mail with a file is never sent, only opened as a draft.
        guard !card.asks, !card.opensAsDraftOnly else { return .needsYou }
        return try await send(click, card, shownAccountID: shownAccountID, look: look(at: card, for: click))
    }

    /// `approve` of a card whose one question is the proposal in `field`: the click says it is right. The confirmation
    /// is written in the transaction that starts the card (`ActionRuns.start`), so it is kept only when the card starts.
    func approve(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
    {
        let click = gate.click(try uuid(of: key), revision: revision)
        let card = try await card(key)
        let item = card.item
        // The card as the screen showed it, asking that one thing and nothing else.
        guard item.revision == revision, item.oneClickField?.id == field else {
            if item.notice != nil { changed() }
            return item.state
        }
        let (look, confirm) = confirmation(of: card, for: click)
        return try await send(click, card, shownAccountID: shownAccountID, look: look, confirm: confirm)
    }

    /// The end of both approvals: the app and the account as they are now, then the hold or the start.
    private func send(
        _ click: ActionClick, _ card: Card, shownAccountID: String?, look: ActionRuns.Look,
        confirm: ActionRuns.Confirm? = nil
    ) async throws -> ActionState {
        let (item, key) = (card.item, card.item.key)
        switch await connectors.status(of: item.connectorID).state {
        case .connected: break
        case .expired: return .signInExpired
        case .notConnected, .needsUpdate: return .notConnected
        }
        // The account the user picked is gone: nothing is sent, neither from another one nor from none.
        if let chosen = item.chosenAccountID, !item.accountChoices.contains(where: { $0.id == chosen }) {
            return .notConnected
        }
        // A card that shows none goes with the account of its app as the card was read.
        var account = card.context.account
        if let wanted = shownAccountID ?? item.chosenAccountID {
            // Never another account than the one the user saw, or picked.
            guard let found = item.accountChoices.first(where: { $0.id == wanted }) else { return .notConnected }
            account = found
        }
        // What is approved now is what the card is compared with from here on.
        shownAccounts.withLock { [address = account?.address] in $0[key.id] = address }
        let draft = Self.draft(of: item, target: card.target, account: account, leftOut: card.userPlaces)
        let hold = await connectors.hold(for: draft, automation: nil)
        return try await runs.start(
            click, meeting: card.meeting, draft: draft, hold: hold, look: look, confirm: confirm)
    }

    /// The look and the write of a click that says the card's one proposal is right. The look holds while the card is
    /// still the one that was clicked and asks only that; the write keeps the value the card showed, and holds only
    /// when the card then asks nothing and shows the same as before.
    private func confirmation(of card: Card, for click: ActionClick) -> (ActionRuns.Look, ActionRuns.Confirm) {
        let (context, selfName, pluginID) = (card.context, settings.selfName, pluginID)
        let shown = card.item
        let read:
            @Sendable (ActionCardClick, _ changedByUser: Bool, _ asksOnRead: Bool) throws -> (
                action: StoredAction, speakers: [MeetingsStore.SpeakerRow], item: ActionItem
            ) = { change, changedByUser, asksOnRead in
                guard let (action, speakers) = try change.read() else { throw MeetingActionSourceError.notFound }
                let item = MeetingActionMapping.item(
                    action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID,
                    changedByUser: changedByUser, asksOnRead: asksOnRead)
                return (action, speakers, item)
            }
        let look: ActionRuns.Look = { change in
            let now = try read(change, false, true)
            return (now.item.revision == click.revision && now.item.oneClickField != nil, now.item.state)
        }
        let confirm: ActionRuns.Confirm = { change in
            guard let field = shown.oneClickField, try change.confirm(field.id, field.value) else { return false }
            let row = try read(change, true, false)
            if let readiness = MeetingActionMapping.newReadiness(of: row.action, shown: row.item.state),
                try !change.setReadiness(readiness)
            {
                return false
            }
            let after = try read(change, false, true)
            guard
                !MeetingActionMapping.asks(
                    after.action, card: after.item, specs: context.specs, speakers: after.speakers),
                after.item.fields.map(\.value) == shown.fields.map(\.value), after.item.title == shown.title,
                after.item.chosenAccountID == shown.chosenAccountID, after.action.isEditable
            else { return false }
            _ = try change.makeReady()
            return true
        }
        return (look, confirm)
    }

    /// The card as the transaction that starts it, or hands it over, sees it: still the one the user clicked, and
    /// asking nothing, whatever its row says.
    private func look(at card: Card, for click: ActionClick) -> ActionRuns.Look {
        let (context, selfName, pluginID) = (card.context, settings.selfName, pluginID)
        return { change in
            guard let (action, speakers) = try change.read() else { throw MeetingActionSourceError.notFound }
            let now = MeetingActionMapping.item(
                action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID)
            guard now.revision == click.revision else { return (false, now.state) }
            // A finished event whose invitation is missing: there is nothing left to ask about.
            guard action.state != .done else { return (action.receipt?.invitationMissing == true, now.state) }
            guard !MeetingActionMapping.asks(action, card: now, specs: context.specs, speakers: speakers) else {
                return (false, .needsYou)
            }
            // A card that asks nothing and whose row says `needsYou` was answered by "To ja", which writes nothing. No
            // call starts from such a row, so the click makes it ready in the transaction that starts it.
            _ = try change.makeReady()
            return (action.isEditable, now.state)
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

    /// `openAsDraft` of a mail whose one question is the proposal in `field`: the click says it is right.
    func openAsDraft(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
    {
        let click = gate.click(try uuid(of: key), revision: revision)
        let card = try await card(key)
        let item = card.item
        guard item.revision == revision, item.oneClickField?.id == field else { return item.state }
        guard item.kind == .mail else { throw MeetingActionSourceError.unavailable }
        let account = item.accountChoices.first { $0.id == shownAccountID }
        let (look, confirm) = confirmation(of: card, for: click)
        return try await handOver(
            click, card, Self.draft(of: item, target: .native(.mail), account: account), invitation: false,
            look: look, confirm: confirm)
    }

    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        // A click like Approve's, in the same order.
        let click = gate.click(try uuid(of: key), revision: revision)
        let card = try await card(key)
        let item = card.item
        guard item.revision == revision else { return item.state }
        // The event of a finished card is there and its invitation is not: only the draft is opened, and the card
        // stays done whether it opens or not.
        if card.lacksInvitation {
            return try await handOver(
                click, card, Self.draft(of: item, target: .native(.event), account: nil), invitation: true)
        }
        switch item.state {
        case .holding, .running, .done, .dismissed, .needsYou: return item.state
        case .ready, .failed, .unknownOutcome, .notConnected, .signInExpired: break
        }
        guard item.kind == .mail else { throw MeetingActionSourceError.unavailable }
        guard !card.asks else { return .needsYou }
        let account = item.accountChoices.first { $0.id == shownAccountID }
        return try await handOver(
            click, card, Self.draft(of: item, target: .native(.mail), account: account), invitation: false)
    }

    /// The draft of a click to the mail app, with the card claimed so that nothing else starts or changes it. `draft`
    /// holds the values of the revision the click names.
    private func handOver(
        _ click: ActionClick, _ card: Card, _ draft: ActionDraft, invitation: Bool, look: ActionRuns.Look? = nil,
        confirm: ActionRuns.Confirm? = nil
    ) async throws -> ActionState {
        let key = card.item.key
        guard await runs.claim(click.uuid, for: (click, card.meeting)) else {
            return try await self.card(key).item.state
        }
        do {
            let state = try await claimedHandOver(
                click, card, draft, invitation: invitation, look: look ?? self.look(at: card, for: click),
                confirm: confirm)
            await runs.release(click.uuid)
            return state
        } catch {
            await runs.release(click.uuid)
            throw error
        }
    }

    private func claimedHandOver(
        _ click: ActionClick, _ card: Card, _ draft: ActionDraft, invitation: Bool, look: @escaping ActionRuns.Look,
        confirm: ActionRuns.Confirm?
    ) async throws -> ActionState {
        // The last look, in one transaction that only a library able to record the draft gives: a draft that could not
        // be recorded would be opened again by every click.
        let (runs, meeting) = (runs, card.meeting)
        let seen = try await Self.perform(in: openStore) { store in
            do {
                return try runs.decide(click, meeting: meeting, in: store) { change, isValid, _ in
                    let seen = try look(change)
                    if isValid, seen.holds, let confirm, try !confirm(change) {
                        throw ActionRuns.Unconfirmed(state: seen.state)
                    }
                    return (holds: isValid && seen.holds, state: seen.state)
                }
            } catch let unconfirmed as ActionRuns.Unconfirmed {
                return (holds: false, state: unconfirmed.state)
            }
        }
        // The confirmation is stored whatever becomes of the draft.
        if seen.holds, confirm != nil { changed() }
        await beforeAppCall()
        // Asked once more right before the call: a decision may have been pressed meanwhile.
        guard seen.holds, runs.isValid(click, in: card.meeting) else { return seen.state }
        switch await connectors.openDraft(draft) {
        case .done: break
        case .failed(let failure, _):
            guard !invitation else { return seen.state }
            switch failure {
            case .notConnected: return .notConnected
            case .signInExpired: return .signInExpired
            case .unknownOutcome: return .unknownOutcome
            default: return .failed(failure)
            }
        }
        let (uuid, date) = (click.uuid, now())
        try await Self.perform(in: openStore) { store in
            _ = invitation ? try store.actionInvitationOpened(uuid) : try store.finishActionAsDraft(uuid, at: date)
        }
        changed()
        return try await self.card(card.item.key).item.state
    }

    func undo(_ key: ActionKey) async throws {
        let uuid = try uuid(of: key)
        // First, and in memory: the write can fail, and no older click may move all the same.
        let press = gate.pressUndo(uuid)
        if try await runs.cancel(uuid) { return }
        guard await runs.claim(uuid) else { throw MeetingActionSourceError.unavailable }
        do {
            try await revert(uuid, press)
            await runs.release(uuid)
        } catch {
            await runs.release(uuid)
            throw error
        }
    }

    /// Undo of a finished card: the app removes what the card created, where it offers that, and the card comes back.
    private func revert(_ uuid: String, _ press: ActionPress) async throws {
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
        await beforeAppCall()
        // Asked last, with nothing awaited before the call: no removal leaves after Quit, switching off or sleep.
        guard gate.current.mayRemove(press) else { throw MeetingActionSourceError.unavailable }
        let removal = await connectors.removeUnlessChanged(
            kind: action.kind, connector: action.connector, remoteID: remoteID, account: action.receipt?.account)
        switch removal {
        case .removed: break
        // Somebody's work is on it by now: it stays, and the screen says so.
        case .changedSince: throw ActionChangedSinceMade()
        case .failed: throw MeetingActionSourceError.unavailable
        }
        try await Self.perform(in: store) { store in
            guard try store.reopenRevertedAction(uuid, press: press) else {
                throw MeetingActionSourceError.notEditable
            }
        }
        changed()
    }

    // MARK: Dismissing and copying

    func dismiss(_ key: ActionKey) async throws {
        let (uuid, date) = (try uuid(of: key), now())
        try await decision(uuid) { press in
            try await Self.perform(in: openStore) { store in
                guard try store.action(uuid: uuid) != nil else { throw MeetingActionSourceError.notFound }
                guard try store.dismissAction(uuid, at: date, press: press) else {
                    throw MeetingActionSourceError.notEditable
                }
            }
            changed()
        }
    }

    func restore(_ key: ActionKey) async throws {
        try await decision(try uuid(of: key)) { press in
            let card = try await card(key)
            guard card.item.state == .dismissed else { throw MeetingActionSourceError.notEditable }
            let asks = MeetingActionMapping.needsUser(
                fields: card.item.fields, speaker: card.item.speaker, specs: card.rowSpecs)
            let (uuid, readiness): (String, ActionReadiness) = (key.id, asks ? .needsYou : .ready)
            try await Self.perform(in: openStore) { store in
                guard try store.restoreAction(uuid, as: readiness, press: press) else {
                    throw MeetingActionSourceError.notEditable
                }
            }
            changed()
        }
    }

    /// A decision about one card (everything but Undo, which has `pressUndo`): pressed here, before anything is
    /// awaited. A countdown it voided ends with nothing sent, whether `body` succeeds or not.
    private func decision<T: Sendable>(_ uuid: String, _ body: (ActionPress) async throws -> T) async throws -> T {
        let press = gate.press(.card(uuid))
        do {
            let result = try await body(press)
            await runs.putBackVoided(card: uuid)
            return result
        } catch {
            await runs.putBackVoided(card: uuid)
            throw error
        }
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

    /// What is sent: the card's values as they are drawn, without what this build cannot read and without the user on
    /// their own task (`leftOut`, places among the assignee's people).
    private static func draft(
        of item: ActionItem, target: ActionDraft.Target, account: ActionAccount?, leftOut: IndexSet = []
    ) -> ActionDraft {
        let values = item.fields.compactMap { field -> ActionDraft.FieldValue? in
            if case .unsupported = field.value { return nil }
            var value = field.value
            if field.id == ActionCardContent.assignee, case .people(let people) = value, !leftOut.isEmpty {
                let others = people.indices.filter { !leftOut.contains($0) }.map { people[$0] }
                if others.isEmpty { return nil }
                value = .people(others)
            }
            return ActionDraft.FieldValue(id: field.id, value: value)
        }
        return ActionDraft(
            kind: item.kind, connectorID: item.connectorID, target: target, values: values, account: account,
            descriptionLine: item.guestsInDescription?.line)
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
        /// `MeetingActionMapping.asks`: nothing of it is held, sent or handed over.
        var asks: Bool
        var meeting: ActionGate.Meeting
        /// `MeetingActionMapping.rowSpecs`.
        var rowSpecs: [ActionFieldSpec]
        /// `MeetingActionMapping.userPlaces`.
        var userPlaces: IndexSet
        /// `ActionCardContext.isDraftOnlyForFile`.
        var opensAsDraftOnly: Bool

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
            var item = MeetingActionMapping.item(
                action, speakers: speakers, context: context, selfName: selfName, pluginID: pluginID)
            if isAccountChanged(item, context) { item.notice = MeetingActionMapping.accountChanged }
            var target = ActionDraft.Target.native(action.kind)
            if let tool = action.toolName, let fingerprint = action.schemaFingerprint {
                target = .tool(name: tool, schemaFingerprint: fingerprint)
            }
            result.append(
                Card(
                    item: item, context: context, target: target,
                    askReason: MeetingActionMapping.askReason(of: action),
                    lacksInvitation: action.state == .done && action.receipt?.invitationMissing == true,
                    asks: MeetingActionMapping.asks(action, card: item, specs: context.specs, speakers: speakers),
                    meeting: ActionGate.Meeting(id: action.meetingID, uuid: action.meetingUUID),
                    rowSpecs: MeetingActionMapping.rowSpecs(context.specs, of: action),
                    userPlaces: MeetingActionMapping.userPlaces(action, speakers: speakers),
                    opensAsDraftOnly: context.isDraftOnlyForFile(action)))
        }
        return result
    }

    /// Whether a card that can still be approved would go with another account than it was shown or approved with.
    private func isAccountChanged(_ item: ActionItem, _ context: ActionCardContext) -> Bool {
        let chosen = item.accountChoices.first { $0.id == item.chosenAccountID }
        switch item.state {
        case .ready, .needsYou, .failed, .unknownOutcome: break
        default: return false
        }
        guard let address = (chosen ?? context.account)?.address else { return false }
        return shownAccounts.withLock { shown in
            if let earlier = shown[item.key.id] { return earlier != address }
            shown[item.key.id] = address
            return false
        }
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
            accounts: accounts, account: status.account, needsSystemSettings: status.needsSystemSettings,
            appURL: status.appURL, connection: status.state, sentNote: status.sentNote,
            ownTaskNote: status.ownTaskNote, readiesFileMail: readiesFileMail)
    }

    /// One change of a card. What the connected app says of its fields is asked first; the rest is one transaction:
    /// `check` sees the card as it is then, `write` is guarded again by the store, and the answer is the card afterwards.
    /// A card that now has everything it needs becomes `ready` in the database too, and one that lost something
    /// `needsYou`. So whatever throws here has changed nothing, and two changes never store a state made from each
    /// other's past. A card that asks about a reported withdrawal keeps the question through every change: only the
    /// confirmation (`confirmsPromise`) takes it off, in its own `write`, before the readiness is worked out again.
    private func change(
        _ key: ActionKey, confirmsPromise: Bool = false, answersPeople: Bool = false, changesCard: Bool = true,
        check: @escaping @Sendable (ActionItem, ActionAskReason?) throws -> Void,
        write: @escaping @Sendable (ActionCardChange) throws -> Bool
    ) async throws -> ActionItem {
        let uuid = try uuid(of: key)
        // Refused or failed, it is the user's decision all the same: `decision` has it pressed before the first wait.
        return try await decision(uuid) { press in
            try await apply(
                uuid, press: press, confirmsPromise: confirmsPromise, answersPeople: answersPeople,
                changesCard: changesCard, check: check, write: write)
        }
    }

    private func apply(
        _ uuid: String, press: ActionPress, confirmsPromise: Bool, answersPeople: Bool, changesCard: Bool,
        check: @escaping @Sendable (ActionItem, ActionAskReason?) throws -> Void,
        write: @escaping @Sendable (ActionCardChange) throws -> Bool
    ) async throws -> ActionItem {
        let store = try openStore
        let form = try await Self.perform(in: store) { store in
            guard let action = try store.action(uuid: uuid) else { throw MeetingActionSourceError.notFound }
            return (kind: action.kind, connector: action.connector)
        }
        let context = await context(kind: form.kind, connector: form.connector)
        let (selfName, pluginID, runs) = (settings.selfName, pluginID, runs)
        let item = try await Self.perform(in: store) { store in
            try store.changeAction(uuid, press: press) { card in
                // What is on its way stays as it left. Asked inside the transaction: a draft claims the card before it
                // reads it, so it reads what was written here or this is refused.
                guard !runs.isBusy(uuid) else { throw MeetingActionSourceError.notEditable }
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
                // A confirmation changes nothing on the card, so what else it asks about stays open. Only the
                // confirmed promise may make the card `ready`, and only when nothing else was asked beside it.
                // So does the answer about the guests, where the card waits for a person.
                let changedByUser =
                    changesCard || (confirmsPromise && !before.action.flags.asksBesides)
                    || (answersPeople && before.action.flags.personUnconfirmed)
                let after = try read(changedByUser: changedByUser)
                let row = try read(changedByUser: changedByUser, asksOnRead: false)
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
