import Foundation
import LintelCore
import LintelKit
import Observation

/// The state of the Start screen (spec `2026-12-23-start-screen`, part 1a). Every block is read on its own and is
/// loading, ready or failed on its own, so one that cannot be read leaves the others. The model reads through the
/// Notes section's `NoteLibrary`, the dictation numbers through the context's activity source and the waiting actions
/// through its action sources. It writes and logs nothing; of the actions it only asks for the draft of a mail, on a
/// click (`openDraft`, `StartActions.opensDraft`).
@MainActor @Observable
final class StartModel {
    struct Environment {
        var library: NoteLibrary
        /// The context's `noteSourcesChanged`: one stream per call.
        var sourceSetChanges: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
        /// The context's `noteSourcesState`.
        var sourcesState: @MainActor @Sendable () -> NoteSourcesState = { .complete }
        /// The context's `activitySources`: the dictation numbers, while Dictation is on and counts.
        var activitySources: @MainActor @Sendable () -> [any ActivitySource] = { [] }
        /// The context's `actionSources`: none while actions are off.
        var actionSources: @MainActor @Sendable () -> [any ActionSource] = { [] }
        /// The name of a connected app, for the line under an action's title.
        var appName: @Sendable (ConnectorID) async -> String? = { _ in nil }
        var actionPageSize = StartActions.pageSize
        var now: @Sendable () -> Date = { Date() }
        var calendar: Calendar = .current
        var locale: Locale = .current
        var clock: any Clock<Duration> = ContinuousClock()
        var pageSize = 100
        /// The plugin's `changeNumbers`: a read of a source that began before a change is not taken for one after it.
        var changeNumbers: @MainActor () -> ChangeNumbers = { ChangeNumbers() }
    }

    /// What one block has. `failed` carries what did answer, which may be nothing.
    enum Block<Value: Equatable & Sendable>: Equatable, Sendable {
        case loading
        case ready(Value)
        case failed(Value)

        var value: Value? {
            switch self {
            case .loading: nil
            case .ready(let value), .failed(let value): value
            }
        }

        var isFailed: Bool {
            if case .failed = self { true } else { false }
        }
    }

    enum BlockID: CaseIterable, Sendable {
        case meetings
        case recent
        case numbers
        case actions
    }

    let environment: Environment
    let presentation: NoteRowPresentation

    private(set) var meetings: Block<[StartDayItem]> = .loading
    private(set) var recent: Block<[NoteRow]> = .loading
    /// The row of dictation numbers; a `nil` value means there is no row.
    private(set) var numbers: Block<StartNumbers?> = .loading
    /// The column of waiting actions; a `nil` value means there is no source, so no column.
    private(set) var actions: Block<StartActions.Waiting?> = .loading
    /// The meeting of the line of the day whose actions the column shows alone.
    private(set) var filter: NoteKey?
    /// Whether "Last notes" left a note out because an action of it waits: an empty list then is not "no notes".
    private(set) var recentLeftOut = false
    /// The draft being opened; no other one is asked for until the source answers.
    private(set) var openingDraft: StartActions.HeldDraft?
    /// The card whose draft opened last. Its source no longer lists it, so it is held here while Start is on screen.
    private(set) var openedDraft: StartActions.HeldDraft?
    /// The cards whose draft did not open, by the revision that was clicked.
    private(set) var failedDrafts: [ActionKey: String] = [:]
    private var appNames: [ConnectorID: String] = [:]
    /// The plugins whose note sources the library uses.
    private(set) var activePlugins: Set<PluginID> = []
    /// Nothing was ever recorded, written or dictated, and every source said so. A source that failed is not an empty
    /// Lintel, and neither is one whose plugin is still starting or could not start.
    var isFirstDay: Bool { listedNothing && numbers == .ready(nil) }
    /// Every plugin with notes runs, every one answered and none had a note.
    private var listedNothing = false
    /// "Now" as the screen draws it: the heading and the mark on the line of the day. Moves once a minute.
    private(set) var now: Date

    /// The reads of each block are numbered as they begin; `shown` is the newest one whose answer the block took.
    private var reads: [BlockID: Int] = [:]
    private var shown: [BlockID: Int] = [:]
    /// What each block of notes last showed of the sources' rows, and the change numbers they were read under: a
    /// source that does not answer keeps its rows until it changes.
    private var heard: [BlockID: (rows: [NoteRow], numbers: ChangeNumbers)] = [:]

    init(environment: Environment) {
        self.environment = environment
        presentation = NoteRowPresentation(calendar: environment.calendar, locale: environment.locale)
        now = environment.now()
    }

    var meetingsOn: Bool { activePlugins.contains(NoteCollection.meetingPlugin) }
    var dictationOn: Bool { activePlugins.contains(NoteCollection.dictationPlugin) }
    var voiceNotesOn: Bool { activePlugins.contains(NoteCollection.voicePlugin) }

    /// Today's date.
    var date: String {
        StartContent.heading(now: now, calendar: environment.calendar, locale: environment.locale)
    }

    /// Every inbox answered, nothing waits and actions are looked for. After an error, while the inbox is read and
    /// without a source, nothing says so.
    var isAllReviewed: Bool {
        if case .ready(let waiting?) = actions { waiting.isAllReviewed } else { false }
    }

    /// How many actions wait, that all is reviewed, or else today's date (spec "The screen", 1).
    var heading: String {
        if case .ready(let waiting?) = actions, waiting.total > 0 {
            return String(
                localized: "\(waiting.total) actions to review", locale: environment.locale,
                comment: "Start: the heading, how many actions wait for the user")
        }
        guard isAllReviewed else { return date }
        return String(
            localized: "All reviewed", locale: environment.locale,
            comment: "Start: the heading when no action waits")
    }

    /// The date under a heading that is about the actions.
    var subheading: String? {
        heading == date ? nil : date
    }

    // MARK: Actions

    var hasActionSources: Bool { !environment.actionSources().isEmpty }

    /// The cards of the column: the filtered meeting's, else the first that wait; a card whose draft was asked for
    /// keeps its place among them.
    var listedActions: [ActionItem] {
        let cards = filtered?.waiting ?? actions.value.flatMap { $0 }?.items ?? []
        return StartActions.listed(cards, holding: heldDrafts, filter: filter)
    }

    /// The opened one first: the place of the one being opened was taken with it on screen.
    private var heldDrafts: [StartActions.HeldDraft] {
        [openedDraft, openingDraft].compactMap { $0 }
    }

    /// Whether the column has a way to the list of all actions: more wait than it shows, and the route there is
    /// taken (`NotesWorkspaceModel` offers that list only while a source looks for actions). A filtered column has
    /// its own "Show all".
    var offersInbox: Bool {
        guard filtered == nil, let waiting = actions.value.flatMap({ $0 }) else { return false }
        // Counted as the source counts: a card whose draft opened takes a place in the column and waits no more.
        return waiting.hasInbox && waiting.total > listedActions.filter(StartActions.waits).count
    }

    /// The meeting of the line of the day the column is filtered to.
    var filtered: StartDayItem? {
        filter.flatMap { meeting($0) }
    }

    private func meeting(_ note: NoteKey) -> StartDayItem? {
        meetings.value?.first { $0.noteKey == note }
    }

    /// A click on a meeting with waiting actions filters the column to them; `false` for any other, which opens its
    /// note.
    func filterActions(to note: NoteKey) -> Bool {
        guard meeting(note)?.waiting.isEmpty == false else { return false }
        filter = note
        return true
    }

    func showAllActions() {
        filter = nil
    }

    #if DEBUG
    /// The design gallery draws a filtered column: the meeting is picked before anything is read.
    func previewFilter(_ note: NoteKey) {
        filter = note
    }
    #endif

    /// What a card of Start needs besides its action: the words of its state come from the full card's own
    /// `ActionCardPresentation`.
    func presentation(of item: ActionItem) -> ActionCardPresentation {
        var context = ActionCardContext(appName: appNames[item.connectorID] ?? "")
        context.format = ActionFormatting(locale: environment.locale, timeZone: environment.calendar.timeZone)
        context.now = now
        return ActionCardPresentation(item, context, isOfStart: true)
    }

    private func names(of items: [ActionItem]) async -> [ConnectorID: String] {
        var names: [ConnectorID: String] = [:]
        for connector in Set(items.map(\.connectorID)) {
            names[connector] = await environment.appName(connector)
        }
        return names
    }

    // MARK: The draft of a mail

    func way(of item: ActionItem, hidesContent: Bool) -> StartActions.Way {
        if case .done = item.state { return .opened }
        if failedDrafts[item.key] == item.revision {
            // A source that changed the card's state says on it what happened.
            return item.state == .ready ? .draftFailed : .review
        }
        guard StartActions.opensDraft(item, hidesContent: hidesContent) else { return .review }
        return .draft(isEnabled: openingDraft == nil)
    }

    /// Who of "To" has no address, in the full card's own words: the draft will be without them. Said only on a card
    /// that has, or had, the draft button, and never with the content hidden.
    func addressNote(of item: ActionItem, hidesContent: Bool) -> String? {
        guard !hidesContent, way(of: item, hidesContent: hidesContent) != .review else { return nil }
        let card = presentation(of: item)
        return card.field("to").flatMap { card.addressNote($0) }
    }

    /// The click on "Open as Draft": the card as it is drawn is handed to its source's `openAsDraft`, which opens
    /// nothing when the action has moved on. The click is taken at once, so a second one before the answer, or on a
    /// card that no longer offers it, does nothing and returns `nil`. Never `approve`.
    @discardableResult
    func openDraft(_ item: ActionItem) -> Task<Void, Never>? {
        let listed = listedActions
        guard openingDraft == nil, openedDraft?.item.key != item.key, failedDrafts[item.key] != item.revision,
            StartActions.opensDraft(item, hidesContent: false),
            let index = listed.firstIndex(where: { $0.key == item.key }),
            let source = environment.actionSources().first(where: { $0.pluginID == item.key.pluginID })
        else { return nil }
        openingDraft = StartActions.HeldDraft(item: item, index: index, filter: filter, day: environment.now())
        return Task {
            // A source that throws changed nothing, and its error's words are never shown.
            let state = try? await source.openAsDraft(item.key, revision: item.revision, shownAccountID: nil)
            took(state, of: item)
            await load()
        }
    }

    private func took(_ state: ActionState?, of item: ActionItem) {
        guard var draft = openingDraft else { return }
        openingDraft = nil
        guard let state, case .done = state else {
            if !draft.isLeft { failedDrafts[item.key] = item.revision }
            return
        }
        guard !draft.isLeft else { return }
        // The card opened before it goes now, and what stood under it moves up.
        if let before = openedDraft, before.filter == draft.filter, before.index < draft.index { draft.index -= 1 }
        draft.item.state = state
        openedDraft = draft
    }

    /// Start went off the screen: the opened card is not held any longer, and a failure is not said again.
    func leave() {
        openedDraft = nil
        openingDraft?.isLeft = true
        failedDrafts = [:]
        // The column was kept filtered only for the card that is gone now.
        if filter != nil, filtered?.waiting.isEmpty == true { filter = nil }
    }

    #if DEBUG
    /// The design gallery draws a card whose draft opened, or did not: set before anything is read.
    func previewOpenedDraft(_ item: ActionItem) {
        openedDraft = StartActions.HeldDraft(item: item, index: 0, filter: nil, day: now)
    }

    func previewFailedDraft(_ item: ActionItem) {
        failedDrafts[item.key] = item.revision
    }
    #endif

    // MARK: Reading

    /// The section's lifetime: reads every block, again whenever a source (or the set of sources) changes, and once
    /// a minute moves "now". Returns when cancelled.
    func run() async {
        let ticks = Task { [weak self, clock = environment.clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: .seconds(60)) } catch { return }
                await self?.tick()
            }
        }
        defer { ticks.cancel() }
        // Subscribed before the first read, so a change made while it runs is not lost.
        let changes = environment.library.changes(sourceSetChanges: environment.sourceSetChanges())
        let (actionChanges, actionChanged) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        var numbers = followNumbers()
        var actions = followActions(actionChanged)
        defer {
            numbers?.cancel()
            for task in actions { task.cancel() }
        }
        // The reads run side by side: a change is read while an earlier read still waits for a slow source.
        await withDiscardingTaskGroup { reads in
            reads.addTask { await self.load() }
            reads.addTask { await self.load(after: actionChanges) }
            for await _ in changes {
                if Task.isCancelled { break }
                // The source of now: Dictation may have been switched on or off.
                let next = followNumbers()
                numbers?.cancel()
                numbers = next
                let sources = followActions(actionChanged)
                for task in actions { task.cancel() }
                actions = sources
                reads.addTask { await self.load() }
            }
            actionChanged.finish()
        }
    }

    private func load(after changes: AsyncStream<Void>) async {
        await withDiscardingTaskGroup { reads in
            for await _ in changes { reads.addTask { await self.load() } }
        }
    }

    /// Reads the numbers again after every change the activity source of now reports (a dictation was counted).
    private func followNumbers() -> Task<Void, Never>? {
        guard let changes = environment.activitySources().first?.changes() else { return nil }
        return Task { [weak self] in
            for await _ in changes { await self?.retry(.numbers) }
        }
    }

    /// Reads again after every change an action source of now reports: what waits decides the column, the meetings'
    /// counts and which notes are the last ones.
    private func followActions(_ changed: AsyncStream<Void>.Continuation) -> [Task<Void, Never>] {
        environment.actionSources().map { source in
            let changes = source.changes()
            return Task {
                for await _ in changes { changed.yield() }
            }
        }
    }

    /// Moves "now" (and a meeting that still runs with it); a new day is read again.
    func tick() async {
        let current = environment.now()
        guard environment.calendar.isDate(now, inSameDayAs: current) else {
            await load()
            return
        }
        now = current
        switch meetings {
        case .loading: break
        case .ready(let items): meetings = .ready(items.map { $0.running(at: current) })
        case .failed(let items): meetings = .failed(items.map { $0.running(at: current) })
        }
    }

    func load() async {
        // A new day's date and mark come with its meetings (`loadMeetings`): yesterday's list never stands under them.
        let current = environment.now()
        if environment.calendar.isDate(now, inSameDayAs: current) { now = current }
        if let opened = openedDraft, !environment.calendar.isDate(opened.day, inSameDayAs: current) {
            openedDraft = nil
        }
        // Numbered before the first wait: the order of the reads is the order in which they asked.
        let meetingsRead = begin(.meetings)
        let recentRead = begin(.recent)
        let numbersRead = begin(.numbers)
        let actionsRead = begin(.actions)
        async let numbers: Void = loadNumbers(read: numbersRead)
        async let actions: Void = loadActions(read: actionsRead)
        let state = await refreshSources()
        async let meetings: Void = loadMeetings(state, read: meetingsRead)
        async let recent: Void = loadRecent(state, read: recentRead)
        _ = await (numbers, actions, meetings, recent)
        if reads[.meetings] == meetingsRead, reads[.recent] == recentRead { await forgetAnswers() }
    }

    /// Takes the sources of now into the library (a change that came while nothing listened, as with a closed
    /// window, is not in it yet) and says how complete they are. The state is asked first: plugins that finish
    /// starting in between then only add sources, never leave a `complete` answer over an older set.
    private func refreshSources() async -> NoteSourcesState {
        let state = environment.sourcesState()
        await environment.library.refreshSources()
        // What an earlier read was answered is not this one's: the sources are asked.
        await forgetAnswers()
        return state
    }

    /// Lets go of the answers kept for the lists Start asks for: "Try Again", and the palette, ask the sources.
    private func forgetAnswers() async {
        await environment.library.forgetAnswers(of: ListRequest(query: nil, size: max(1, environment.pageSize)))
    }

    /// "Try Again" of one block: the others are not read.
    func retry(_ block: BlockID) async {
        // What waits decides the meetings' counts and the last notes too, so everything is read.
        if block == .actions { return await load() }
        let read = begin(block)
        // The numbers are not a note source: the library stays as it is.
        if block == .numbers { return await loadNumbers(read: read) }
        let state = await refreshSources()
        switch block {
        case .meetings: await loadMeetings(state, read: read)
        case .recent: await loadRecent(state, read: read)
        case .numbers, .actions: break
        }
        if reads[block] == read { await forgetAnswers() }
    }

    private func begin(_ block: BlockID) -> Int {
        let read = (reads[block] ?? 0) + 1
        reads[block] = read
        return read
    }

    /// Whether `read` may put its answer on screen: it was not cancelled, and no later read has. A cancelled one
    /// takes nothing from the others.
    private func take(_ block: BlockID, _ read: Int) -> Bool {
        guard !Task.isCancelled, read >= shown[block] ?? 0 else { return false }
        shown[block] = read
        return true
    }

    /// The first page of a block as the sources stand: the first one is asked with the budget, a later one takes
    /// what has come since.
    private func firstPage(of collection: NoteCollection, waits: Bool, numbers: ChangeNumbers) async -> NoteListing {
        await environment.library.list(
            matching: nil, after: nil, limit: environment.pageSize, collection: collection, numbers: numbers,
            keeping: true, waits: waits)
    }

    /// The rows of a first page and, of the sources that have not answered, what the block showed of them before: as
    /// in the Notes list, a silent source's notes stay until that source changes.
    private func staying(_ listing: NoteListing, of block: BlockID, numbers: ChangeNumbers) -> [NoteRow] {
        let silent = Set(listing.unavailable.filter { $0.reason == .timedOut }.map(\.pluginID))
        guard let before = heard[block], !silent.isEmpty else { return listing.rows }
        let kept = before.rows.filter { row in
            let source = row.id.key.pluginID
            return silent.contains(source) && before.numbers.of(source) == numbers.of(source)
        }
        let ids = Set(kept.map(\.id))
        var rows = listing.rows.filter { !ids.contains($0.id) } + kept
        rows.sort { NoteSortPosition($0).isBefore(NoteSortPosition($1)) }
        return rows
    }

    /// Shows the line of the day as soon as the sources' budget has passed and follows the late ones until each has
    /// answered or the library has given it up, or a later read of this block has begun.
    private func loadMeetings(_ state: NoteSourcesState, read: Int) async {
        var waits = true
        while !Task.isCancelled {
            let numbers = environment.changeNumbers()
            let first = await firstPage(of: .meetings, waits: waits, numbers: numbers)
            waits = false
            await showMeetings(first, state, read: read, numbers: numbers)
            guard !first.pending.isEmpty, reads[.meetings] == read else { return }
            await environment.library.nextUpdate(after: first.version)
            guard reads[.meetings] == read else { return }
        }
    }

    private func showMeetings(
        _ first: NoteListing, _ state: NoteSourcesState, read: Int, numbers: ChangeNumbers
    ) async {
        let now = environment.now()
        let oldest = StartContent.oldestStart(forDayOf: now, calendar: environment.calendar)
        var rows: [NoteRow] = []
        var listing = first
        var page = staying(first, of: .meetings, numbers: numbers)
        // A source that answers only for a later page may give a row that was kept for it.
        var seen: Set<NoteItemID> = []
        var failed = false
        while true {
            if listing.restarted { (rows, seen) = ([], []) }
            rows += page.filter { seen.insert($0.id).inserted }
            failed = listing.unavailable.contains {
                $0.pluginID == NoteCollection.meetingPlugin && !first.pending.contains($0.pluginID)
            }
            // Newest first: a row older than yesterday means today's are all here.
            if let last = listing.rows.last, last.startedAt < oldest { break }
            // While a source is awaited the list has no next page, as the Notes list asks for none.
            guard let cursor = listing.next, first.pending.isEmpty, !failed, !Task.isCancelled else { break }
            listing = await environment.library.list(
                matching: nil, after: cursor, limit: environment.pageSize, collection: .meetings)
            page = listing.rows
        }
        let plugins = Set(await environment.library.activePluginIDs)
        var items = StartContent.meetings(in: rows, now: now, presentation: presentation)
        let sources = environment.actionSources()
        for index in items.indices {
            guard let key = items[index].noteKey else { continue }
            items[index].waiting = await StartActions.waiting(from: key, in: sources)
        }
        let names = await names(of: items.flatMap(\.waiting))
        guard take(.meetings, read) else { return }
        heard[.meetings] = (rows, numbers)
        activePlugins = plugins
        self.now = now
        appNames.merge(names) { $1 }
        if state == .starting, !plugins.contains(NoteCollection.meetingPlugin) {
            // Meetings may be one of the plugins still starting: not "off" yet.
            meetings = .loading
        } else if first.pending.contains(NoteCollection.meetingPlugin), items.isEmpty {
            // Still being read: neither "no meetings" nor an error.
            meetings = .loading
        } else {
            meetings = failed ? .failed(items) : .ready(items)
        }
        // Reviewed meanwhile: the column goes back to everything that waits, unless a draft asked for here is shown.
        if filter != nil, filtered?.waiting.isEmpty != false,
            filtered == nil || !heldDrafts.contains(where: { $0.filter == filter })
        {
            filter = nil
        }
    }

    /// "Last notes", shown and followed as the line of the day is (`loadMeetings`).
    private func loadRecent(_ state: NoteSourcesState, read: Int) async {
        var waits = true
        while !Task.isCancelled {
            let numbers = environment.changeNumbers()
            let first = await firstPage(of: .all, waits: waits, numbers: numbers)
            waits = false
            await showRecent(first, state, read: read, numbers: numbers)
            guard !first.pending.isEmpty, reads[.recent] == read else { return }
            await environment.library.nextUpdate(after: first.version)
            guard reads[.recent] == read else { return }
        }
    }

    private func showRecent(_ first: NoteListing, _ state: NoteSourcesState, read: Int, numbers: ChangeNumbers) async {
        var notes: [NoteRow] = []
        var rows: [NoteRow] = []
        var listing = first
        var page = staying(first, of: .recent, numbers: numbers)
        var seen: Set<NoteItemID> = []
        var listedAnything = false
        var down: Set<PluginID> = []
        var overlaysAvailable = true
        var leftOut = false
        let sources = environment.actionSources()
        while true {
            if listing.restarted {
                notes = []
                rows = []
                seen = []
                down = []
                overlaysAvailable = true
                leftOut = false
            }
            page = page.filter { seen.insert($0.id).inserted }
            rows += page
            listedAnything = listedAnything || !page.isEmpty
            down.formUnion(listing.unavailable.map(\.pluginID))
            overlaysAvailable = overlaysAvailable && listing.overlaysAvailable
            for row in page.filter(StartContent.isRecentNote) where notes.count < StartContent.recentCount {
                if await StartActions.waiting(from: row.id.key, in: sources).isEmpty {
                    notes.append(row)
                } else {
                    leftOut = true
                }
            }
            guard notes.count < StartContent.recentCount, let cursor = listing.next, first.pending.isEmpty,
                !Task.isCancelled
            else { break }
            listing = await environment.library.list(
                matching: nil, after: cursor, limit: environment.pageSize, collection: .all)
            page = listing.rows
        }
        let plugins = Set(await environment.library.activePluginIDs)
        guard take(.recent, read) else { return }
        heard[.recent] = (rows, numbers)
        activePlugins = plugins
        // Only a known "nothing": every plugin with notes runs and every source answered.
        listedNothing = state == .complete && !listedAnything && down.isEmpty && overlaysAvailable
        recentLeftOut = leftOut
        let shown = notes
        // A dictation source that did not answer takes nothing from this block: dictations are not notes here.
        let awaited = first.pending.subtracting([NoteCollection.dictationPlugin])
        let complete =
            down.subtracting([NoteCollection.dictationPlugin]).subtracting(awaited).isEmpty && overlaysAvailable
        switch state {
        case .starting where shown.isEmpty: recent = .loading
        // A plugin that could not start has no source at all, so nothing above saw its notes missing.
        case .failed: recent = .failed(shown)
        // Still being read, with nothing to show yet.
        case .starting, .complete:
            recent = !awaited.isEmpty && shown.isEmpty ? .loading : complete ? .ready(shown) : .failed(shown)
        }
    }

    private func loadActions(read: Int) async {
        let sources = environment.actionSources()
        guard !sources.isEmpty else {
            if take(.actions, read) {
                actions = .ready(nil)
                filter = nil
                openedDraft = nil
            }
            return
        }
        let (waiting, failed) = await StartActions.read(sources, pageSize: environment.actionPageSize)
        let again = await waitsAgain(in: sources)
        let names = await names(of: waiting.items)
        guard take(.actions, read) else { return }
        appNames.merge(names) { $1 }
        // The source lists it as waiting again, or has it no more: then it is a card like every other, or none.
        if let again, openedDraft?.item.key == again { openedDraft = nil }
        actions = failed ? .failed(waiting) : .ready(waiting)
    }

    /// The opened card, when its source has it as waiting again, or not at all. A source that does not answer says
    /// nothing.
    private func waitsAgain(in sources: [any ActionSource]) async -> ActionKey? {
        guard let opened = openedDraft,
            let source = sources.first(where: { $0.pluginID == opened.item.key.pluginID }),
            let cards = try? await source.actions(for: opened.item.noteKey)
        else { return nil }
        let waits = cards.first { $0.key == opened.item.key }.map(StartActions.waits) ?? true
        return waits ? opened.item.key : nil
    }

    /// Without a source there are no numbers. A read that fails says so and never stands for a zero.
    private func loadNumbers(read: Int) async {
        guard let activity = environment.activitySources().first else {
            if take(.numbers, read) { numbers = .ready(nil) }
            return
        }
        let today = CalendarDay(environment.now(), in: environment.calendar.timeZone)
        do {
            let days = try await activity.days(from: today.adding(days: 1 - StartNumbers.daysRead), to: today)
            guard take(.numbers, read) else { return }
            numbers = .ready(
                StartNumbers(days: days, today: today, calendar: environment.calendar, locale: environment.locale))
        } catch {
            guard take(.numbers, read) else { return }
            numbers = .failed(nil)
        }
    }
}
