import Foundation
import LintelKit
import LintelUI
import Observation
import SwiftUI

/// The Actions tab of the previewed meeting (LIN-59). It draws what the plugin's `ActionSource` answers and sends the
/// user's clicks to it; what may be sent is the source's to decide. The Notes section follows one note at a time.
@MainActor
@Observable
final class ActionsModel {
    /// What the model reaches outside the section.
    struct Ports {
        /// The active plugins' action sources (`PluginContext.actionSources`).
        var sources: @MainActor () -> [any ActionSource] = { [] }
        var connectors: any ActionConnectors = NoConnectors()
        var clock: any Clock<Duration> = ContinuousClock()
        var now: @Sendable () -> Date = { Date() }
        var openSettings: @MainActor () -> Void = {}
        var openRoute: @MainActor (WorkspaceRoute) -> Bool = { _ in false }
        var openURL: @MainActor (URL) -> Void = { _ in }
        /// Puts a command of ours on the pasteboard ("Copy Command").
        var copyText: @MainActor (String) -> Void = { _ in }
        /// The sentence over each meeting's actions in the inbox; a note that is not listed gets none.
        var meetings: @MainActor (Set<NoteKey>) async throws -> [NoteKey: String] = { _ in [:] }
        /// The context's `noteSourcesChanged`, one stream per call: a plugin was switched on or off.
        var sourceSetChanges: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
        /// No source looks for actions any more, so the inbox is not offered.
        var actionsGone: @MainActor () -> Void = {}
    }

    /// The short line at the bottom of the window: the countdown of an approved action with Undo, or what just
    /// happened. It belongs to its card, not to the note on screen.
    struct Toast: Equatable {
        enum Phase: Equatable { case waiting, done, dismissed, unchanged }
        var id: Int
        var phase: Phase
        var item: ActionItem
    }

    /// How long a line that needs no answer stays.
    static let toastTime = Duration.seconds(6)

    /// One change of a card on its way to the source.
    enum Change: Equatable {
        case field(ActionFieldID, ActionValue)
        case owner(String)
        case account(String)

        /// A later change of the same thing takes the place of an earlier one that is not stored yet.
        fileprivate var slot: String {
            switch self {
            case .field(let id, _): "field \(id.rawValue)"
            case .owner: "owner"
            case .account: "account"
            }
        }
    }

    /// What the user changed on a card and the source has not stored: waiting, on its way, or refused.
    private struct Unsaved {
        var queue: [Change] = []
        var sending: Change?
        var failed: [Change] = []

        var isEmpty: Bool { queue.isEmpty && sending == nil && failed.isEmpty }
        /// In the order they were made.
        var all: [Change] { failed + (sending.map { [$0] } ?? []) + queue }
    }

    /// The connector ids are the app's (`LintelConnectors`), which this target does not see.
    private static let macCalendar = ConnectorID(rawValue: "calendar.mac")
    private static let macMailDraft = ConnectorID(rawValue: "mail.draft")
    private static let calendarPrivacy =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        ?? URL(filePath: "/System/Applications/System Settings.app")

    private let ports: Ports

    /// The note on screen whose actions are followed; `nil` when none is.
    private(set) var note: NoteKey?
    /// The note whose actions were read last.
    private(set) var loadedNote: NoteKey?
    private(set) var status: ActionDetectionStatus = .none
    /// The note's first search was cut off (`ActionSource.searchWasInterrupted`): its tab stands although
    /// `status` is `none`.
    private(set) var isInterrupted = false
    /// The assistant that would look for the followed note's actions on a click (`ActionSource.searchOffer`).
    private(set) var searchOffer: ActionAssistant?
    /// Why that click is needed, where the meeting's age is the reason (`ActionSource.searchWait`).
    private(set) var searchWait: ActionSearchWait?
    /// The search of a note nobody looked at (`ActionSource.firstSearch`): its tab stands although `status` is `none`.
    private(set) var firstSearch: ActionFirstSearch?
    /// What a source has to tell once (`ActionSource.searchNotice`), and which source it is.
    struct SearchNotice: Equatable {
        var pluginID: PluginID
        var assistant: ActionAssistant
    }
    private(set) var searchNotice: SearchNotice?
    /// Whether a source looks at the next meeting by itself (`ActionSource.findsActionsOfNewMeetings`): only then may
    /// a screen promise its actions. `false` until read.
    private(set) var findsNewMeetingActions = false
    @ObservationIgnored private var newMeetingReads = 0
    @ObservationIgnored private var noticeReads = 0
    /// The assistant that waits for a yes before it may look at all (`ActionSource.consentOffer`).
    private(set) var consentOffer: ActionAssistant?
    /// The assistant the user can choose on this tab while nothing was chosen (`ActionSource.choiceOffer`).
    private(set) var choiceOffer: ActionAssistant?
    /// Set while that one is the only assistant there is (`ActionSource.onlyAssistant`).
    private(set) var onlyAssistant: ActionOnlyAssistant?
    /// The model on this Mac as a way beside it (`ActionSource.modelChoice`).
    private(set) var modelChoice: ActionModelChoice?
    private(set) var searchedOnThisMac = false
    /// Where that choice stands: its buttons, or what is sent with "Use Claude" under it.
    private(set) var choiceStep = ActionWriterChoice.Step.options
    /// A click that chooses Claude is looking at its program.
    private(set) var isCheckingAssistant = false
    /// Why the last such click stored nothing.
    private var clickProblem: ActionAssistantProblem?
    /// Why the followed note's search failed (`ActionSource.assistantProblem`).
    private var searchProblem: ActionAssistantProblem?
    @ObservationIgnored private var assistantCheck: Task<Void, Never>?
    private var stored: [ActionItem] = []
    /// The one card that is open.
    private(set) var openKey: ActionKey?
    /// Cards dismissed from their closed row, each as it was then: the row keeps its place and size until the card is
    /// brought back or another note is followed.
    private(set) var dismissedInPlace: [ActionKey: ActionItem] = [:]
    /// A row was dismissed where it stands: a read opens no card by itself, or the rows would move under the pointer.
    @ObservationIgnored private var keepsClosed = false
    /// The action a route asked for, until its note's cards are read.
    private var wanted: (key: ActionKey, note: NoteKey)?
    /// The note whose Actions tab is chosen; a meeting opens on Notes.
    private var tabNote: NoteKey?
    /// The inbox is on screen: the cards followed are those of every meeting, and `note` is `nil`.
    private(set) var isInbox = false
    private var inboxMeetings: [NoteKey: String] = [:]
    private var inboxRead = ActionsInboxContent.Read.reading
    private var connections: [ConnectorID: ConnectionStatusSummary] = [:]
    /// An app that takes a task is among those a meeting's actions go to (`ActionConnectors.targets()`).
    private var takesTasks = false
    /// How many actions wait, for the sidebar's row; `nil` while no source looks for actions, so there is no row.
    private(set) var sidebarWaiting: Int?
    @ObservationIgnored private var sidebarReads = 0
    private var preferredAccount: ActionAccount?
    private(set) var now: Date
    private var unsaved: [ActionKey: Unsaved] = [:]
    /// Cards whose approval or draft is under way.
    private var acting: Set<ActionKey> = []
    /// The text of fields that cannot be read as their value, as typed.
    private var typed: [ActionKey: [ActionFieldID: String]] = [:]
    /// Text in the "add" box of a list field, not added yet, and why it could not be.
    private var entries: [ActionKey: [ActionFieldID: String]] = [:]
    private var entryProblems: [ActionKey: [ActionFieldID: String]] = [:]
    private var entryTargets: [ActionKey: [ActionFieldID: ActionPersonSlot]] = [:]
    private var addressEntries: [ActionKey: [ActionFieldID: [ActionPersonSlot: String]]] = [:]
    private var addressProblems: [ActionKey: [ActionFieldID: [ActionPersonSlot: String]]] = [:]
    /// The last click a card could not take, because it still asks something.
    private var asked: (key: ActionKey, click: ActionAskedClick)?
    /// Cards whose missing file the user answered by asking for a draft: they stay draft-only.
    private var filesAnswered: [ActionKey: String] = [:]
    /// Cards whose draft did not open, by the revision that was asked for.
    private var failedDrafts: [ActionKey: String] = [:]
    /// What was last asked of each card: "Try Again" repeats that and nothing else.
    private var lastSends: [ActionKey: ActionSend] = [:]
    /// Finished cards whose removal did not work, until the next try.
    /// Cards whose Undo removed nothing: `true` where the thing changed since it was made, which the card names.
    private var failedUndos: [ActionKey: Bool] = [:]
    private(set) var toast: Toast?
    /// Whether the window of the section is on screen: cards that arrive under a chosen tab are seen only then.
    var isOnScreen = false {
        didSet { if isOnScreen { markShown() } }
    }
    /// The cards the source was told about, or is about to be.
    @ObservationIgnored private var shownKeys: Set<ActionKey> = []
    /// Grows with every click that gives the tab the keyboard (Command-Return, Command-Delete).
    private(set) var keyboardRequests = 0
    @ObservationIgnored private var savers: [ActionKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var toasts = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Grows with every change of the followed note, so a late answer about another one is dropped.
    @ObservationIgnored private var epoch = 0
    /// The epoch being read, and whether something changed while it was.
    @ObservationIgnored private var reading: Int?
    @ObservationIgnored private var readAgain = false

    init(ports: Ports = Ports()) {
        self.ports = ports
        now = ports.now()
    }

    private func source(of pluginID: PluginID) -> (any ActionSource)? {
        ports.sources().first { $0.pluginID == pluginID }
    }

    // MARK: - The followed note

    /// Reads the note's actions and keeps them current until the task is cancelled: one subscription to its source's
    /// changes, and one to the connected apps'.
    func follow(_ note: NoteKey?) async {
        show(note)
        guard let note, let source = source(of: note.pluginID) else { return }
        // Both streams are opened before the first read, so no change between them is lost.
        let changes = source.changes()
        let apps = ports.connectors.changes()
        await reload()
        async let connected: Void = reload(on: apps)
        await reload(on: changes)
        await connected
    }

    private func reload(on changes: AsyncStream<Void>) async {
        for await _ in changes { await reload() }
    }

    private func show(_ note: NoteKey?) {
        guard note != self.note || isInbox else { return }
        isInbox = false
        // Another note starts on Notes. No note (nothing chosen, the inbox) keeps the choice for the way back. The
        // list and the full window follow the same note, so the choice and the open card go with it between them.
        if let note, note != tabNote { tabNote = nil }
        if let note, note != wanted?.note { wanted = nil }
        self.note = note
        epoch += 1
        loadedNote = nil
        status = .none
        isInterrupted = false
        searchOffer = nil
        searchWait = nil
        firstSearch = nil
        consentOffer = nil
        choiceOffer = nil
        onlyAssistant = nil
        modelChoice = nil
        searchedOnThisMac = false
        choiceStep = .options
        isCheckingAssistant = false
        clickProblem = nil
        searchProblem = nil
        stored = []
        openKey = nil
        dismissedInPlace = [:]
        keepsClosed = false
        shownKeys = []
    }

    /// Reads what is followed again. A call while one is under way makes it read once more.
    func reload() async {
        guard !isInbox else { return await reloadInbox() }
        let epoch = epoch
        guard reading != epoch else {
            readAgain = true
            return
        }
        reading = epoch
        repeat {
            readAgain = false
            guard let note, let source = source(of: note.pluginID) else { break }
            let status = source.detectionStatus(for: note)
            let interrupted = status == .none && source.searchWasInterrupted(for: note)
            // A read that fails keeps the cards on screen: an empty list would say that all is done.
            let items = try? await source.actions(for: note)
            var connections: [ConnectorID: ConnectionStatusSummary] = [:]
            for connector in Set((items ?? []).map(\.connectorID)) {
                connections[connector] = await ports.connectors.status(of: connector)
            }
            let account = await ports.connectors.preferredMailAccount()
            let tasks = await ports.connectors.targets().takesTasks
            let offer = await source.searchOffer(for: note)
            // A meeting that waits may have a click of its own too (the model on this Mac, an older meeting).
            let waits = if case .needsWriter = status { true } else { false }
            let first = waits || status == .none && !interrupted ? await source.firstSearch(for: note) : nil
            let wait = offer == nil && first == nil ? nil : await source.searchWait(for: note)
            let question = await source.consentOffer(for: note)
            let choice = await source.choiceOffer(for: note)
            let only = await source.onlyAssistant(for: note)
            let onThisMac = await source.modelChoice(for: note)
            let searchedHere = status == .empty ? await source.searchedByTheModelOnThisMac(note) : false
            let problem = await source.assistantProblem(for: note)
            guard epoch == self.epoch else { return }
            // A search began while this was read: the old `none` without an offer would take the tab away for a moment.
            if status == .none, source.detectionStatus(for: note) != .none { readAgain = true }
            // Something changed meanwhile: what was read may be older than what is on screen.
            if readAgain { continue }
            self.status = status
            isInterrupted = interrupted
            searchOffer = offer
            searchWait = wait
            firstSearch = first
            consentOffer = question
            choiceOffer = choice
            onlyAssistant = only
            modelChoice = onThisMac
            searchedOnThisMac = searchedHere
            searchProblem = problem
            // A choice that is not offered any more starts at its buttons the next time.
            if choice == nil && onThisMac == nil { choiceStep = .options }
            if let items { stored = items }
            self.connections.merge(connections) { _, new in new }
            preferredAccount = account
            takesTasks = tasks
            now = ports.now()
            loadedNote = note
            for item in stored { track(item) }
            openWanted()
            if wanted?.note == note { wanted = nil }
            if isTabSelected, openKey == nil, !keepsClosed { openKey = firstOpenable }
            markShown()
            if isCounting { tick() }
        } while readAgain
        if reading == epoch { reading = nil }
    }

    // MARK: - The information about a search that runs by itself

    /// Keeps the information, and what may be promised of the next meeting, current until the task is cancelled.
    func followSearchNotice() async {
        await followSources(
            { [ports] in ports.sources().map { $0.changes() } },
            read: { [weak self] in
                await self?.readSearchNotice()
                await self?.readNewMeetingSearch()
            })
    }

    func readNewMeetingSearch() async {
        newMeetingReads += 1
        let read = newMeetingReads
        var found = false
        for source in ports.sources() where !found {
            found = await source.findsActionsOfNewMeetings()
        }
        // A newer read has answered, or will.
        guard read == newMeetingReads else { return }
        findsNewMeetingActions = found
    }

    func readSearchNotice() async {
        noticeReads += 1
        let read = noticeReads
        var found: SearchNotice?
        for source in ports.sources() where found == nil {
            found = await source.searchNotice().map { SearchNotice(pluginID: source.pluginID, assistant: $0) }
        }
        // A newer read has answered, or will.
        guard read == noticeReads else { return }
        searchNotice = found
    }

    /// The information is in a window that is shown.
    @discardableResult
    func searchNoticeWasShown() -> Task<Void, Never>? {
        guard let notice = searchNotice, let source = source(of: notice.pluginID) else { return nil }
        return Task { await source.searchNoticeWasShown() }
    }

    /// Its close button.
    @discardableResult
    func dismissSearchNotice() -> Task<Void, Never>? {
        guard let notice = searchNotice, let source = source(of: notice.pluginID) else { return nil }
        noticeReads += 1
        searchNotice = nil
        return Task {
            await source.dismissSearchNotice()
            await readSearchNotice()
        }
    }

    /// Its button: Settings → Meetings at the card of the actions. It does not close the information.
    func openNoticeSettings() {
        guard let notice = searchNotice else { return }
        if !ports.openRoute(.showActionsSettings(notice.pluginID)) { ports.openSettings() }
    }

    // MARK: - The inbox

    /// How many cards one page of a source's inbox is asked for.
    static let inboxPageSize = 100

    /// The cards are on screen: under the chosen tab of the meeting, or in the inbox.
    private var showsCards: Bool { isTabSelected || isInbox }

    /// Reads the actions of every meeting and keeps them current until the task is cancelled. It is the same list of
    /// cards as the tab's, so a change, a click or a countdown of one is the same in both.
    func followInbox() async {
        showInbox()
        await followSources(
            { [ports] in ports.sources().map { $0.changes() } + [ports.connectors.changes()] },
            read: { [weak self] in await self?.reload() })
    }

    /// Keeps the sidebar's row current until the task is cancelled. It only counts: nothing is read as seen.
    func followSidebar() async {
        await followSources(
            { [ports] in ports.sources().map { $0.changes() } },
            read: { [weak self] in await self?.readSidebar() })
    }

    /// The same number as the Start screen's: the sum of every source's `waitingCount()`.
    func readSidebar() async {
        sidebarReads += 1
        let read = sidebarReads
        let sources = ports.sources()
        var waiting: Int?
        if sources.contains(where: \.looksForActions) {
            var count = 0
            for source in sources { count += await source.waitingCount() }
            waiting = count
        }
        // A newer read has answered, or will.
        guard read == sidebarReads else { return }
        sidebarWaiting = waiting
        if waiting == nil { ports.actionsGone() }
    }

    /// Reads now and again after every change the streams of `changes` bring, with new streams when the set of
    /// active plugins changes.
    private func followSources(
        _ changes: () -> [AsyncStream<Void>], read: @escaping @MainActor @Sendable () async -> Void
    ) async {
        var again = true
        while again, !Task.isCancelled {
            // The streams are opened before the read, so no change between them is lost.
            let sourceSet = ports.sourceSetChanges()
            let streams = changes()
            await read()
            again = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in sourceSet { return true }
                    return false
                }
                for stream in streams {
                    group.addTask {
                        for await _ in stream { await read() }
                        return false
                    }
                }
                while let sourceSetChanged = await group.next() {
                    guard sourceSetChanged else { continue }
                    group.cancelAll()
                    return true
                }
                return false
            }
        }
    }

    private func showInbox() {
        guard !isInbox else { return }
        show(nil)
        isInbox = true
        epoch += 1
        loadedNote = nil
        status = .none
        isInterrupted = false
        stored = []
        openKey = nil
        inboxMeetings = [:]
        inboxRead = .reading
        shownKeys = []
    }

    private func reloadInbox() async {
        let epoch = epoch
        guard reading != epoch else {
            readAgain = true
            return
        }
        reading = epoch
        repeat {
            readAgain = false
            var found: [ActionItem] = []
            var meetings: [NoteKey: String] = [:]
            // A read that fails keeps what is on screen: an empty inbox would say that nothing waits.
            var failed = false
            do {
                for source in ports.sources() { found += try await Self.everyCard(of: source) }
                meetings = try await ports.meetings(Set(found.map(\.noteKey)))
            } catch {
                failed = true
            }
            var connections: [ConnectorID: ConnectionStatusSummary] = [:]
            for connector in Set(found.map(\.connectorID)) {
                connections[connector] = await ports.connectors.status(of: connector)
            }
            let account = await ports.connectors.preferredMailAccount()
            guard epoch == self.epoch else { return }
            // Something changed meanwhile: what was read may be older than what is on screen.
            if readAgain { continue }
            if failed {
                inboxRead = .failed
            } else {
                stored = found
                inboxMeetings = meetings
                inboxRead = .done
            }
            self.connections.merge(connections) { _, new in new }
            preferredAccount = account
            now = ports.now()
            for item in stored { track(item) }
            pickInInbox()
            markShown()
            if isCounting { tick() }
        } while readAgain
        if reading == epoch { reading = nil }
    }

    /// Every page of a source's inbox.
    private static func everyCard(of source: any ActionSource) async throws -> [ActionItem] {
        var found: [ActionItem] = []
        var seen: Set<ActionKey> = []
        var cursor: ActionKey?
        while true {
            try Task.checkCancellation()
            let page = try await source.inbox(after: cursor, limit: inboxPageSize)
            // A page that brings nothing new ends the reading, also from a source that ignores the cursor.
            let new = page.filter { seen.insert($0.key).inserted }
            guard let last = new.last else { return found }
            found += new
            cursor = last.key
        }
    }

    /// The meetings' groups in the order their actions came, newest meeting first.
    private var inboxGroups: [ActionsInboxContent.Group] {
        var groups: [ActionsInboxContent.Group] = []
        var index: [NoteKey: Int] = [:]
        for item in items {
            // No note, no group: its meeting is in Recently deleted or gone.
            guard let title = inboxMeetings[item.noteKey] else { continue }
            if let at = index[item.noteKey] {
                groups[at].items.append(item)
            } else {
                index[item.noteKey] = groups.count
                groups.append(ActionsInboxContent.Group(id: item.noteKey, title: title, items: [item]))
            }
        }
        return groups
    }

    /// One card is always picked while there is any: the one picked before, else the first that can be acted on.
    private func pickInInbox() {
        let listed = inboxGroups.flatMap(\.items)
        guard !listed.contains(where: { $0.key == openKey }) else { return }
        openKey = (listed.first(where: Self.canOpen) ?? listed.first)?.key
    }

    /// A click on a row of the inbox.
    func pick(_ key: ActionKey) {
        openKey = key
        keyboardRequests += 1
    }

    /// The inbox showed them: each source is told once per card, or its answer would make the inbox read again for
    /// ever.
    private func markInboxShown() {
        for group in inboxGroups where !group.items.allSatisfy({ shownKeys.contains($0.key) }) {
            shownKeys.formUnion(group.items.map(\.key))
            guard let source = source(of: group.id.pluginID) else { continue }
            Task { await source.markSeen(group.id) }
        }
    }

    var inboxContent: ActionsInboxContent {
        let groups = inboxGroups
        return ActionsInboxContent(
            groups: groups,
            contexts: Dictionary(
                groups.flatMap(\.items).map { ($0.key, context(of: $0)) }, uniquingKeysWith: { first, _ in first }),
            selected: openKey,
            // The inbox takes nothing out by its own age; an action goes when its meeting does, and the footer says so.
            keptDays: nil, read: inboxRead)
    }

    /// The clicks of the picked card in the inbox; its quote leads to the meeting's transcript.
    func inboxCardHandlers(
        _ key: ActionKey, showTranscript: @escaping @MainActor (NoteKey, ActionQuote?) -> Void,
        nameSpeaker: @escaping @MainActor (NoteKey, String) -> Void = { _, _ in }
    ) -> ActionCardHandlers {
        var card = cardHandlers(key)
        if let note = items.first(where: { $0.key == key })?.noteKey {
            card.showInTranscript = { showTranscript(note, $0) }
            card.nameSpeaker = { nameSpeaker(note, $0) }
        }
        return card
    }

    // MARK: - A route's action

    /// Its note's tab on Actions with this card open, at once or when the note is read. What the user changed on a
    /// card and is not stored yet is kept by the card's key, so it goes on being saved.
    func open(_ key: ActionKey, of note: NoteKey) {
        wanted = (key, note)
        openWanted()
    }

    private func openWanted() {
        guard let wanted, wanted.note == loadedNote, stored.contains(where: { $0.key == wanted.key }),
            let source = source(of: wanted.note.pluginID)
        else { return }
        self.wanted = nil
        tabNote = wanted.note
        openKey = wanted.key
        keyboardRequests += 1
        shownKeys = Set(stored.map(\.key))
        Task { await source.markSeen(wanted.note) }
    }

    // MARK: - The tab

    var isTabSelected: Bool { note != nil && tabNote == note }

    /// `note` has something to show under an Actions tab: the tab stands beside the list and in the full window.
    func offersTab(for note: NoteKey?) -> Bool {
        note != nil && note == loadedNote && (status != .none || isInterrupted || firstSearch != nil)
    }

    /// The cards that have something left to open.
    private var firstOpenable: ActionKey? { items.first(where: Self.canOpen)?.key }

    static func canOpen(_ item: ActionItem) -> Bool {
        switch item.state {
        case .holding, .running, .done, .dismissed: false
        default: true
        }
    }

    /// Chooses or leaves the tab. Choosing it tells the source the user saw the actions.
    @discardableResult
    func selectTab(_ selected: Bool) -> Task<Void, Never>? {
        guard selected, let note, let source = source(of: note.pluginID) else {
            tabNote = nil
            return nil
        }
        tabNote = note
        keepsClosed = false
        if openKey == nil { openKey = firstOpenable }
        keyboardRequests += 1
        shownKeys = loadedNote == note ? Set(stored.map(\.key)) : []
        // A meeting nobody searched has nothing to see, and opening its tab writes nothing.
        if loadedNote == note, firstSearch != nil { return nil }
        return Task { await source.markSeen(note) }
    }

    /// Cards that came while their tab was already chosen and on screen were seen as well: without this the menu
    /// bar dot would light while the user looks at them, and stay until the tab is chosen again.
    private func markShown() {
        guard isOnScreen else { return }
        if isInbox { return markInboxShown() }
        guard isTabSelected, loadedNote == note, let note, let source = source(of: note.pluginID)
        else { return }
        let keys = Set(stored.map(\.key))
        guard !keys.isSubset(of: shownKeys) else { return }
        shownKeys = keys
        Task { await source.markSeen(note) }
    }

    func toggle(_ key: ActionKey) {
        openKey = openKey == key ? nil : key
        keyboardRequests += 1
    }

    /// The next card that waits, after the one the user is done with. In the inbox the card stays picked: it is
    /// the only one on screen, and what became of it is said on it.
    private func openNext(after key: ActionKey) {
        guard openKey == key, !isInbox else { return }
        let items = items
        let index = items.firstIndex { $0.key == key } ?? 0
        let following = items.dropFirst(index + 1) + items.prefix(index)
        openKey = following.first(where: Self.canOpen)?.key
    }

    // MARK: - What the views draw

    /// The cards as the screen shows them: what the user changed reads as changed before it is stored, so no typed
    /// text is lost and a second change builds on the first.
    var items: [ActionItem] { stored.map(changed) }

    private func changed(_ item: ActionItem) -> ActionItem {
        guard let changes = unsaved[item.key]?.all else { return item }
        var item = item
        for change in changes {
            switch change {
            case .field(let id, let value):
                if let index = item.fields.firstIndex(where: { $0.id == id }) { item.fields[index].value = value }
            case .account(let account): item.chosenAccountID = account
            case .owner: break
            }
        }
        return item
    }

    /// Something of the card is not stored yet, or a click on it is under way: nothing of it can be sent.
    private func isLocked(_ key: ActionKey) -> Bool { unsaved[key] != nil || acting.contains(key) }

    func context(of item: ActionItem) -> ActionCardContext {
        var context = ActionCardContext(
            appName: connections[item.connectorID]?.appName ?? item.connectorID.rawValue, account: account(of: item))
        context.hasMailAccount = preferredAccount != nil
        context.suggestedFields = Set(item.fields.filter(\.isSuggested).map(\.id))
        context.accessDenied = item.needsSystemSettings
        context.isDisconnected = connections[item.connectorID].map { $0.state != .connected } ?? false
        // The calendar of this Mac sends no invitations; macOS may also refuse it only at the approve.
        if item.connectorID == Self.macCalendar {
            context.hasCalendarAccount = false
            if item.state == .failed(.forbidden) { context.accessDenied = true }
        }
        context.typedText = typed[item.key] ?? [:]
        if failedDrafts[item.key] == item.revision { context.draftFailure = ActionStrings.draftFailed }
        context.pendingEntries = entries[item.key] ?? [:]
        context.lastSend = lastSends[item.key]
        context.isUndoing = acting.contains(item.key)
        if let changedSince = failedUndos[item.key] {
            context.undoFailure =
                changedSince ? ActionStrings.undoChanged(app: context.appName) : ActionStrings.undoFailed
        }
        context.entryProblems = entryProblems[item.key] ?? [:]
        // Not somebody who was taken off the list since, or changed.
        context.entryTargets = (entryTargets[item.key] ?? [:]).filter { id, slot in slot.isOn(people(id, of: item)) }
        context.addressEntries = boxes(addressEntries[item.key], of: item)
        context.addressProblems = boxes(addressProblems[item.key], of: item)
        context.unreadableFields = Set(context.typedText.keys)
        context.awaitsSave = isLocked(item.key)
        if unsaved[item.key]?.failed.isEmpty == false { context.saveFailure = ActionStrings.saveFailed }
        context.now = now
        readQuestions(of: item, into: &context)
        if let asked, asked.key == item.key, item.state == .needsYou {
            context.askedClick = asked.click
            context.needsOwnerAnswer = item.speaker?.awaitsChoice == true
        }
        return context
    }

    private func people(_ field: ActionFieldID, of item: ActionItem) -> [ActionPerson] {
        guard case .people(let people)? = item.fields.first(where: { $0.id == field })?.value else { return [] }
        return people
    }

    /// What is held for the boxes of people, without those of somebody who is not on their list any more.
    private func boxes(
        _ held: [ActionFieldID: [ActionPersonSlot: String]]?, of item: ActionItem
    ) -> [ActionFieldID: [ActionPersonSlot: String]] {
        var boxes: [ActionFieldID: [ActionPersonSlot: String]] = [:]
        for (field, texts) in held ?? [:] {
            let people = people(field, of: item)
            let still = texts.filter { $0.key.isOn(people) }
            if !still.isEmpty { boxes[field] = still }
        }
        return boxes
    }

    /// What the card asks, at the field it is about, before any click.
    private func readQuestions(of item: ActionItem, into context: inout ActionCardContext) {
        for question in item.questions {
            switch question.kind {
            case .withdrawnPromise:
                context.promiseWithdrawn = true
                context.askedWords = question.said
            case .unconfirmedCondition:
                context.conditionUnconfirmed = true
                context.askedWords = question.said
            case .modelOnThisMac, .modelOnServer, .modelNotRecorded:
                context.uncheckedModel = question.kind
            case .maybeTwoMatters:
                context.mergedPeople = question.names
                context.quoteNamesSomebodyElse = question.quoteNamesSomebodyElse
                context.quoteNamesNobodyElse = question.quoteNamesNobodyElse
            case .missingFile:
                context.missingFile = question.names.first ?? ""
            case .textClaim:
                // The question names no field: the long text is where such words are.
                let body = item.fields.first { $0.type == .longText } ?? item.fields.first { $0.type == .text }
                if let body { context.fieldQuestions[body.id] = ActionStrings.claimText }
            case .unconfirmedPerson:
                guard let field = question.field else { continue }
                // With names: the people the field only suggests, or else the speaker these were taken from is gone.
                // `leftOut`: who was never put on the card.
                let names = question.names.joined(separator: ", ")
                let leftOut =
                    question.leftOut.isEmpty
                    ? nil : ActionStrings.personLeftOut(question.leftOut.joined(separator: ", "))
                let text =
                    question.isSuggestion
                    ? [ActionStrings.personSuggested(names), leftOut].compactMap(\.self).joined(separator: " ")
                    : !question.names.isEmpty
                        ? ActionStrings.personGone(names) : leftOut ?? ActionStrings.personText
                context.fieldQuestions[field] = [context.fieldQuestions[field], text].compactMap(\.self)
                    .joined(separator: " ")
                context.confirmableFields.insert(field)
            case .emptyGuestList:
                guard let field = question.field else { continue }
                // Whom Lintel heard and could not take is still named, before the question.
                let leftOut =
                    question.leftOut.isEmpty
                    ? nil : ActionStrings.guestsLeftOut(question.leftOut.joined(separator: ", "))
                context.fieldQuestions[field] = [leftOut, ActionStrings.guestsWhom].compactMap(\.self)
                    .joined(separator: " ")
                context.noGuestsFields.insert(field)
            case .unconfirmedDate:
                guard let field = item.fields.first(where: { $0.id == question.field }) else { continue }
                let isSuggested = field.value != .empty
                // A day alone where the field takes an hour too (an event): the source refuses it as it is, so no button
                // offers to save it, and the card asks for the hour beside the day it shows.
                let takesNoDayAlone =
                    switch (field.type, field.value) {
                    case (.timeRange, .date), (.dateTime, .date(.day)): true
                    default: false
                    }
                context.fieldQuestions[field.id] =
                    !isSuggested
                    ? ActionStrings.dayUnknown
                    : takesNoDayAlone
                        ? ActionStrings.dayNeedsTime
                        : question.isSuggestion ? ActionStrings.timeSuggested : ActionStrings.dayText
                if question.isSuggestion { context.suggestedTimeFields.insert(field.id) }
                if isSuggested, !takesNoDayAlone { context.confirmableFields.insert(field.id) }
                if item.kind == .task { context.noDayFields.insert(field.id) }
            case .owner:
                guard let field = question.field else { continue }
                // A person who is only suggested is taken by a click too, not only by a pick.
                let offered = question.candidates.prefix(question.suggestedCandidates).map(\.name)
                context.fieldQuestions[field] =
                    offered.count == 2
                    ? ActionStrings.ownerEither(offered[0], offered[1])
                    : question.isSuggestion || offered.count == 1
                        ? ActionStrings.ownerSuggested(question.names.joined(separator: ", "))
                        : ActionStrings.unsureNeedWho
                if question.isSuggestion { context.confirmableFields.insert(field) }
                if question.mayBeNobody { context.noPersonFields.insert(field) }
                if !offered.isEmpty { context.suggestedCandidates[field] = offered.count }
                if !question.candidates.isEmpty { context.fieldCandidates[field] = question.candidates }
            case .missingAddress:
                guard let field = question.field else { continue }
                let text = ActionStrings.addressNeeded(question.names.joined(separator: ", "))
                // Beside what else the same list asks, not over it.
                context.fieldQuestions[field] = [context.fieldQuestions[field], text].compactMap(\.self)
                    .joined(separator: " ")
            case .titleFromQuote, .uncheckedNumber:
                guard let field = item.fields.first(where: { $0.id == question.field }) else { continue }
                let text =
                    question.kind == .titleFromQuote
                    ? ActionStrings.checkText : ActionStrings.checkNumbers(question.names)
                context.fieldQuestions[field.id] = [context.fieldQuestions[field.id], text].compactMap(\.self)
                    .joined(separator: " ")
                // Nothing empty is offered as right.
                if !Self.isMissing(field), field.value != .empty { context.confirmableFields.insert(field.id) }
            case .outdatedName:
                guard let field = question.field else { continue }
                let text = ActionStrings.oldName(question.names.joined(separator: ", "))
                context.fieldQuestions[field] = [context.fieldQuestions[field], text].compactMap(\.self)
                    .joined(separator: " ")
                context.confirmableFields.insert(field)
            default:
                break
            }
        }
        if let file = filesAnswered[item.key] { context.missingFile = file }
        guard item.state == .needsYou else { return }
        context.invalidFields = Set(item.fields.filter(Self.isMissing).map(\.id))
        let unsure = item.speaker?.awaitsChoice == true
        if item.questions.isEmpty, context.invalidFields.isEmpty, !unsure {
            context.checkField = item.fields.first { $0.isEditable }?.id
        }
    }

    /// A required field with no value, or a time of which only the day is known.
    private static func isMissing(_ field: ActionField) -> Bool {
        if case (.timeRange, .date) = (field.type, field.value) { return true }
        guard field.isRequired else { return false }
        return switch field.value {
        case .empty, .unsupported: true
        case .text(let text), .longText(let text): text.allSatisfy(\.isWhitespace)
        case .people(let people): people.isEmpty
        case .choices(let choices): choices.isEmpty
        case .textList(let list): list.isEmpty
        default: false
        }
    }

    /// A click on a card that asks: the cursor goes to the first field it asks about, and the card says so.
    private func explain(_ item: ActionItem) {
        let context = context(of: item)
        let field = item.fields.first {
            context.fieldQuestions[$0.id] != nil || context.invalidFields.contains($0.id)
        }
        openKey = item.key
        asked = (item.key, ActionAskedClick(field: field?.id, count: (asked?.click.count ?? 0) + 1))
    }

    /// The account "Sends from" shows: the one picked on the card, else the app's preferred one.
    private func account(of item: ActionItem) -> ActionAccount? {
        // A draft of this Mac's mail app is sent from no account, whatever is connected: it only opens.
        guard item.kind == .mail, item.connectorID != Self.macMailDraft else { return nil }
        if let chosen = item.chosenAccountID { return item.accountChoices.first { $0.id == chosen } }
        return preferredAccount
    }

    var content: ActionsTabContent {
        let items = items
        let writer =
            choiceOffer == nil && modelChoice == nil
            ? nil
            : ActionWriterChoice.of(step: choiceStep, only: onlyAssistant, model: modelChoice)
        return ActionsTabContent(
            status: status, isInterrupted: isInterrupted, items: items,
            contexts: Dictionary(items.map { ($0.key, context(of: $0)) }, uniquingKeysWith: { first, _ in first }),
            openKey: openKey, dismissedInPlace: dismissedInPlace, writer: writer, searchOffer: searchOffer,
            searchWait: searchWait, firstSearch: firstSearch, consentOffer: consentOffer,
            isCheckingAssistant: isCheckingAssistant,
            assistantProblem: status == .failed ? searchProblem : clickProblem, takesTasks: takesTasks,
            onlyAssistant: onlyAssistant, searchedOnThisMac: searchedOnThisMac)
    }

    func content(noteHasTasks: Bool) -> ActionsTabContent {
        var shown = content
        shown.hasNoteTasks = noteHasTasks
        return shown
    }

    /// The preview's Actions tab for `note`; `nil` while there is nothing to show under it.
    func previewActions(
        for note: NoteKey?, noteHasTasks: @escaping @MainActor () -> Bool = { false },
        showTranscript: @escaping @MainActor (ActionQuote?) -> Void = { _ in },
        nameSpeaker: @escaping @MainActor (String) -> Void = { _ in }
    )
        -> NotePreviewActions?
    {
        guard offersTab(for: note) else { return nil }
        return NotePreviewActions(
            isSelected: isTabSelected,
            select: { [self] selected in selectTab(selected) },
            content: { [self] in
                AnyView(
                    ActionsTabKeys(model: self) {
                        ActionsTabView(
                            content: content(noteHasTasks: noteHasTasks()),
                            handlers: handlers(showTranscript: showTranscript, nameSpeaker: nameSpeaker))
                    })
            })
    }

    func handlers(
        showTranscript: @escaping @MainActor (ActionQuote?) -> Void = { _ in },
        nameSpeaker: @escaping @MainActor (String) -> Void = { _ in }
    ) -> ActionsHandlers {
        var handlers = ActionsHandlers()
        handlers.card = { [self] key in
            var card = cardHandlers(key)
            card.showInTranscript = { [self] quote in
                selectTab(false)
                showTranscript(quote)
            }
            card.nameSpeaker = { [self] speakerID in
                selectTab(false)
                nameSpeaker(speakerID)
            }
            return card
        }
        handlers.toggle = { [self] key in toggle(key) }
        handlers.dismissRow = { [self] key in dismissRow(key) }
        handlers.restoreRow = { [self] key in restore(key) }
        handlers.showNotes = { [self] in selectTab(false) }
        // Settings → Meetings at the Actions card, which is where this tab's words send the user.
        handlers.openSettings = { [self] in
            guard let note else { return ports.openSettings() }
            if !ports.openRoute(.showActionsSettings(note.pluginID)) { ports.openSettings() }
        }
        handlers.findActions = { [self] assistant in findActions(with: assistant) }
        handlers.findFirstActions = { [self] assistant in findFirstActions(with: assistant) }
        handlers.allowActions = { [self] assistant in allowActions(with: assistant) }
        handlers.retryDetection = { [self] in retryDetection() }
        handlers.chooseWriter = { [self] step in showChoice(step) }
        handlers.useClaude = { [self] in chooseAssistant() }
        handlers.notNow = { [self] in declineAssistant() }
        handlers.takeStep = { [self] step in take(step) }
        handlers.downloadActionsModel = { [self] in downloadModel() }
        handlers.cancelDownload = { [self] in cancelModelDownload() }
        handlers.useThisMac = { [self] in useModel() }
        return handlers
    }

    /// The buttons of the choice, or what is sent. Going back stops a look at the program that runs: nothing is chosen.
    func showChoice(_ step: ActionWriterChoice.Step) {
        assistantCheck?.cancel()
        assistantCheck = nil
        isCheckingAssistant = false
        clickProblem = nil
        choiceStep = step
    }

    /// "Download" of the model on this Mac.
    @discardableResult
    func downloadModel() -> Task<Void, Never>? {
        guard modelChoice != nil, let note, let source = source(of: note.pluginID) else { return nil }
        return Task {
            await source.downloadModel(for: note)
            await reload()
        }
    }

    @discardableResult
    func cancelModelDownload() -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        return Task {
            await source.cancelModelDownload()
            await reload()
        }
    }

    /// "Use This Mac".
    @discardableResult
    func useModel() -> Task<Void, Never>? {
        guard modelChoice?.state == .downloaded, let note, let source = source(of: note.pluginID) else { return nil }
        return Task {
            await source.useModel(for: note)
            await reload()
        }
    }

    /// "Use Claude" under the list of what is sent.
    @discardableResult
    func chooseAssistant() -> Task<Void, Never>? {
        guard choiceStep == .consent, let assistant = choiceOffer, let note, let source = source(of: note.pluginID)
        else { return nil }
        return askAssistant { try await source.chooseAssistant(assistant, for: note) }
    }

    /// "Not now": Lintel does not ask again.
    @discardableResult
    func declineAssistant() -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        // Stored here, at the click; the task only waits for the rest.
        let stored = source.declineAssistantChoiceAtOnce(for: note)
        return Task {
            if let stored { await stored.value } else { await source.declineAssistantChoice(for: note) }
            await reload()
        }
    }

    /// The one next step of a problem with Claude's program.
    func take(_ step: ActionsAssistantProblemView.Step) {
        switch step {
        case .open(let url):
            if let url { ports.openURL(url) }
        case .copy(let text): ports.copyText(text)
        }
    }

    /// A click that chooses Claude, or asks it: one at a time, since each looks at the program first. A problem with
    /// the program stays on the tab; anything else says that nothing changed.
    private func askAssistant(_ ask: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !isCheckingAssistant else { return nil }
        isCheckingAssistant = true
        clickProblem = nil
        let epoch = epoch
        let task = Task {
            var problem: ActionAssistantProblem?
            do {
                try await ask()
            } catch let found as ActionAssistantProblem {
                problem = found
            } catch {
                if epoch == self.epoch, !Task.isCancelled { showNothingChanged() }
            }
            // Back, or another note: what it found is not about what is on screen.
            guard epoch == self.epoch, !Task.isCancelled else { return }
            isCheckingAssistant = false
            clickProblem = problem
            await reload()
        }
        assistantCheck = task
        return task
    }

    @discardableResult
    func retryDetection() -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        return Task {
            do { try await source.retryDetection(for: note) } catch { showNothingChanged() }
            await reload()
        }
    }

    @discardableResult
    func findActions(with assistant: ActionAssistant) -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        return askAssistant { try await source.findActions(for: note, with: assistant) }
    }

    /// "Find Actions" of a note nobody searched.
    @discardableResult
    func findFirstActions(with assistant: ActionAssistant?) -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        return askAssistant { try await source.findFirstActions(for: note, with: assistant) }
    }

    @discardableResult
    func allowActions(with assistant: ActionAssistant) -> Task<Void, Never>? {
        guard let note, let source = source(of: note.pluginID) else { return nil }
        return askAssistant { try await source.allowActions(for: note, with: assistant) }
    }

    /// The clicks of one card as it is drawn now: an approval names the revision and the account the card shows.
    func cardHandlers(_ key: ActionKey) -> ActionCardHandlers {
        guard let item = items.first(where: { $0.key == key }) else { return ActionCardHandlers() }
        let revision = item.revision
        let account = account(of: item)?.id
        var handlers = ActionCardHandlers()
        handlers.edit = { [self] field, value in change(key, .field(field, value)) }
        handlers.unreadable = { [self] field, text in keep(text, of: field, on: key) }
        handlers.typeEntry = { [self] field, text in typeEntry(text, of: field, on: key) }
        handlers.addEntry = { [self] field in addEntry(field, on: key) }
        handlers.typeAddress = { [self] field, slot, text in typeAddress(text, of: slot, in: field, on: key) }
        handlers.addAddress = { [self] field, slot in addAddress(of: slot, in: field, on: key) }
        handlers.aimEntry = { [self] field, slot in aimEntry(at: slot, of: field, on: key) }
        handlers.cancelAddress = { [self] field, slot in cancelAddress(of: slot, in: field, on: key) }
        handlers.removePerson = { [self] field, index in removePerson(at: index, of: field, on: key) }
        handlers.pickCandidate = { [self] field, candidate in pick(candidate, for: field, on: key) }
        handlers.chooseOwner = { [self] candidate in change(key, .owner(candidate)) }
        handlers.chooseAccount = { [self] account in change(key, .account(account)) }
        handlers.approve = { [self] in approve(key, revision: revision, accountID: account) }
        handlers.openAsDraft = { [self] in openAsDraft(key, revision: revision, accountID: account, card: item) }
        handlers.confirmAndRun = { [self] field, asDraft in
            confirmAndRun(key, confirming: field, asDraft: asDraft, revision: revision, accountID: account)
        }
        handlers.tryAgain = { [self] in tryAgain(key) }
        handlers.confirmPromise = { [self] in confirmPromise(key) }
        handlers.confirmChecked = { [self] in confirmChecked(key) }
        handlers.confirmMergedPeople = { [self] in confirmMergedPeople(key) }
        handlers.confirmNotSent = { [self] in confirmNotSent(key) }
        handlers.answerNoGuests = { [self] isNone in answerNoGuests(isNone, on: key) }
        // macOS refused the calendar: only System Settings changes that. No other app needs an access yet.
        handlers.openSystemSettings = { [self] in ports.openURL(Self.calendarPrivacy) }
        if let link = item.appLink { handlers.openApp = { [self] in ports.openURL(link.url) } }
        handlers.confirmField = { [self] field in confirm(field, on: key) }
        handlers.dismiss = { [self] in dismiss(key) }
        handlers.restore = { [self] in restore(key) }
        handlers.undo = { [self] in undo(key) }
        handlers.copyText = { [self] in copyText(key) }
        handlers.openLink = ports.openURL
        // The account's own place, when something shows it; Settings otherwise.
        let showAccount = { [ports, connector = item.connectorID] in
            if !ports.openRoute(.showConnectedApp(connector)) { ports.openSettings() }
        }
        handlers.connect = showAccount
        handlers.signIn = showAccount
        return handlers
    }

    // MARK: - Changes

    /// Stores a change of a card. One change at a time goes to the source; a change that failed goes again with the
    /// next one, until then the card stays locked and says so.
    @discardableResult
    func change(_ key: ActionKey, _ change: Change) -> Task<Void, Never>? {
        if asked?.key == key { asked = nil }
        var entry = unsaved[key] ?? Unsaved()
        entry.queue += entry.failed
        entry.failed = []
        entry.queue.removeAll { $0.slot == change.slot }
        entry.queue.append(change)
        unsaved[key] = entry
        if let saver = savers[key] { return saver }
        let saver = Task { await save(key) }
        savers[key] = saver
        return saver
    }

    private func save(_ key: ActionKey) async {
        defer { savers[key] = nil }
        while var entry = unsaved[key], !entry.queue.isEmpty {
            let next = entry.queue.removeFirst()
            entry.sending = next
            unsaved[key] = entry
            do {
                took(try await send(next, of: key))
                unsaved[key]?.sending = nil
            } catch {
                unsaved[key]?.sending = nil
                // A newer change of the same thing waits: it replaces this one.
                if unsaved[key]?.queue.contains(where: { $0.slot == next.slot }) == false {
                    unsaved[key]?.failed.append(next)
                }
            }
        }
        if unsaved[key]?.isEmpty == true { unsaved[key] = nil }
    }

    private func send(_ change: Change, of key: ActionKey) async throws -> ActionItem {
        guard let source = source(of: key.pluginID) else { throw ActionFailure.notFound }
        switch change {
        case .field(let field, let value): return try await source.edit(key, field: field, value: value)
        case .owner(let candidate): return try await source.chooseOwner(key, candidate)
        case .account(let account): return try await source.chooseAccount(key, account)
        }
    }

    /// The card as the source answered it.
    private func took(_ item: ActionItem) {
        // What is being read now may be older than this answer.
        if reading != nil { readAgain = true }
        if let index = stored.firstIndex(where: { $0.key == item.key }) { stored[index] = item }
        track(item)
    }

    /// A card that left the user's hands keeps nothing of what was being changed, and its toast follows it.
    private func track(_ item: ActionItem) {
        if !Self.canOpen(item) {
            unsaved[item.key] = nil
            typed[item.key] = nil
            entries[item.key] = nil
            entryProblems[item.key] = nil
            entryTargets[item.key] = nil
            addressEntries[item.key] = nil
            addressProblems[item.key] = nil
        }
        guard let toast, toast.phase == .waiting, toast.item.key == item.key else { return }
        switch item.state {
        case .holding, .running: self.toast?.item = item
        case .done: finished(item)
        default:
            // Back with a sentence (the account changed during the countdown): the card opens, so it is read.
            if item.notice != nil { openKey = item.key }
            self.toast = nil
        }
    }

    private func keep(_ text: String?, of field: ActionFieldID, on key: ActionKey) {
        typed[key, default: [:]][field] = text
        if typed[key]?.isEmpty == true { typed[key] = nil }
    }

    // MARK: - Entries of a list

    func typeEntry(_ text: String, of field: ActionFieldID, on key: ActionKey) {
        let entry = text.allSatisfy(\.isWhitespace) ? nil : text
        guard entries[key]?[field] != entry else { return }
        entries[key, default: [:]][field] = entry
        entryProblems[key]?[field] = nil
        if entries[key]?.isEmpty == true { entries[key] = nil }
    }

    /// Adds the typed text to its list; a text that cannot be added stays in the box, and the card says why.
    @discardableResult
    func addEntry(_ field: ActionFieldID, on key: ActionKey) -> Task<Void, Never>? {
        guard let text = entries[key]?[field]?.trimmingCharacters(in: .whitespacesAndNewlines),
            let item = items.first(where: { $0.key == key }),
            let target = item.fields.first(where: { $0.id == field })
        else { return nil }
        let value: ActionValue
        if let candidate = Self.candidate(typed: text, in: context(of: item).fieldCandidates[field] ?? []) {
            value = .people([Self.person(candidate)])
        } else {
            // A mail's list and an event's guests have a box by each person for their address, so what is typed here
            // is always somebody new (question 148 B).
            let hasBoxes = ActionCardPresentation(item, context(of: item)).takesAddresses(target)
            switch Self.value(adding: text, to: target, of: item.kind, joinsUnaddressed: !hasBoxes) {
            case .success(let added): value = added
            case .failure(let problem):
                entryProblems[key, default: [:]][field] = problem.text
                return nil
            }
        }
        entries[key]?[field] = nil
        if entries[key]?.isEmpty == true { entries[key] = nil }
        return change(key, .field(field, value))
    }

    // MARK: - The box of one person's address

    /// What the box by a person holds. Their own address is nothing to keep; no text at all, where they have one, is:
    /// it takes the address away.
    func typeAddress(_ text: String, of slot: ActionPersonSlot, in field: ActionFieldID, on key: ActionKey) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = typed == (slot.person.address ?? "") ? nil : typed
        guard addressEntries[key]?[field]?[slot] != entry else { return }
        hold(entry, of: slot, in: field, on: key)
        holdProblem(nil, of: slot, in: field, on: key)
    }

    private func hold(_ entry: String?, of slot: ActionPersonSlot, in field: ActionFieldID, on key: ActionKey) {
        addressEntries[key, default: [:]][field, default: [:]][slot] = entry
        if addressEntries[key]?[field]?.isEmpty == true { addressEntries[key]?[field] = nil }
        if addressEntries[key]?.isEmpty == true { addressEntries[key] = nil }
    }

    private func holdProblem(_ text: String?, of slot: ActionPersonSlot, in field: ActionFieldID, on key: ActionKey) {
        addressProblems[key, default: [:]][field, default: [:]][slot] = text
    }

    /// Where the box by a person stands: the one the user went to, else the first without an address.
    private func addressBox(of field: ActionFieldID, on key: ActionKey) -> ActionPersonSlot? {
        guard let item = items.first(where: { $0.key == key }),
            let target = item.fields.first(where: { $0.id == field })
        else { return nil }
        return ActionCardPresentation(item, context(of: item)).addressBox(target)
    }

    /// The box goes to this person. What was typed for the one it leaves is saved first where it can be, and waits
    /// for them where it cannot.
    func aimEntry(at slot: ActionPersonSlot, of field: ActionFieldID, on key: ActionKey) {
        if let left = addressBox(of: field, on: key), left != slot { addAddress(of: left, in: field, on: key) }
        entryTargets[key, default: [:]][field] = slot
    }

    /// Return or the cursor leaving a person's box: the text becomes their address, and nobody else's, and the box
    /// goes to the next without one.
    @discardableResult
    func addAddress(of slot: ActionPersonSlot, in field: ActionFieldID, on key: ActionKey) -> Task<Void, Never>? {
        guard let item = items.first(where: { $0.key == key }) else { return nil }
        var people = people(field, of: item)
        guard slot.isOn(people) else { return nil }
        guard let text = addressEntries[key]?[field]?[slot] else {
            // Left as it was: a box opened to correct an address is closed.
            if entryTargets[key]?[field] == slot, !(slot.person.address ?? "").isEmpty {
                entryTargets[key]?[field] = nil
            }
            return nil
        }
        var person = slot.person
        // A recipient typed in as an address is named by it: the name goes with the address.
        let isNamedByAddress = person.name == person.address
        if text.isEmpty {
            person.address = nil
            // Without a name of their own nothing would be left of them: the address stays.
            if isNamedByAddress || person.name.allSatisfy(\.isWhitespace) { person = slot.person }
        } else if Self.isOneAddress(text) {
            person.address = text
            if isNamedByAddress { person.name = text }
        } else {
            holdProblem(ActionStrings.fieldNotAnAddress(text), of: slot, in: field, on: key)
            return nil
        }
        hold(nil, of: slot, in: field, on: key)
        if addressBox(of: field, on: key) == slot {
            let next = people.indices.first { $0 > slot.index && (people[$0].address ?? "").isEmpty }
            entryTargets[key, default: [:]][field] = next.map { ActionPersonSlot(index: $0, person: people[$0]) }
        }
        guard person != slot.person else { return nil }
        people[slot.index] = person
        return change(key, .field(field, .people(people)))
    }

    func cancelAddress(of slot: ActionPersonSlot, in field: ActionFieldID, on key: ActionKey) {
        hold(nil, of: slot, in: field, on: key)
        holdProblem(nil, of: slot, in: field, on: key)
        // A box opened to correct an address closes over it; one by somebody without an address stays with them.
        if entryTargets[key]?[field] == slot, !(slot.person.address ?? "").isEmpty { entryTargets[key]?[field] = nil }
    }

    /// The cross of a person. What was typed for somebody after them goes with them to their new place.
    @discardableResult
    func removePerson(at index: Int, of field: ActionFieldID, on key: ActionKey) -> Task<Void, Never>? {
        guard let item = items.first(where: { $0.key == key }) else { return nil }
        var people = people(field, of: item)
        guard people.indices.contains(index) else { return nil }
        people.remove(at: index)
        func moved(_ slot: ActionPersonSlot) -> ActionPersonSlot? {
            slot.index == index
                ? nil : ActionPersonSlot(index: slot.index - (slot.index > index ? 1 : 0), person: slot.person)
        }
        func moved(_ held: [ActionPersonSlot: String]?) -> [ActionPersonSlot: String]? {
            guard let held else { return nil }
            let kept = held.compactMap { slot, text in moved(slot).map { ($0, text) } }
            return kept.isEmpty ? nil : Dictionary(kept) { first, _ in first }
        }
        // Read first, written after: a dictionary read on the right side of a write into itself traps.
        let drafts = moved(addressEntries[key]?[field])
        let problems = moved(addressProblems[key]?[field])
        let target = entryTargets[key]?[field].flatMap(moved)
        addressEntries[key]?[field] = drafts
        if addressEntries[key]?.isEmpty == true { addressEntries[key] = nil }
        addressProblems[key]?[field] = problems
        entryTargets[key]?[field] = target
        return change(key, .field(field, .people(people)))
    }

    /// Before a click: whatever is in a box goes on the card. A person's text that cannot be their address gets the
    /// box back, so it is on screen with why.
    private func addWhatWaits(on key: ActionKey) {
        for field in (entries[key] ?? [:]).keys { addEntry(field, on: key) }
        for (field, texts) in addressEntries[key] ?? [:] {
            for slot in texts.keys.sorted(by: { $0.index < $1.index }) {
                addAddress(of: slot, in: field, on: key)
            }
            if let kept = addressEntries[key]?[field]?.keys.min(by: { $0.index < $1.index }) {
                entryTargets[key, default: [:]][field] = kept
            }
        }
    }

    /// A digit typed on the open card: the person with that number under its question.
    @discardableResult
    func pickCandidate(_ number: Int) -> Task<Void, Never>? {
        guard showsCards, let key = openKey, let item = items.first(where: { $0.key == key }),
            Self.canOpen(item)
        else { return nil }
        let asked = context(of: item).fieldCandidates
        guard let field = item.fields.first(where: { asked[$0.id] != nil && $0.type == .people }),
            let candidates = asked[field.id], candidates.indices.contains(number - 1),
            !(context(of: item).namesVoices && candidates[number - 1].unnamedVoice != nil)
        else { return nil }
        return pick(candidates[number - 1], for: field.id, on: key)
    }

    /// One click on a person the card offers: an ordinary edit of the field.
    @discardableResult
    func pick(_ candidate: ActionSpeaker.Candidate, for field: ActionFieldID, on key: ActionKey) -> Task<Void, Never>? {
        entries[key]?[field] = nil
        if entries[key]?.isEmpty == true { entries[key] = nil }
        entryProblems[key]?[field] = nil
        // The people of the list are others now, and so are their boxes.
        entryTargets[key]?[field] = nil
        addressEntries[key]?[field] = nil
        if addressEntries[key]?.isEmpty == true { addressEntries[key] = nil }
        addressProblems[key]?[field] = nil
        return change(key, .field(field, .people([Self.person(candidate)])))
    }

    static func person(_ candidate: ActionSpeaker.Candidate) -> ActionPerson {
        ActionPerson(name: candidate.name, speakerID: candidate.id)
    }

    /// The offered person a typed text means: their number, their whole name, or a first name only one of them has.
    static func candidate(
        typed text: String, in candidates: [ActionSpeaker.Candidate]
    ) -> ActionSpeaker.Candidate? {
        if let number = Int(text) { return candidates.indices.contains(number - 1) ? candidates[number - 1] : nil }
        func folded(_ text: some StringProtocol) -> String {
            String(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacing("ł", with: "l")
        }
        let typed = folded(text)
        let whole = candidates.filter { folded($0.name) == typed }
        if !whole.isEmpty { return whole.count == 1 ? whole.first : nil }
        let first = candidates.filter { folded($0.name.prefix { !$0.isWhitespace }) == typed }
        return first.count == 1 ? first.first : nil
    }

    private struct EntryProblem: Error {
        var text: String
    }

    /// `joinsUnaddressed` is a list with no box by its people (a task's person): there an address still goes to the
    /// one of them it says.
    private static func value(
        adding text: String, to field: ActionField, of kind: ActionKind, joinsUnaddressed: Bool
    ) -> Result<ActionValue, EntryProblem> {
        let isAddress = isOneAddress(text)
        // The address of somebody on the list who has none is added to that person, not beside them.
        if joinsUnaddressed, field.type == .people, isAddress, case .people(var people) = field.value,
            let index = unaddressed(in: people, matching: text, of: kind)
        {
            people[index].address = text
            return .success(.people(people))
        }
        let count: Int =
            switch field.value {
            case .people(let people): people.count
            case .textList(let list): list.count
            default: 0
            }
        if let limit = field.constraints.maxItems, count >= limit {
            return .failure(EntryProblem(text: ActionStrings.fieldFull(text, limit: limit)))
        }
        guard field.type == .people else {
            if case .textList(let list) = field.value { return .success(.textList(list + [text])) }
            return .success(.textList([text]))
        }
        // A draft takes an address, and one bad one refuses the whole of it.
        if kind == .mail, !isAddress { return .failure(EntryProblem(text: ActionStrings.fieldNotAnAddress(text))) }
        let person = ActionPerson(name: text, address: isAddress ? text : nil)
        if case .people(let people) = field.value { return .success(.people(people + [person])) }
        return .success(.people([person]))
    }

    /// Whose address a typed one is, when it is somebody's who has none. The only person of a list takes it by the
    /// rule of `isTheirs`. With more, the words before the `@` are compared whole with the words of every name, also
    /// of those who have an address: one person who matches best takes it. A tie, or no match, adds it on its own and
    /// the question stays, and so does an address that says another name than theirs while their surname is not in it
    /// (`jan.nowak@` is not Jan Kowalski's).
    static func unaddressed(in people: [ActionPerson], matching address: String, of kind: ActionKind) -> Int? {
        func words(_ text: some StringProtocol) -> [String] {
            let folded = String(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacing("ł", with: "l")
            return folded.split { !$0.isLetter }.map(String.init)
        }
        func isBare(_ person: ActionPerson) -> Bool { (person.address ?? "").isEmpty }
        let localWords = words(address.prefix { $0 != "@" })
        if people.count == 1 {
            guard let only = people.first, isBare(only) else { return nil }
            return isTheirs(localWords, name: words(only.name), of: kind) ? 0 : nil
        }
        let local = Set(localWords)
        let scores = people.map { Set(words($0.name)).intersection(local).count }
        guard let best = scores.max(), best > 0, scores.count(where: { $0 == best }) == 1,
            let index = scores.firstIndex(of: best), isBare(people[index])
        else { return nil }
        let name = words(people[index].name)
        let surname = name.dropFirst()
        let saysAnother = local.contains { $0.count >= 2 && !name.contains($0) }
        if saysAnother, !surname.isEmpty, local.isDisjoint(with: surname) { return nil }
        return index
    }

    /// Whether the only person of a list, who has no address, takes one with these words before its `@`. A word says
    /// their name when it is a whole word of it, or an initial with a surname (`akowalska`, `kowalskaa`); a shared
    /// beginning says nothing (`maria@` is not Marek's). An address that says their first name beside another surname
    /// than theirs is somebody else's. A list of guests is also where more people are added, so it takes an address
    /// only when it says their name. A mail asks for this recipient's address, which may look nothing like the name
    /// (`t.k@`), so it takes any with fewer than two words of three letters or more.
    private static func isTheirs(_ local: [String], name: [String], of kind: ActionKind) -> Bool {
        let initial = String((name.first ?? "").prefix(1))
        let surnames = name.dropFirst().filter { $0.count >= 2 }
        func isSurname(_ word: String) -> Bool {
            surnames.contains { [$0, initial + $0, $0 + initial].contains(word) }
        }
        func isWordOfName(_ word: String) -> Bool {
            word.count >= 2 && name.contains(word) || isSurname(word)
        }
        if kind == .mail, local.count(where: { $0.count >= 3 }) < 2 { return true }
        let saysName = local.contains(where: isWordOfName)
        let saysAnother = local.contains { $0.count >= 2 && !isWordOfName($0) }
        return saysName && (!saysAnother || surnames.isEmpty || local.contains(where: isSurname))
    }

    /// One `@` with something on both sides, and nothing that ends an address.
    static func isOneAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
            && !text.contains { $0.isWhitespace || ",;<>".contains($0) }
    }

    // MARK: - Sending

    /// Command-Return: the open card's primary button, when it can be pressed.
    @discardableResult
    func approveOpenCard() -> Task<Void, Never>? {
        guard showsCards, let key = openKey, let item = items.first(where: { $0.key == key }) else { return nil }
        let buttons = content.presentation(of: item).buttons
        guard let primary = buttons.first(where: { $0.isPrimary && $0.isEnabled }) else { return nil }
        if let field = primary.confirms {
            return confirmAndRun(
                key, confirming: field, asDraft: primary.id == .openAsDraft, revision: item.revision,
                accountID: account(of: item)?.id)
        }
        switch primary.id {
        case .approve:
            return approve(key, revision: item.revision, accountID: account(of: item)?.id)
        case .tryAgain:
            return tryAgain(key)
        case .openAsDraft:
            return openAsDraft(key, revision: item.revision, accountID: account(of: item)?.id)
        default:
            return nil
        }
    }

    /// Repeats what failed; nothing when the card cannot know what that was.
    @discardableResult
    func tryAgain(_ key: ActionKey) -> Task<Void, Never>? {
        guard let item = items.first(where: { $0.key == key }) else { return nil }
        let account = account(of: item)?.id
        return switch content.presentation(of: item).retried {
        case .approve: approve(key, revision: item.revision, accountID: account)
        case .draft: openAsDraft(key, revision: item.revision, accountID: account)
        case nil: nil
        }
    }

    @discardableResult
    func approve(_ key: ActionKey, revision: String, accountID: String?) -> Task<Void, Never>? {
        click(key) { source in
            try await source.approve(key, revision: revision, shownAccountID: accountID)
        }
    }

    /// The one click of a card with one proposal (`ActionButton.confirms`): the source keeps the confirmation only
    /// when the card is still the one that was shown, and starts it in the same step.
    @discardableResult
    func confirmAndRun(
        _ key: ActionKey, confirming field: ActionFieldID, asDraft: Bool, revision: String, accountID: String?
    ) -> Task<Void, Never>? {
        click(key, confirms: true, isDraft: asDraft) { source in
            asDraft
                ? try await source.openAsDraft(
                    key, confirming: field, revision: revision, shownAccountID: accountID)
                : try await source.approve(key, confirming: field, revision: revision, shownAccountID: accountID)
        }
    }

    /// On a card that asks for a file, asking for the draft answers that: the user adds the file in the mail app.
    @discardableResult
    func openAsDraft(
        _ key: ActionKey, revision: String, accountID: String?, card: ActionItem? = nil
    ) -> Task<Void, Never>? {
        let shown = card ?? items.first { $0.key == key }
        let file = shown?.questions.first { $0.kind == .missingFile }
        return click(key, answersFile: file != nil, isDraft: true) { [self] source in
            guard let shown, let file else {
                return try await source.openAsDraft(key, revision: revision, shownAccountID: accountID)
            }
            let answered = try await source.confirmNeededFile(key)
            took(answered)
            filesAnswered[key] = file.names.first ?? ""
            // Only what the card showed goes: a change made meanwhile is shown first.
            guard answered.state == .ready, answered.fields == shown.fields,
                answered.chosenAccountID == shown.chosenAccountID
            else { return answered.state }
            return try await source.openAsDraft(key, revision: answered.revision, shownAccountID: accountID)
        }
    }

    private func click(
        _ key: ActionKey, answersFile: Bool = false, confirms: Bool = false, isDraft: Bool = false,
        _ call: @escaping @MainActor (any ActionSource) async throws -> ActionState
    ) -> Task<Void, Never>? {
        // While a change waits or failed, the source would send the card as it was, not as it reads here.
        guard !isLocked(key), typed[key] == nil, let source = source(of: key.pluginID) else { return nil }
        guard let item = items.first(where: { $0.key == key }) else { return nil }
        // What is still in a box is on screen and not on the card: the click adds it, the next one sends. The box of
        // somebody who is not on the list any more went with them.
        let stillWaiting = boxes(addressEntries[key], of: item)
        addressEntries[key] = stillWaiting.isEmpty ? nil : stillWaiting
        // The source starts nothing of a card that asks, so the card says what it asks. A file, and the one proposal
        // the button names, are the questions a click itself answers (`ActionPress`, which tints the button too).
        switch ActionPress(
            item, textWaits: entries[key] != nil || addressEntries[key] != nil, confirms: confirms,
            answersFile: answersFile)
        {
        case .addsWaitingText:
            addWhatWaits(on: key)
            return nil
        case .showsQuestion:
            explain(item)
            return nil
        case .starts:
            break
        }
        asked = nil
        failedDrafts[key] = nil
        lastSends[key] = isDraft ? .draft : .approve
        acting.insert(key)
        return Task {
            do {
                let state = try await call(source)
                acting.remove(key)
                if isDraft, Self.isFailure(state) { markFailedDraft(item) }
                became(state, item)
            } catch {
                // A method that throws changed nothing. The error's own words are never shown.
                acting.remove(key)
                if isDraft { markFailedDraft(item) }
                showNothingChanged(item)
            }
            await reload()
        }
    }

    private static func isFailure(_ state: ActionState) -> Bool {
        switch state {
        case .failed, .notConnected, .signInExpired, .unknownOutcome: true
        default: false
        }
    }

    /// The revision the card has now: a file answered on the way has changed the one that was clicked.
    private func markFailedDraft(_ item: ActionItem) {
        failedDrafts[item.key] = items.first { $0.key == item.key }?.revision ?? item.revision
    }

    /// The state the source answered to a click.
    private func became(_ state: ActionState, _ item: ActionItem) {
        var item = item
        item.state = state
        if let index = stored.firstIndex(where: { $0.key == item.key }) { stored[index].state = state }
        now = ports.now()
        switch state {
        case .holding, .running:
            show(.waiting, item)
            openNext(after: item.key)
        case .done:
            finished(item)
            openNext(after: item.key)
        case .needsYou:
            explain(items.first { $0.key == item.key } ?? item)
        default:
            break
        }
    }

    /// No click is under way.
    var isIdle: Bool { acting.isEmpty }

    // MARK: - Answers

    @discardableResult
    func confirmPromise(_ key: ActionKey) -> Task<Void, Never>? {
        decide(key) { [self] source in
            took(try await source.confirmPromise(key))
        } then: { _ in
        }
    }

    /// The user checked a card a model other than Claude wrote; what else it asks stays.
    @discardableResult
    func confirmChecked(_ key: ActionKey) -> Task<Void, Never>? {
        decide(key) { [self] source in
            took(try await source.confirmChecked(key))
        } then: { _ in
        }
    }

    /// The user checked a card that may be two things. Opens and sends nothing.
    @discardableResult
    func confirmMergedPeople(_ key: ActionKey) -> Task<Void, Never>? {
        decide(key) { [self] source in
            took(try await source.confirmMergedPeople(key))
        } then: { _ in
        }
    }

    /// The user looked in the Sent folder and the mail of the unanswered try is not there. Sends nothing.
    @discardableResult
    func confirmNotSent(_ key: ActionKey) -> Task<Void, Never>? {
        decide(key) { [self] source in
            took(try await source.confirmNotSent(key))
        } then: { _ in
        }
    }

    /// The event has nobody to invite, or that answer is taken back. Sends nothing.
    @discardableResult
    func answerNoGuests(_ isNone: Bool, on key: ActionKey) -> Task<Void, Never>? {
        if asked?.key == key { asked = nil }
        return decide(key) { [self] source in
            took(try await source.answerNoGuests(key, isNone))
        } then: { _ in
        }
    }

    /// The field reads right: the source takes that as the user's own change of it.
    @discardableResult
    func confirm(_ field: ActionFieldID, on key: ActionKey) -> Task<Void, Never>? {
        guard let value = items.first(where: { $0.key == key })?.fields.first(where: { $0.id == field })?.value
        else { return nil }
        return change(key, .field(field, value))
    }

    // MARK: - Dismiss, Restore, Undo

    /// Command-Delete: the open card, only while the tab is chosen.
    @discardableResult
    func dismissOpenCard() -> Task<Void, Never>? {
        guard showsCards, let key = openKey, items.first(where: { $0.key == key }).map(Self.canOpen) == true
        else { return nil }
        return dismiss(key)
    }

    /// `row` is the card as its closed row showed it, when that row's "Dismiss" asked.
    @discardableResult
    func dismiss(_ key: ActionKey, keeping row: ActionItem? = nil) -> Task<Void, Never>? {
        let task = decide(key) { source in
            try await source.dismiss(key)
        } then: { [self] item in
            var item = item
            item.state = .dismissed
            if let index = stored.firstIndex(where: { $0.key == key }) { stored[index].state = .dismissed }
            show(.dismissed, item)
            openNext(after: key)
        } failed: { [self] item, _ in
            dismissedInPlace[key] = nil
            showNothingChanged(item)
        }
        // Set before the source's change is read, so the row never takes another size on the way.
        if task != nil { dismissedInPlace[key] = row }
        return task
    }

    /// "Dismiss" on a closed row: the row stays where it is and no other card opens.
    @discardableResult
    func dismissRow(_ key: ActionKey) -> Task<Void, Never>? {
        guard openKey != key, let item = items.first(where: { $0.key == key }), Self.canOpen(item) else { return nil }
        keepsClosed = true
        return dismiss(key, keeping: item)
    }

    @discardableResult
    func restore(_ key: ActionKey) -> Task<Void, Never>? {
        decide(key) { source in
            try await source.restore(key)
        } then: { [self] _ in
            // A card dismissed in its row comes back closed, where it was.
            guard let row = dismissedInPlace.removeValue(forKey: key) else { return reopen(key) }
            // At once, as in `dismiss`: until the read ends the row would draw the dismissed card, at another size.
            if let index = stored.firstIndex(where: { $0.key == key }) { stored[index].state = row.state }
            if toast?.item.key == key { toast = nil }
        }
    }

    @discardableResult
    func undo(_ key: ActionKey) -> Task<Void, Never>? {
        // A finished card says on itself that nothing was removed; a countdown's toast says it as it says the rest.
        let isDone = items.first { $0.key == key }.map { if case .done = $0.state { true } else { false } } == true
        failedUndos[key] = nil
        return decide(key) { source in
            try await source.undo(key)
        } then: { [self] _ in
            reopen(key)
        } failed: { [self] item, error in
            if isDone { failedUndos[key] = error is ActionChangedSinceMade } else { showNothingChanged(item) }
        }
    }

    private func reopen(_ key: ActionKey) {
        if toast?.item.key == key { toast = nil }
        openKey = key
    }

    private func decide(
        _ key: ActionKey, _ call: @escaping @MainActor (any ActionSource) async throws -> Void,
        then: @escaping @MainActor (ActionItem) -> Void,
        failed: (@MainActor (ActionItem, any Error) -> Void)? = nil
    ) -> Task<Void, Never>? {
        let shown = items.first { $0.key == key } ?? toast.map(\.item).flatMap { $0.key == key ? $0 : nil }
        guard !acting.contains(key), let shown, let source = source(of: key.pluginID) else { return nil }
        acting.insert(key)
        return Task {
            do {
                try await call(source)
                acting.remove(key)
                then(shown)
            } catch {
                acting.remove(key)
                if let failed { failed(shown, error) } else { showNothingChanged(shown) }
            }
            await reload()
        }
    }

    @discardableResult
    private func copyText(_ key: ActionKey) -> Task<Void, Never>? {
        guard let source = source(of: key.pluginID) else { return nil }
        let shown = items.first { $0.key == key }
        return Task {
            do { try await source.copyText(key) } catch { showNothingChanged(shown) }
        }
    }

    // MARK: - The toast

    var toastContent: ActionToastContent? {
        guard let toast else { return nil }
        switch toast.phase {
        case .waiting:
            let presentation = ActionCardPresentation(toast.item, context(of: toast.item))
            if case .holding = toast.item.state {
                return ActionToastContent(symbol: "clock", text: presentation.holdText, canUndo: true)
            }
            return ActionToastContent(symbol: "arrow.up.circle", text: presentation.status.text, canUndo: false)
        case .done:
            return ActionToastContent(symbol: "checkmark", text: ActionStrings.toastAddedToCalendar, canUndo: false)
        case .dismissed:
            return ActionToastContent(symbol: "xmark.circle", text: ActionStrings.toastDismissed, canUndo: true)
        case .unchanged:
            return ActionToastContent(
                symbol: "exclamationmark.circle", text: ActionStrings.nothingChanged, canUndo: false)
        }
    }

    @discardableResult
    func toastUndo() -> Task<Void, Never>? {
        guard let toast else { return nil }
        return toast.phase == .dismissed ? restore(toast.item.key) : undo(toast.item.key)
    }

    func closeToast() {
        toast = nil
    }

    /// An event says it was added; any other finished card says so in its own result line.
    private func finished(_ item: ActionItem) {
        if item.kind == .event {
            show(.done, item)
        } else if toast?.item.key == item.key {
            toast = nil
        }
    }

    private func showNothingChanged(_ item: ActionItem? = nil) {
        guard let item = item ?? items.first else { return }
        show(.unchanged, item)
    }

    private func show(_ phase: Toast.Phase, _ item: ActionItem) {
        toasts += 1
        let id = toasts
        toast = Toast(id: id, phase: phase, item: item)
        if phase == .waiting {
            tick()
        } else {
            Task { [clock = ports.clock] in
                try? await clock.sleep(for: Self.toastTime)
                if toast?.id == id { toast = nil }
            }
        }
    }

    // MARK: - Countdown

    private var isCounting: Bool {
        toast?.phase == .waiting
            || stored.contains { item in
                if case .holding = item.state { true } else { false }
            }
    }

    /// Moves `now` once a second while something counts down.
    private func tick() {
        guard ticker == nil else { return }
        ticker = Task { [clock = ports.clock] in
            while !Task.isCancelled, isCounting {
                try? await clock.sleep(for: .seconds(1))
                now = ports.now()
                await readToastCard()
            }
            ticker = nil
        }
    }

    /// Once the countdown is over, learns what became of the toast's card, also when another note is on screen.
    private func readToastCard() async {
        guard let toast, toast.phase == .waiting else { return }
        if case .holding(let until) = toast.item.state, until > now { return }
        guard let source = source(of: toast.item.key.pluginID),
            let items = try? await source.actions(for: toast.item.noteKey), self.toast?.id == toast.id
        else { return }
        guard let item = items.first(where: { $0.key == toast.item.key }) else {
            self.toast = nil
            return
        }
        track(item)
    }

    /// The section is going away: nothing counts for it any more. The source keeps its own holds.
    func stop() {
        ticker?.cancel()
        ticker = nil
        toast = nil
    }
}
