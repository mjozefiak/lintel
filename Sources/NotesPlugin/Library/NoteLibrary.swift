import Foundation
import LintelKit
import os

/// The read side of Notes: merges what the active plugins' `NoteSource`s list with Notes' own manual notes and
/// overlay metadata into explorer rows (spec "Code layout", step 3.1).
///
/// - Every source is asked under its own budget (150 ms, on the injected clock); one that throws or overruns is
///   `unavailable` for that page and costs only its own rows. Any throw means "unknown": it never reports a note
///   as gone and never detaches anything.
/// - Sources list newest first and page by their own cursor; the library keeps a small buffer per source and
///   merges by start time, so its cursor pages across all of them.
/// - A key is routed to the source whose `pluginID` it carries. Items whose key belongs to another plugin, and a
///   repeated key, are dropped and counted in the log (ids only, never text).
/// - The library never writes. It detaches only through `OverlayDetacher`, and only for an overlay whose
///   recorded start differs from the source's (before the row is shown) or, in the sweep, for a key an OPEN
///   source's `exists` does not return.
/// - Manual notes, detached overlays and kept overlays of an off source come from the `OverlayIndex`. A text query
///   asks `notes.sqlite` too (`NoteSearch`): those rows are listed when their text matches, and a corrected layer
///   is found by what it says now.
actor NoteLibrary {
    private let provider: @MainActor @Sendable () -> [any NoteSource]
    let overlays: any OverlayIndex
    private let detacher: any OverlayDetacher
    let clock: any Clock<Duration>
    let budget: Duration
    let logger: Logger
    /// What each source last said to the first page of each list, or the call that runs (`NoteLibrary+Reading`).
    var listReadings: [ReadingKey: SourceReading] = [:]
    /// The budgets of the reads that have not answered.
    var listHolds: [ReadingKey: SourceHold] = [:]
    /// Counts every change of those states, and who waits for the next one.
    var version = 0
    var updateWaiters: [Int: AsyncStream<Void>.Continuation] = [:]
    /// The sources that said their notes changed since `takeSignalled()`, and whether the set of sources was told.
    private var signalled: Set<PluginID> = []
    private var setSignalled = false
    /// The plugin is off: no list starts a read.
    var isStopped = false
    /// The newest wish of the explorer's list, and whether its budget has passed (`NoteLibrary+Reading`).
    var wishSerial = 0
    var isWishDue = false
    var wishTimer: Task<Void, Never>?
    var wished: ListRequest?
    var nextToken = 0

    private(set) var sources = NoteSourceSet([])
    private var generation = 0
    private var hasLoadedSources = false
    private var loading: Task<Void, Never>?
    /// The first set of sources stays (a gallery's library, whose sources are values).
    private let keepsSources: Bool
    private var reportedDrops = Set<NoteSourceSet.Drop>()
    /// Overlays whose `startedAt` no longer matches the source but whose detach threw (a newer schema, a locked
    /// store): shown as detached ("Recording removed") in memory, by `docID`, so the old text is never shown as
    /// the live note's and a kept one is not lost from the list. A later successful detach makes the store the
    /// owner of the row again.
    private var detachedInMemory: [Int64: OverlayRecord] = [:]

    init(
        sources provider: @escaping @MainActor @Sendable () -> [any NoteSource], overlays: any OverlayIndex,
        detacher: any OverlayDetacher, clock: any Clock<Duration> = ContinuousClock(),
        budget: Duration = SourceFanOut.defaultBudget, keepsSources: Bool = false,
        logger: Logger = Logger(subsystem: "com.lintelapp", category: "notes.library")
    ) {
        self.provider = provider
        self.overlays = overlays
        self.detacher = detacher
        self.clock = clock
        self.budget = budget
        self.keepsSources = keepsSources
        self.logger = logger
    }

    // MARK: Sources

    /// Reads the active sources again (a plugin was switched on or off). Cursors made before this start over.
    func refreshSources() async {
        let raw = await provider()
        let set = NoteSourceSet(raw)
        for drop in set.dropped where reportedDrops.insert(drop).inserted {
            switch drop {
            case .duplicate(let id): logger.error("note source dropped: duplicate id \(id.rawValue, privacy: .public)")
            case .invalidID(let id): logger.error("note source dropped: invalid id \(id.rawValue, privacy: .public)")
            }
        }
        // The same sources again (a plugin toggled elsewhere): the cursors stay good, so no page restarts.
        if hasLoadedSources, keepsSources || set.isSame(as: sources) { return }
        cancelReadings()
        sources = set
        generation += 1
        hasLoadedSources = true
    }

    /// The first read of the set, shared by calls that arrive together (a second read would start every cursor over).
    func ensureSources() async {
        if hasLoadedSources { return }
        if let loading {
            await loading.value
            return
        }
        let task = Task { await refreshSources() }
        loading = task
        await task.value
        loading = nil
    }

    /// Plugins with overlays whose existence the last sweep could not decide (off, failed, no answer, timed out).
    private(set) var undecidedOwners: Set<PluginID> = []

    /// The plugins whose sources the library uses, in the order the shell handed them over.
    var activePluginIDs: [PluginID] { sources.order }

    func source(accepted id: PluginID) -> (any NoteSource)? { sources.accepted[id] }

    /// The source that owns a key, or `nil` when its plugin has none (off, failed, dropped).
    func source(for key: NoteKey) async -> (any NoteSource)? {
        await ensureSources()
        return sources.accepted[key.pluginID]
    }

    /// Whether any active source records removals (`NoteSourceRemovals`).
    func hasRemovalSources() async -> Bool {
        await ensureSources()
        return sources.accepted.values.contains { $0 is any NoteSourceRemovals }
    }

    /// Removed notes leave the in-memory copies too.
    func forget(_ keys: Set<NoteKey>) {
        detachedInMemory = detachedInMemory.filter { !keys.contains($0.value.key) }
    }

    /// One stream that yields when any source says its notes changed or the set of sources changed. Pass the
    /// context's `noteSourcesChanged()` stream. The library has already read the new set when it yields; a source's own change stream is followed from the
    /// first read on.
    nonisolated func changes(sourceSetChanges: AsyncStream<Void>) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task { [weak self] in
            var watchers: [Task<Void, Never>] = []
            func restart() async {
                for watcher in watchers { watcher.cancel() }
                guard let self else { return }
                await self.refreshSources()
                let current = await self.currentSources()
                watchers = current.map { source in
                    // Subscribe here, before the caller yields or waits again: a watcher that subscribed in its
                    // own task could start after a change was signalled, and that change was lost.
                    let changes = source.makeChanges()
                    let id = source.pluginID
                    return Task { [weak self] in
                        for await _ in changes {
                            // A stream that was cancelled still hands out what it had buffered.
                            if Task.isCancelled { return }
                            await self?.signal(id)
                            continuation.yield()
                        }
                    }
                }
            }
            await restart()
            for await _ in sourceSetChanges {
                if Task.isCancelled { break }
                await restart()
                await self?.signalSet()
                continuation.yield()
            }
            for watcher in watchers { watcher.cancel() }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func currentSources() -> [any NoteSource] {
        sources.order.compactMap { sources.accepted[$0] }
    }

    private func signal(_ source: PluginID) { signalled.insert(source) }

    private func signalSet() { setSignalled = true }

    /// What was said to have changed since the last call: sources, and whether the set of sources was told.
    func takeSignalled() -> (sources: Set<PluginID>, set: Bool) {
        defer { (signalled, setSignalled) = ([], false) }
        return (signalled, setSignalled)
    }

    func included(in collection: NoteCollection?) -> [PluginID] {
        sources.order.filter { collection?.includesSource($0) ?? true }
    }

    // MARK: Listing

    /// One page of rows, newest first. `after` is the `next` of the previous page.
    /// `collection` limits the page to one of the explorer's collections; `nil` (or `.all`) lists everything. A
    /// cursor belongs to the collection it was made for. A first page is put together from what each source has said
    /// (`NoteLibrary+Reading`); `numbers` say which reads are too old to use. With `waits` it first waits for each
    /// source at most the budget. With `keeping` an answer stays for the next first page of the same list instead of
    /// being read anew.
    func list(
        matching query: NormalizedQuery?, after: NoteListCursor?, limit: Int, collection: NoteCollection? = nil,
        numbers: ChangeNumbers = ChangeNumbers(), keeping: Bool = false, waits: Bool = true, wish: Int? = nil
    ) async -> NoteListing {
        await ensureSources()
        let size = max(1, limit)
        let text = (query?.isEmpty == false) ? query : nil
        if waits, after == nil, wish == nil { forgetAnswers(ofSearchesOtherThan: text) }
        // A first page, also one that starts over because the set of sources changed.
        if waits, after.map({ $0.generation != generation }) ?? true {
            await settle(matching: text, limit: size, collection: collection, numbers: numbers)
        }
        let currentGeneration = generation
        let accepted = sources
        var restarted = false
        var cursor = after
        if let existing = after, existing.generation != currentGeneration {
            cursor = nil
            restarted = true
        }
        var progress = cursor?.sources ?? [:]
        var unavailable: [UnavailableSource] = []
        var overlaysAvailable = true

        // 1. Fill every source's buffer: a first page from the states of the sources, a later one all at once, each
        // under its budget.
        let included = accepted.order.filter { collection?.includesSource($0) ?? true }
        var search = cursor?.search
        let isFirstSearchPage = text != nil && search == nil
        if isFirstSearchPage, let text { search = await readSearch(text, included: included) }
        let fills: [SourceFill]
        let seen = version
        if cursor == nil {
            // A list of a wish that a newer one replaced starts and ends no read.
            if wish == nil || wish == wishSerial {
                ensureReadings(accepted, ids: included, query: text, size: size, numbers: numbers)
            }
            let list = ListRequest(query: text, size: size)
            fills = self.fills(included, of: list)
            if !keeping { forgetAnswers(of: list) }
        } else {
            fills = await fill(
                accepted, ids: included, progress: progress, query: text, search: search, size: size)
        }
        for fill in fills {
            var state = progress[fill.pluginID] ?? SourceProgress()
            state.next = fill.next
            state.exhausted = fill.exhausted
            state.total = fill.total ?? state.total
            state.removed += fill.removed
            if !fill.fetched.isEmpty {
                let resolved = await resolve(fill.fetched)
                if !resolved.overlaysAvailable { overlaysAvailable = false }
                state.buffer.append(contentsOf: resolved.items)
                state.buffer.sort {
                    NoteSortPosition(date: $0.summary.startedAt, tie: $0.summary.id.rawValue).isBefore(
                        NoteSortPosition(date: $1.summary.startedAt, tie: $1.summary.id.rawValue))
                }
            }
            if let reason = fill.failure {
                unavailable.append(UnavailableSource(pluginID: fill.pluginID, reason: reason))
            } else if state.buffer.isEmpty, !state.exhausted {
                // Pages without items that never end: treat it as not answering rather than loop.
                unavailable.append(UnavailableSource(pluginID: fill.pluginID, reason: .failed))
            }
            progress[fill.pluginID] = state
        }
        let down = Set(unavailable.map(\.pluginID))

        // 2. Notes' own rows (manual, detached, kept overlays of a source that is off or did not answer).
        let live = Set(accepted.order).subtracting(down)
        var local: [NoteRow] = []
        if text == nil {
            let rows = await localRows(excludingPlugins: live)
            local = rows.rows.filter { collection?.contains($0) ?? true }
            if !rows.available { overlaysAvailable = false }
        } else if isFirstSearchPage, let found = search {
            let listed = Set(progress.values.flatMap { $0.buffer.map(\.summary.id) })
            let rows = await searchRows(
                found, included: included, listed: listed, live: live, collection: collection)
            search?.rows = rows.rows
            local = rows.rows
            unavailable += rows.unavailable
            if !rows.overlaysAvailable { overlaysAvailable = false }
        } else {
            local = search?.rows ?? []
            if search?.available == false { overlaysAvailable = false }
        }
        let localCount = local.count
        let boundary = cursor?.boundary
        local = local.filter { row in boundary.map { $0.isBefore(NoteSortPosition(row)) } ?? true }
        local.sort { NoteSortPosition($0).isBefore(NoteSortPosition($1)) }

        // 3. Merge the heads until the page is full.
        var rows: [NoteRow] = []
        var emitted = Set<NoteItemID>()
        var localIndex = 0
        while rows.count < size {
            var best: (position: NoteSortPosition, plugin: PluginID?)?
            for id in included {
                guard let head = progress[id]?.buffer.first else { continue }
                let position = NoteSortPosition(date: head.summary.startedAt, tie: head.summary.id.rawValue)
                if let current = best, !position.isBefore(current.position) { continue }
                best = (position, id)
            }
            if localIndex < local.count {
                let position = NoteSortPosition(local[localIndex])
                if let current = best, !position.isBefore(current.position) {
                    // A source's head is earlier: keep it.
                } else {
                    best = (position, nil)
                }
            }
            guard let chosen = best else { break }
            if let plugin = chosen.plugin, var state = progress[plugin] {
                let item = state.buffer.removeFirst()
                progress[plugin] = state
                let row = Self.row(for: item)
                if emitted.insert(row.id).inserted { rows.append(row) }
            } else {
                let row = local[localIndex]
                localIndex += 1
                if emitted.insert(row.id).inserted { rows.append(row) }
            }
        }

        // 4. The cursor, and the total.
        let remainingLocal = localIndex < local.count
        let moreFromSources = included.contains { id in
            guard let state = progress[id] else { return false }
            return !state.buffer.isEmpty || (!state.exhausted && !down.contains(id))
        }
        let next: NoteListCursor? =
            (remainingLocal || moreFromSources)
            ? NoteListCursor(
                generation: currentGeneration, boundary: rows.last.map(NoteSortPosition.init) ?? boundary,
                sources: progress, search: search)
            : nil
        let total =
            included.reduce(0) { $0 + max(0, (progress[$1]?.total ?? 0) - (progress[$1]?.removed ?? 0)) } + localCount
        return NoteListing(
            rows: rows, next: next, total: total, unavailable: unavailable, overlaysAvailable: overlaysAvailable,
            restarted: restarted, pending: Set(fills.filter(\.isPending).map(\.pluginID)),
            limit: fills.compactMap(\.limit).max(), held: Set(fills.filter(\.isHeld).map(\.pluginID)), version: seen)
    }

    // MARK: Counts

    /// How many notes each collection holds, for the sidebar (browse numbers, never a search's hit counts). Each
    /// source answers under its own budget with its live count (`NoteSourceTrash.liveCount`, a cheap `COUNT`) or,
    /// for a source without it, the total of a page of one row; Notes' own rows (manual notes, kept copies) are
    /// classified by key and kind. A source that does not answer leaves the collections it feeds `nil`, so the
    /// caller keeps the number it knew.
    func counts() async -> NoteCollectionCounts {
        await ensureSources()
        let accepted = sources
        let budget = budget
        let clock = clock
        let totals = await withTaskGroup(of: (PluginID, Int?).self) { group in
            for id in accepted.order {
                guard let source = accepted.accepted[id] else { continue }
                group.addTask {
                    if let trash = source as? any NoteSourceTrash {
                        let outcome = await SourceFanOut.call(budget: budget, clock: clock) {
                            try await trash.liveCount()
                        }
                        if case .value(let count) = outcome { return (id, count) }
                    }
                    let outcome = await SourceFanOut.call(budget: budget, clock: clock) {
                        try await source.list(matching: nil, after: nil, limit: 1)
                    }
                    if case .value(let page) = outcome { return (id, page.total) }
                    return (id, nil)
                }
            }
            var all: [(PluginID, Int?)] = []
            for await result in group { all.append(result) }
            return all
        }
        let down = Set(totals.filter { $0.1 == nil }.map(\.0))
        let live = Set(accepted.order).subtracting(down)
        let local = await localRows(excludingPlugins: live).rows
        var counts = NoteCollectionCounts(all: 0, meetings: 0, dictations: 0)
        counts.asksVoiceSource = accepted.accepted[NoteCollection.voicePlugin] != nil
        for (id, total) in totals {
            for collection in NoteCollection.allCases where collection.includesSource(id) {
                guard let total, let known = counts.count(of: collection) else {
                    counts.set(nil, for: collection)
                    continue
                }
                counts.set(known + total, for: collection)
            }
        }
        for row in local {
            for collection in NoteCollection.allCases where collection.contains(row) {
                if let known = counts.count(of: collection) { counts.set(known + 1, for: collection) }
            }
        }
        return counts
    }

    static func row(for item: SourceProgress.Item) -> NoteRow {
        NoteRow(
            id: .live(item.summary.id), summary: item.summary, badge: NoteBadge(state: item.summary.state),
            overlays: item.overlays, isReadOnly: false)
    }

    // MARK: Fetching

    private func fill(
        _ set: NoteSourceSet, ids: [PluginID], progress: [PluginID: SourceProgress], query: NormalizedQuery?,
        search: NoteSearch?, size: Int
    ) async -> [SourceFill] {
        let budget = budget
        let clock = clock
        let logger = logger
        return await withTaskGroup(of: SourceFill?.self) { group in
            for id in ids {
                guard let source = set.accepted[id] else { continue }
                let state = progress[id] ?? SourceProgress()
                if state.exhausted || state.buffer.count >= size { continue }
                group.addTask {
                    await Self.fetch(
                        source, state: state, query: query, search: search, size: size, budget: budget, clock: clock,
                        logger: logger)
                }
            }
            var all: [SourceFill] = []
            for await fill in group { if let fill { all.append(fill) } }
            return all
        }
    }

    /// Pages through one source until its buffer holds `size` items, or it ends or does not answer. Each call has
    /// the budget, or ends when `deadline` returns.
    ///
    /// A search's first page also reads on until every note Notes has text of was either listed or passed (newest
    /// first), so a note found by both is listed once and the total is right.
    static func fetch(
        _ source: any NoteSource, state: SourceProgress, query: NormalizedQuery?, search: NoteSearch?, size: Int,
        budget: Duration, deadline: (@Sendable () async throws -> Void)? = nil, clock: any Clock<Duration>,
        logger: Logger
    ) async -> SourceFill {
        var fill = SourceFill(pluginID: source.pluginID, next: state.next, exhausted: state.exhausted)
        var seen = Set(state.buffer.map(\.summary.id))
        var held = state.buffer.count
        var attempts = 0
        var stalls = 0
        // Listed as Notes' own rows already (only a later page has such rows).
        let separate = Set(search?.rows.map(\.id) ?? [])
        // The start of each note still to be seen; only a first page has any.
        var awaited: [NoteKey: Int64] = [:]
        if let search, state.next == nil {
            for (key, note) in search.overlaid where key.pluginID == source.pluginID {
                if note.layers.isEmpty, search.hits[key] == nil { continue }
                awaited[key] = note.startedAtMs ?? .min
            }
        }
        while !fill.exhausted, (held < size && attempts < 4) || (!awaited.isEmpty && stalls < 4) {
            let cursor = fill.next
            let operation: @Sendable () async throws -> NotePage = {
                try await source.list(matching: query, after: cursor, limit: size)
            }
            let outcome =
                if let deadline {
                    await SourceFanOut.call(until: deadline, operation)
                } else {
                    await SourceFanOut.call(budget: budget, clock: clock, operation)
                }
            switch outcome {
            case .value(let page):
                var dropped = 0
                var added = 0
                var replaced = 0
                for item in page.items {
                    guard item.id.pluginID == source.pluginID, seen.insert(item.id).inserted else {
                        dropped += 1
                        continue
                    }
                    added += 1
                    awaited[item.id] = nil
                    var shown = item
                    if separate.contains(.live(item.id)) {
                        replaced += 1
                        continue
                    }
                    if let search {
                        if let merged = search.merged(item) {
                            shown = merged
                        } else if await stillMatches(item, in: source, search: search, budget: budget, clock: clock) {
                            shown.matches = []
                        } else {
                            replaced += 1
                            continue
                        }
                    }
                    fill.fetched.append(shown)
                    held += 1
                }
                fill.removed += replaced
                // A page that only held replaced text is no sign of a source that never ends.
                if replaced == 0 { attempts += 1 }
                stalls = added == 0 ? stalls + 1 : 0
                if let oldest = page.items.map({ NoteTime.milliseconds($0.startedAt) }).min() {
                    awaited = awaited.filter { $0.value <= oldest }
                }
                if dropped > 0 {
                    logger.error(
                        "note source \(source.pluginID.rawValue, privacy: .public): dropped \(dropped) items (foreign or repeated key)"
                    )
                }
                fill.total = page.total
                fill.next = page.next
                fill.exhausted = page.next == nil
            // Reading on past a full page is extra: a failure there costs nothing that page needs.
            case .timedOut:
                fill.failure = held < size ? .timedOut : nil
                return fill
            case .failed:
                fill.failure = held < size ? .failed : nil
                return fill
            case .cancelled:
                return fill
            }
        }
        return fill
    }

    /// A hit the source could not place in one layer (the words are spread, say over the title and the notes):
    /// kept only when the title and one layer the user did not correct still hold them all.
    private static func stillMatches(
        _ item: NoteSummary, in source: any NoteSource, search: NoteSearch, budget: Duration,
        clock: any Clock<Duration>
    ) async -> Bool {
        guard item.matches.isEmpty, !search.words.isEmpty, let note = search.overlay(of: item) else { return false }
        let key = item.id
        let outcome = await SourceFanOut.call(budget: budget, clock: clock) { try await source.content(for: key) }
        guard case .value(let content?) = outcome else { return false }
        return content.layers.contains { layer in
            !note.layers.contains(layer.id) && NoteSearch.covers(search.words, in: [item.title, layer.markdown])
        }
    }

    // MARK: Overlays

    /// Attaches the live overlays to freshly listed items. An overlay written against another start time than
    /// the source now reports is detached (through the detacher) before the item can be shown, and is not merged.
    func resolve(_ fetched: [NoteSummary]) async -> (items: [SourceProgress.Item], overlaysAvailable: Bool) {
        let keys = fetched.map(\.id)
        let records: [OverlayRecord]
        do {
            records = try await overlays.overlays(for: keys)
        } catch {
            logger.error(
                "overlay index unreadable while listing: \(String(describing: type(of: error)), privacy: .public)")
            return (fetched.map { SourceProgress.Item(summary: $0, overlays: []) }, false)
        }
        var byKey: [NoteKey: [OverlayRecord]] = [:]
        for record in records { byKey[record.key, default: []].append(record) }
        var items: [SourceProgress.Item] = []
        for summary in fetched {
            let found = (byKey[summary.id] ?? []).sorted { $0.layer < $1.layer }
            let started = NoteTime.milliseconds(summary.startedAt)
            if found.contains(where: { $0.startedAtMs.map { $0 != started } ?? false }) {
                do {
                    try await detacher.detach(summary.id, reason: .startedAtChanged(sourceStartedAtMs: started))
                } catch {
                    logger.error("detach failed: \(String(describing: type(of: error)), privacy: .public)")
                    for record in found { detachedInMemory[record.docID] = record }
                }
                items.append(SourceProgress.Item(summary: summary, overlays: []))
            } else {
                items.append(SourceProgress.Item(summary: summary, overlays: found))
            }
        }
        return (items, true)
    }

    func localRows(excludingPlugins live: Set<PluginID>) async -> (rows: [NoteRow], available: Bool) {
        var rows: [NoteRow] = []
        var available = true
        do {
            for record in try await overlays.manualNotes() {
                let summary = NoteSummary(
                    id: record.key, kind: .manual, title: record.title, startedAt: record.createdAt)
                rows.append(
                    NoteRow(id: .live(record.key), summary: summary, badge: nil, overlays: [record], isReadOnly: false))
            }
            var detached = try await overlays.detachedOverlays()
            let stored = Set(detached.map(\.docID))
            detached += detachedInMemory.values.filter { !stored.contains($0.docID) }.sorted { $0.docID < $1.docID }
            rows.append(contentsOf: Self.detachedRows(detached))
            rows.append(contentsOf: Self.offRows(try await overlays.keptOverlays(excludingPlugins: live)))
        } catch {
            logger.error(
                "overlay index unreadable while listing: \(String(describing: type(of: error)), privacy: .public)")
            available = false
        }
        return (rows, available)
    }

    /// One row per original recording, with every overlaid layer of it.
    private static func detachedRows(_ records: [OverlayRecord]) -> [NoteRow] {
        struct Origin: Hashable {
            var key: NoteKey
            var started: Int64
        }
        var groups: [Origin: [OverlayRecord]] = [:]
        for record in records {
            let started = record.startedAtMs ?? NoteTime.milliseconds(record.createdAt)
            groups[Origin(key: record.key, started: started), default: []].append(record)
        }
        return groups.compactMap { origin, group in
            guard let first = group.first else { return nil }
            let started = origin.started
            return NoteRow(
                id: .detached(origin.key, startedAtMs: started),
                summary: NoteSummary(
                    id: first.key, kind: first.kind, title: group.compactMap(\.title).first,
                    startedAt: NoteTime.date(milliseconds: started)),
                badge: .recordingRemoved, overlays: group.sorted { $0.layer < $1.layer }, isReadOnly: false)
        }
    }

    /// Kept overlays of a source that is off: read-only, never merged into a source row.
    private static func offRows(_ records: [OverlayRecord]) -> [NoteRow] {
        var groups: [NoteKey: [OverlayRecord]] = [:]
        for record in records { groups[record.key, default: []].append(record) }
        return groups.compactMap { key, group in
            guard let first = group.first else { return nil }
            let started = first.startedAtMs.map(NoteTime.date(milliseconds:)) ?? first.createdAt
            return NoteRow(
                id: .live(key),
                summary: NoteSummary(
                    id: key, kind: first.kind, title: group.compactMap(\.title).first, startedAt: started),
                badge: .sourceOff(first.sourcePluginID), overlays: group.sorted { $0.layer < $1.layer },
                isReadOnly: true)
        }
    }

    // MARK: Sweep

    /// The detach sweep's decision half: asks every OPEN source, in one batch per source, which of the keys
    /// that have an overlay still exist, and detaches the ones it omits. A source that is not active, was
    /// dropped, or throws detaches nothing; absence from a paged listing is never used. Returns the keys it
    /// detached.
    @discardableResult
    func sweep() async -> [NoteKey] {
        await ensureSources()
        undecidedOwners = []
        let keys: [NoteKey]
        do {
            keys = try await overlays.liveOverlayKeys()
        } catch {
            logger.error(
                "overlay index unreadable in the sweep: \(String(describing: type(of: error)), privacy: .public)")
            return []
        }
        var byPlugin: [PluginID: [NoteKey]] = [:]
        for key in keys { byPlugin[key.pluginID, default: []].append(key) }
        var detached: [NoteKey] = []
        for (plugin, pluginKeys) in byPlugin.sorted(by: { $0.key < $1.key }) {
            guard let source = sources.accepted[plugin] else {
                undecidedOwners.insert(plugin)
                continue
            }
            var existing = Set<NoteKey>()
            var answered = true
            for start in stride(from: 0, to: pluginKeys.count, by: 500) {
                let batch = Array(pluginKeys[start..<min(start + 500, pluginKeys.count)])
                let outcome = await SourceFanOut.call(budget: budget, clock: clock) { try await source.exists(batch) }
                guard case .value(let found) = outcome else {
                    answered = false
                    break
                }
                existing.formUnion(found)
            }
            guard answered else {
                undecidedOwners.insert(plugin)
                continue
            }
            var gone = pluginKeys.filter { !existing.contains($0) }
            // A removed note is not a recording that went away: its edits must not become a kept copy. Asked here,
            // after `exists`, so a note removed a moment ago is caught; the removal sweep deletes it.
            if !gone.isEmpty, let removals = source as? any NoteSourceRemovals {
                guard
                    let removed = await NoteRemovalSweep.removed(gone, of: removals, clock: clock, budget: budget)
                else {
                    undecidedOwners.insert(plugin)
                    continue
                }
                gone.removeAll(where: Set(removed).contains)
            }
            for key in gone {
                do {
                    try await detacher.detach(key, reason: .sourceGone)
                    detached.append(key)
                } catch {
                    logger.error("detach failed: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
        return detached
    }
}
