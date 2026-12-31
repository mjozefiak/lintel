import Foundation
import LintelKit
import Synchronization

@testable import NotesPlugin

/// An action source that keeps cards in memory and remembers every call. An edit changes the field and the revision;
/// an approval of the current revision puts a calendar event on hold and finishes anything else; a click with another
/// revision starts nothing, like the real source.
final class ScriptedActionSource: ActionSource, Sendable {
    enum Call: Equatable, Sendable {
        case edit(ActionKey, ActionFieldID, ActionValue)
        case chooseAccount(ActionKey, String)
        case chooseOwner(ActionKey, String)
        case approve(ActionKey, revision: String, account: String?)
        case openAsDraft(ActionKey, revision: String, account: String?)
        case confirmAndApprove(ActionKey, ActionFieldID, revision: String, account: String?)
        case confirmAndDraft(ActionKey, ActionFieldID, revision: String, account: String?)
        case undo(ActionKey)
        case dismiss(ActionKey)
        case restore(ActionKey)
        case confirmPromise(ActionKey)
        case confirmNeededFile(ActionKey)
        case confirmChecked(ActionKey)
        case confirmMergedPeople(ActionKey)
        case answerNoGuests(ActionKey, Bool)
        case confirmNotSent(ActionKey)
        case copyText(ActionKey)
        case retryDetection(NoteKey)
        case findActions(NoteKey, ActionAssistant)
        case findFirstActions(NoteKey, ActionAssistant?)
        case chooseAssistant(NoteKey, ActionAssistant)
        case allowActions(NoteKey, ActionAssistant)
        case declineAssistantChoice(NoteKey)
        case searchNoticeWasShown
        case dismissSearchNotice
        case downloadModel(NoteKey)
        case cancelModelDownload
        case useModel(NoteKey)
    }

    private struct State {
        var items: [NoteKey: [ActionItem]] = [:]
        var statuses: [NoteKey: ActionDetectionStatus] = [:]
        var calls: [Call] = []
        var seen: [NoteKey] = []
        var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]
        var readGate: Gate?
        var saveGate: Gate?
        var approveGate: Gate?
        var failingEdits: Set<ActionFieldID> = []
        var approveFails = false
        var dismissFails = false
        var fileAnswerMakesReady = false
        var draftAnswer: ActionState?
        var approveAnswer: ActionState?
        var undoFails = false
        var undoFindsChanges = false
        var undoGate: Gate?
        var inboxGate: Gate?
        var inboxFails = false
        var waiting = 0
        var looks = true
        var finds: Bool?
        var holdDeadline = Date.distantFuture
        var revision = 1
        var offer: ActionAssistant?
        var first: ActionFirstSearch?
        var choice: ActionAssistant?
        var only: ActionOnlyAssistant?
        var model: ActionModelChoice?
        var searchedOnThisMac = false
        var consent: ActionAssistant?
        var clickProblem: ActionAssistantProblem?
        var storedProblem: ActionAssistantProblem?
        var chooseGate: Gate?
        var interrupted = false
        var notice: ActionAssistant?
        var wait: ActionSearchWait?
        var storesAtOnce = false
    }

    let pluginID: PluginID = "meetings"
    let detectorName = "This Mac"
    private let state = Mutex(State())
    /// How many streams of `changes()` were opened and how many ended.
    let subscribed = CountLatch()
    /// How many times the source was told that the user saw a meeting's actions.
    let marked = CountLatch()
    /// How often the information was closed.
    let dismissed = CountLatch()
    let unsubscribed = CountLatch()

    var calls: [Call] { state.withLock { $0.calls } }
    var seen: [NoteKey] { state.withLock { $0.seen } }
    var readGate: Gate? {
        get { state.withLock { $0.readGate } }
        set { state.withLock { $0.readGate = newValue } }
    }
    var saveGate: Gate? {
        get { state.withLock { $0.saveGate } }
        set { state.withLock { $0.saveGate = newValue } }
    }
    var approveGate: Gate? {
        get { state.withLock { $0.approveGate } }
        set { state.withLock { $0.approveGate = newValue } }
    }
    var failingEdits: Set<ActionFieldID> {
        get { state.withLock { $0.failingEdits } }
        set { state.withLock { $0.failingEdits = newValue } }
    }
    var approveFails: Bool {
        get { state.withLock { $0.approveFails } }
        set { state.withLock { $0.approveFails = newValue } }
    }
    var dismissFails: Bool {
        get { state.withLock { $0.dismissFails } }
        set { state.withLock { $0.dismissFails = newValue } }
    }
    /// A card whose file question was the only one is ready once it is answered.
    var fileAnswerMakesReady: Bool {
        get { state.withLock { $0.fileAnswerMakesReady } }
        set { state.withLock { $0.fileAnswerMakesReady = newValue } }
    }
    /// What `openAsDraft` answers without changing the card: a mail app that refused.
    var draftAnswer: ActionState? {
        get { state.withLock { $0.draftAnswer } }
        set { state.withLock { $0.draftAnswer = newValue } }
    }
    var approveAnswer: ActionState? {
        get { state.withLock { $0.approveAnswer } }
        set { state.withLock { $0.approveAnswer = newValue } }
    }
    var undoFindsChanges: Bool {
        get { state.withLock { $0.undoFindsChanges } }
        set { state.withLock { $0.undoFindsChanges = newValue } }
    }
    var undoFails: Bool {
        get { state.withLock { $0.undoFails } }
        set { state.withLock { $0.undoFails = newValue } }
    }
    var undoGate: Gate? {
        get { state.withLock { $0.undoGate } }
        set { state.withLock { $0.undoGate = newValue } }
    }
    /// The answer of `searchOffer`, for every note.
    var offer: ActionAssistant? {
        get { state.withLock { $0.offer } }
        set { state.withLock { $0.offer = newValue } }
    }
    /// The answer of `firstSearch`, for every note.
    var first: ActionFirstSearch? {
        get { state.withLock { $0.first } }
        set { state.withLock { $0.first = newValue } }
    }
    /// The answer of `choiceOffer`, for every note, until it is chosen or declined.
    var choice: ActionAssistant? {
        get { state.withLock { $0.choice } }
        set { state.withLock { $0.choice = newValue } }
    }
    /// The answer of `onlyAssistant`, for every note.
    var only: ActionOnlyAssistant? {
        get { state.withLock { $0.only } }
        set { state.withLock { $0.only = newValue } }
    }
    /// The answer of `modelChoice`, for every note.
    var model: ActionModelChoice? {
        get { state.withLock { $0.model } }
        set { state.withLock { $0.model = newValue } }
    }
    var searchedOnThisMac: Bool {
        get { state.withLock { $0.searchedOnThisMac } }
        set { state.withLock { $0.searchedOnThisMac = newValue } }
    }
    /// The answer of `consentOffer`, for every note, until it is allowed.
    var consent: ActionAssistant? {
        get { state.withLock { $0.consent } }
        set { state.withLock { $0.consent = newValue } }
    }
    /// What a click that chooses or asks Claude throws.
    var clickProblem: ActionAssistantProblem? {
        get { state.withLock { $0.clickProblem } }
        set { state.withLock { $0.clickProblem = newValue } }
    }
    /// What `assistantProblem` answers: why the last search of the meeting did not work.
    var storedProblem: ActionAssistantProblem? {
        get { state.withLock { $0.storedProblem } }
        set { state.withLock { $0.storedProblem = newValue } }
    }
    /// Held while the program is looked at.
    var chooseGate: Gate? {
        get { state.withLock { $0.chooseGate } }
        set { state.withLock { $0.chooseGate = newValue } }
    }
    var holdDeadline: Date {
        get { state.withLock { $0.holdDeadline } }
        set { state.withLock { $0.holdDeadline = newValue } }
    }

    func put(_ items: [ActionItem], for note: NoteKey, status: ActionDetectionStatus? = nil) {
        state.withLock {
            $0.items[note] = items
            $0.statuses[note] = status ?? .ready(count: items.count)
        }
    }

    func item(_ key: ActionKey) -> ActionItem? {
        state.withLock { state in state.items.values.joined().first { $0.key == key } }
    }

    /// The card changed somewhere else (another window): a new revision, announced on `changes()`.
    func changeElsewhere(_ key: ActionKey, _ change: (inout ActionItem) -> Void = { _ in }) {
        mutate(key) { change(&$0) }
        announce()
    }

    func announce() {
        for continuation in state.withLock({ Array($0.continuations.values) }) { continuation.yield() }
    }

    @discardableResult
    private func mutate(_ key: ActionKey, _ change: (inout ActionItem) -> Void) -> ActionItem? {
        state.withLock { state -> ActionItem? in
            for (note, items) in state.items {
                guard let index = items.firstIndex(where: { $0.key == key }) else { continue }
                var item = items[index]
                change(&item)
                state.revision += 1
                item.revision = "\(state.revision)"
                state.items[note]?[index] = item
                return item
            }
            return nil
        }
    }

    private func record(_ call: Call) {
        state.withLock { $0.calls.append(call) }
    }

    func actions(for note: NoteKey) async throws -> [ActionItem] {
        let answer = state.withLock { $0.items[note] ?? [] }
        await readGate?.pass()
        return answer
    }

    /// Held while a test does something else during the look for an action's note.
    var inboxGate: Gate? {
        get { state.withLock { $0.inboxGate } }
        set { state.withLock { $0.inboxGate = newValue } }
    }

    var inboxFails: Bool {
        get { state.withLock { $0.inboxFails } }
        set { state.withLock { $0.inboxFails = newValue } }
    }

    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] {
        await inboxGate?.pass()
        if inboxFails { throw ActionFailure.serverError }
        let all = state.withLock { state in state.items.values.flatMap(\.self) }
            .sorted { $0.key.rawValue < $1.key.rawValue }
        let rest = after.map { after in all.filter { $0.key.rawValue > after.rawValue } } ?? all
        return Array(rest.prefix(limit))
    }
    /// What `waitingCount()` answers: the source alone decides which cards wait.
    var waiting: Int {
        get { state.withLock { $0.waiting } }
        set { state.withLock { $0.waiting = newValue } }
    }
    var looks: Bool {
        get { state.withLock { $0.looks } }
        set { state.withLock { $0.looks = newValue } }
    }
    var looksForActions: Bool { looks }
    /// `nil` answers like the protocol's default.
    var finds: Bool? {
        get { state.withLock { $0.finds } }
        set { state.withLock { $0.finds = newValue } }
    }
    func findsActionsOfNewMeetings() async -> Bool { finds ?? looks }
    func waitingCount() async -> Int { waiting }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.continuations[id] = nil }
            self?.unsubscribed.increment()
        }
        state.withLock { $0.continuations[id] = continuation }
        subscribed.increment()
        return stream
    }

    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        record(.edit(key, field, value))
        await saveGate?.pass()
        if failingEdits.contains(field) { throw ActionFailure.rejected }
        let item = mutate(key) { item in
            guard let index = item.fields.firstIndex(where: { $0.id == field }) else { return }
            item.fields[index].value = value
            item.isEdited = true
        }
        guard let item else { throw ActionFailure.notFound }
        announce()
        return item
    }

    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem {
        record(.chooseOwner(key, candidateID))
        guard let item = mutate(key, { _ in }) else { throw ActionFailure.notFound }
        return item
    }

    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem {
        record(.chooseAccount(key, accountID))
        guard let item = mutate(key, { $0.chosenAccountID = accountID }) else { throw ActionFailure.notFound }
        return item
    }

    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }

    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        record(.approve(key, revision: revision, account: shownAccountID))
        await approveGate?.pass()
        if approveFails { throw ActionFailure.serverError }
        if let approveAnswer {
            announce()
            return approveAnswer
        }
        guard let current = item(key) else { throw ActionFailure.notFound }
        guard current.revision == revision else { return current.state }
        let deadline = holdDeadline
        let item = mutate(key) { item in
            item.state =
                item.kind == .event
                ? .holding(until: deadline)
                : .done(ActionReceiptSummary(line: "Sent", completedAt: Date(timeIntervalSinceReferenceDate: 0)))
        }
        announce()
        return item?.state ?? current.state
    }

    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        record(.openAsDraft(key, revision: revision, account: shownAccountID))
        await approveGate?.pass()
        if let draftAnswer {
            announce()
            return draftAnswer
        }
        guard let current = item(key) else { throw ActionFailure.notFound }
        guard current.revision == revision else { return current.state }
        let item = mutate(key) { item in
            item.state = .done(
                ActionReceiptSummary(
                    line: LocalizedStringResource("actions.done.draft", defaultValue: "Opened as a draft"),
                    completedAt: Date(timeIntervalSinceReferenceDate: 0)))
        }
        announce()
        return item?.state ?? current.state
    }

    func approve(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
    {
        record(.confirmAndApprove(key, field, revision: revision, account: shownAccountID))
        await approveGate?.pass()
        return try confirmed(key, revision: revision)
    }

    func openAsDraft(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
    {
        record(.confirmAndDraft(key, field, revision: revision, account: shownAccountID))
        await approveGate?.pass()
        return try confirmed(key, revision: revision)
    }

    /// As the real source: a card with another revision keeps its question and starts nothing.
    private func confirmed(_ key: ActionKey, revision: String) throws -> ActionState {
        guard let current = item(key) else { throw ActionFailure.notFound }
        guard current.revision == revision else { return current.state }
        let deadline = holdDeadline
        let item = mutate(key) { item in
            item.questions = []
            item.state = .holding(until: deadline)
        }
        announce()
        return item?.state ?? current.state
    }

    func undo(_ key: ActionKey) async throws {
        record(.undo(key))
        await undoGate?.pass()
        if undoFindsChanges { throw ActionChangedSinceMade() }
        if undoFails { throw ActionFailure.serverError }
        mutate(key) { $0.state = .ready }
        announce()
    }

    func dismiss(_ key: ActionKey) async throws {
        record(.dismiss(key))
        if dismissFails { throw ActionFailure.serverError }
        mutate(key) { $0.state = .dismissed }
        announce()
    }

    func restore(_ key: ActionKey) async throws {
        record(.restore(key))
        mutate(key) { $0.state = .ready }
        announce()
    }

    func confirmPromise(_ key: ActionKey) async throws -> ActionItem {
        record(.confirmPromise(key))
        guard let item = mutate(key, { $0.questions.removeAll { $0.kind == .withdrawnPromise } }) else {
            throw ActionFailure.notFound
        }
        announce()
        return item
    }

    func confirmChecked(_ key: ActionKey) async throws -> ActionItem {
        record(.confirmChecked(key))
        let kinds: [ActionQuestion.Kind] = [.modelOnThisMac, .modelOnServer, .modelNotRecorded]
        guard
            let item = mutate(
                key,
                { item in
                    item.questions.removeAll { kinds.contains($0.kind) }
                    if item.questions.isEmpty { item.state = .ready }
                })
        else { throw ActionFailure.notFound }
        announce()
        return item
    }

    func answerNoGuests(_ key: ActionKey, _ isNone: Bool) async throws -> ActionItem {
        record(.answerNoGuests(key, isNone))
        let field = ActionFieldID(rawValue: "guests")
        let answer = mutate(key) { item in
            item.hasNoGuestsAnswer = isNone
            item.questions.removeAll { $0.kind == .emptyGuestList }
            if !isNone { item.questions.append(ActionQuestion(kind: .emptyGuestList, field: field)) }
            item.state = item.questions.isEmpty ? .ready : .needsYou
        }
        guard let item = answer else { throw ActionFailure.notFound }
        announce()
        return item
    }

    func confirmMergedPeople(_ key: ActionKey) async throws -> ActionItem {
        record(.confirmMergedPeople(key))
        let answer = mutate(key) { item in
            item.questions.removeAll { $0.kind == .maybeTwoMatters }
            if item.questions.isEmpty { item.state = .ready }
        }
        guard let item = answer else { throw ActionFailure.notFound }
        announce()
        return item
    }

    func confirmNotSent(_ key: ActionKey) async throws -> ActionItem {
        record(.confirmNotSent(key))
        let answer = mutate(key) { item in
            item.questions.removeAll { $0.kind == .unconfirmedSend || $0.kind == .unconfirmedIssue }
            if item.questions.isEmpty { item.state = .ready }
        }
        guard let item = answer else { throw ActionFailure.notFound }
        announce()
        return item
    }

    func confirmNeededFile(_ key: ActionKey) async throws -> ActionItem {
        record(.confirmNeededFile(key))
        let ready = fileAnswerMakesReady
        let answer = mutate(key) { item in
            item.questions.removeAll { $0.kind == .missingFile }
            if ready, item.questions.isEmpty { item.state = .ready }
        }
        guard let item = answer else {
            throw ActionFailure.notFound
        }
        announce()
        return item
    }

    func copyText(_ key: ActionKey) async throws { record(.copyText(key)) }
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        throw ActionFailure.notConnected
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        throw ActionFailure.unsupported
    }
    func markSeen(_ note: NoteKey) async {
        state.withLock { $0.seen.append(note) }
        marked.increment()
    }
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus {
        state.withLock { $0.statuses[note] ?? .none }
    }
    func retryDetection(for note: NoteKey) async throws { record(.retryDetection(note)) }
    /// The information of `searchNotice`, until it is closed, and why a meeting waits (`searchWait`).
    var notice: ActionAssistant? {
        get { state.withLock { $0.notice } }
        set { state.withLock { $0.notice = newValue } }
    }
    var wait: ActionSearchWait? {
        get { state.withLock { $0.wait } }
        set { state.withLock { $0.wait = newValue } }
    }
    func searchNotice() async -> ActionAssistant? { notice }
    func searchNoticeWasShown() async { record(.searchNoticeWasShown) }
    func dismissSearchNotice() async {
        record(.dismissSearchNotice)
        notice = nil
        dismissed.increment()
    }
    func searchWait(for note: NoteKey) async -> ActionSearchWait? { wait }
    func searchOffer(for note: NoteKey) async -> ActionAssistant? { offer }
    func findActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        record(.findActions(note, assistant))
        try await lookAtTheProgram()
    }
    func firstSearch(for note: NoteKey) async -> ActionFirstSearch? {
        let answer = first
        await readGate?.pass()
        return answer
    }
    func findFirstActions(for note: NoteKey, with assistant: ActionAssistant?) async throws {
        record(.findFirstActions(note, assistant))
        try await lookAtTheProgram()
    }
    func choiceOffer(for note: NoteKey) async -> ActionAssistant? { choice }
    func onlyAssistant(for note: NoteKey) async -> ActionOnlyAssistant? { only }
    func modelChoice(for note: NoteKey) async -> ActionModelChoice? { model }
    func downloadModel(for note: NoteKey) async { record(.downloadModel(note)) }
    func cancelModelDownload() async { record(.cancelModelDownload) }
    func useModel(for note: NoteKey) async { record(.useModel(note)) }
    func searchedByTheModelOnThisMac(_ note: NoteKey) async -> Bool { searchedOnThisMac }
    func chooseAssistant(_ assistant: ActionAssistant, for note: NoteKey) async throws {
        record(.chooseAssistant(note, assistant))
        try await lookAtTheProgram()
        choice = nil
    }
    func declineAssistantChoice(for note: NoteKey) async {
        record(.declineAssistantChoice(note))
        choice = nil
        consent = nil
    }
    /// Whether "Not now" is stored at the call, as the real source does.
    var storesAtOnce: Bool {
        get { state.withLock { $0.storesAtOnce } }
        set { state.withLock { $0.storesAtOnce = newValue } }
    }
    @MainActor func declineAssistantChoiceAtOnce(for note: NoteKey) -> Task<Void, Never>? {
        guard storesAtOnce else { return nil }
        record(.declineAssistantChoice(note))
        choice = nil
        consent = nil
        return Task {}
    }
    func consentOffer(for note: NoteKey) async -> ActionAssistant? { consent }
    func allowActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        record(.allowActions(note, assistant))
        try await lookAtTheProgram()
        consent = nil
    }
    func assistantProblem(for note: NoteKey) async -> ActionAssistantProblem? { storedProblem }
    /// The answer of `searchWasInterrupted`, for every note.
    var interrupted: Bool {
        get { state.withLock { $0.interrupted } }
        set { state.withLock { $0.interrupted = newValue } }
    }
    func searchWasInterrupted(for note: NoteKey) -> Bool { interrupted }

    /// As the real source: a cancelled look stores nothing.
    private func lookAtTheProgram() async throws {
        await chooseGate?.pass()
        try Task.checkCancellation()
        if let clickProblem { throw clickProblem }
    }
}

/// Cards of two fictional meetings.
enum ActionCards {
    static let note = NoteKey(pluginID: "meetings", id: "one")
    static let other = NoteKey(pluginID: "meetings", id: "two")

    static func key(_ id: String) -> ActionKey { ActionKey(pluginID: "meetings", id: id) }

    static func mail(_ id: String = "mail", note: NoteKey = ActionCards.note) -> ActionItem {
        item(
            id, note: note, kind: .mail, connector: "mail.draft",
            fields: [
                ActionField(
                    id: ActionFieldID(rawValue: "to"), label: .verbatim("To"), type: .people,
                    value: .people([ActionPerson(name: "Ada", address: "ada@example.com")]), isRequired: true),
                ActionField(
                    id: ActionFieldID(rawValue: "subject"), label: .verbatim("Subject"), type: .text,
                    value: .text("Recap"), isRequired: true),
            ])
    }

    static func issue(_ id: String = "issue", note: NoteKey = ActionCards.note) -> ActionItem {
        item(
            id, note: note, kind: .task, connector: "jira",
            fields: [
                ActionField(
                    id: ActionFieldID(rawValue: "title"), label: .verbatim("Title"), type: .text,
                    value: .text("Export"), isRequired: true)
            ])
    }

    static func event(_ id: String = "event", note: NoteKey = ActionCards.note) -> ActionItem {
        item(
            id, note: note, kind: .event, connector: "calendar.mac",
            fields: [
                ActionField(
                    id: ActionFieldID(rawValue: "title"), label: .verbatim("Title"), type: .text, value: .text("Review")
                ),
                ActionField(
                    id: ActionFieldID(rawValue: "when"), label: .verbatim("When"), type: .timeRange,
                    value: .timeRange(
                        ActionTimeRange(
                            start: Date(timeIntervalSinceReferenceDate: 3_600),
                            end: Date(timeIntervalSinceReferenceDate: 5_400))),
                    isRequired: true),
            ])
    }

    private static func item(
        _ id: String, note: NoteKey, kind: ActionKind, connector: String, fields: [ActionField]
    ) -> ActionItem {
        ActionItem(
            key: key(id), noteKey: note, kind: kind, connectorID: ConnectorID(rawValue: connector), title: "Card \(id)",
            quote: ActionQuote(text: "I will do it."), speaker: ActionSpeaker(name: "You", role: .self),
            fields: fields, layout: .native(kind), viaLine: "Via", revision: "1", state: .ready,
            createdAt: Date(timeIntervalSinceReferenceDate: 0))
    }
}
