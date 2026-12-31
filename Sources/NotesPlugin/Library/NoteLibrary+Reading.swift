import Foundation
import LintelKit

// Each source has its own state here (LIN-144), one for each list it is asked for (its search and page size): the
// last answer and the change number it was read under, or the call that runs, or that it was given up. A list is
// only put together from these states (`NoteLibrary.list`). Nothing one source does starts another one over, no
// source is waited for with another, and Start, the palette and the explorer's list read side by side without
// ending each other's reads.
//
// The explorer has one wish at a time (`begin`): the list of one search and one collection, under a number that only
// grows. Only a newer wish ends the reads of the one before, once, and a number that is not the newest starts and
// ends nothing. The list of a wish is first put together when every source has answered, or one budget after the wish
// was asked for (`ready`), whatever the sources do meanwhile.
//
// A read of a source has `callLevels` calls. The first one is not ended at the library's budget: its answer is
// listed when it comes, and it ends `LateSources.limits[0]` after the budget. The later ones have the longer limits.
// After the last one the source is given up until it changes or a list is asked for anew.

/// What a first page asks every source for.
struct ListRequest: Hashable, Sendable {
    var query: NormalizedQuery?
    var size: Int
}

/// One source's part of one such list.
struct ReadingKey: Hashable, Sendable {
    var source: PluginID
    var list: ListRequest
}

/// What one source last said to the first page of a list, or the call that runs.
struct SourceReading {
    var token: Int
    /// The source's change number when the read was asked for. A read of an older one is not used: whatever the
    /// source said, something may have been deleted.
    var number: Int
    /// Which of the calls this is.
    var level: Int
    var source: any NoteSource
    var task: Task<Void, Never>?
    /// What the source said under `number`: what was read, that it threw, or that it was given up.
    var fill: SourceFill?
}

/// The budget of a source that has not answered, counted from the first change it has not answered: a change that
/// comes meanwhile does not start it again, so what the source said before leaves the screen on time.
struct SourceHold {
    var token: Int
    var timer: Task<Void, Never>
    var isOverdue = false
}

/// What one source handed over for one list.
struct SourceFill: Sendable {
    var pluginID: PluginID
    var fetched: [NoteSummary] = []
    var next: NoteCursor?
    var exhausted = false
    var total: Int?
    /// Hits of a search that matched only text the user has replaced.
    var removed = 0
    var failure: UnavailableSource.Reason?
    /// The source is still being read: it will be heard again.
    var isPending = false
    /// Pending and still within its budget: what the list shows of it stays.
    var isHeld = false
    /// The limit the read needed, when the budget was not enough.
    var limit: Duration?
}

extension NoteLibrary {
    static var callLevels: Int { LateSources.limits.count }

    /// Starts the reads this list needs and are not there: of a source that was never asked for it, or that changed
    /// since it was. A read that runs and an answer that is current stay as they are.
    func ensureReadings(
        _ set: NoteSourceSet, ids: [PluginID], query: NormalizedQuery?, size: Int, numbers: ChangeNumbers
    ) {
        guard !isStopped else { return }
        let list = ListRequest(query: query, size: size)
        for id in ids {
            guard let source = set.accepted[id] else { continue }
            let key = ReadingKey(source: id, list: list)
            let number = numbers.of(id)
            let known = listReadings[key]
            if let known, known.number >= number, known.task != nil || known.fill != nil { continue }
            known?.task?.cancel()
            nextToken += 1
            listReadings[key] = SourceReading(
                token: nextToken, number: number, level: known?.level ?? 0, source: source)
            if listHolds[key] == nil { startHold(key) }
            call(key)
        }
    }

    // MARK: The wish

    /// The wish numbered `wish` replaces the one before: what that one read and this one does not is ended (the reads
    /// of other lists go on), what was answered is read anew, and the budget of its first list begins. A number that is not newer does nothing.
    func begin(
        wish: Int, matching query: NormalizedQuery?, limit: Int, collection: NoteCollection?, numbers: ChangeNumbers
    ) async {
        guard wish > wishSerial, !isStopped else { return }
        wishSerial = wish
        isWishDue = false
        wishTimer?.cancel()
        let clock = clock
        let budget = budget
        wishTimer = Self.timer(clock, budget) { [weak self] in await self?.due(wish) }
        let list = ListRequest(query: query, size: max(1, limit))
        if let wished, wished != list { end(wished) }
        wished = list
        forgetAnswers()
        // Whoever waits for an older wish leaves now.
        stateChanged()
        await ensureSources()
        ensure(wish: wish, matching: query, limit: limit, collection: collection, numbers: numbers)
    }

    /// Starts what the newest wish needs and is not there, for instance after a source changed.
    func ensure(
        wish: Int, matching query: NormalizedQuery?, limit: Int, collection: NoteCollection?, numbers: ChangeNumbers
    ) {
        guard wish == wishSerial else { return }
        ensureReadings(
            sources, ids: included(in: collection), query: query, size: max(1, limit), numbers: numbers)
    }

    /// Returns when the list of this wish can first be put together: every source has answered or is past its own
    /// budget, or the wish's budget has passed. `false` when a newer wish replaced this one, or the plugin is off.
    /// It only waits: nothing is started or ended here.
    func ready(wish: Int, collection: NoteCollection?) async -> Bool {
        guard let wished else { return false }
        while wish == wishSerial, !isStopped, !isWishDue,
            !included(in: collection).allSatisfy({ isSettled(ReadingKey(source: $0, list: wished)) }),
            !Task.isCancelled
        {
            await nextUpdate(after: version)
        }
        return wish == wishSerial && !isStopped
    }

    /// The list of this wish is on screen: its budget has nothing left to end.
    func shown(wish: Int) {
        guard wish == wishSerial else { return }
        wishTimer?.cancel()
        wishTimer = nil
    }

    private func due(_ wish: Int) {
        guard wish == wishSerial else { return }
        isWishDue = true
        stateChanged()
    }

    private func isSettled(_ key: ReadingKey) -> Bool {
        guard let reading = listReadings[key] else { return false }
        return reading.fill != nil || listHolds[key]?.isOverdue == true
    }

    /// A first page asked for outside a wish: returns when every one of these sources has answered or is past its
    /// budget. A read that a change ended is asked again; no read of another list is ended or started over.
    func settle(
        matching query: NormalizedQuery?, limit: Int, collection: NoteCollection?, numbers: ChangeNumbers
    ) async {
        await ensureSources()
        let ids = included(in: collection)
        let list = ListRequest(query: query, size: max(1, limit))
        ensureReadings(sources, ids: ids, query: query, size: list.size, numbers: numbers)
        while !Task.isCancelled {
            // A read or an answer that was let go of is asked for again; nothing that runs is ended for it.
            let missing = ids.filter { listReadings[ReadingKey(source: $0, list: list)] == nil }
            ensureReadings(sources, ids: missing, query: query, size: list.size, numbers: numbers)
            var isAwaited = false
            for id in ids {
                let key = ReadingKey(source: id, list: list)
                guard let reading = listReadings[key], reading.fill == nil else { continue }
                if reading.task == nil { call(key) }
                if listHolds[key]?.isOverdue != true { isAwaited = true }
            }
            if !isAwaited { return }
            await nextUpdate(after: version)
        }
    }

    /// What each source has to say now. Nothing is waited for.
    func fills(_ ids: [PluginID], of list: ListRequest) -> [SourceFill] {
        ids.compactMap { id -> SourceFill? in
            guard sources.accepted[id] != nil else { return nil }
            let key = ReadingKey(source: id, list: list)
            if let fill = listReadings[key]?.fill { return fill }
            let level = listReadings[key]?.level ?? 0
            let isOverdue = listHolds[key]?.isOverdue ?? true
            return SourceFill(
                pluginID: id, failure: .timedOut, isPending: true, isHeld: !isOverdue,
                limit: level == 0 ? nil : LateSources.limits[level])
        }
    }

    /// The next list reads anew what was already answered. A read that runs goes on.
    func forgetAnswers() {
        for (key, reading) in listReadings where reading.fill != nil { listReadings[key] = nil }
    }

    /// A list of another search was asked for outside a wish: what other searches were answered is not kept. Their
    /// reads that run go on.
    func forgetAnswers(ofSearchesOtherThan query: NormalizedQuery?) {
        for (key, reading) in listReadings where key.list.query != query && reading.fill != nil {
            listReadings[key] = nil
        }
    }

    /// `forgetAnswers` for one list, which its reader took: the answers of other lists stay.
    func forgetAnswers(of list: ListRequest) {
        for (key, reading) in listReadings where key.list == list && reading.fill != nil { listReadings[key] = nil }
    }

    /// A source changed: what it said before is let go now, not when the next list asks, and a call that runs is
    /// ended. Which call it had reached and its budget stay.
    func forgetStale(_ numbers: ChangeNumbers) {
        for (key, reading) in listReadings where reading.number < numbers.of(key.source) { invalidate(key) }
    }

    /// `forgetStale` for one source that said it changed.
    func invalidate(_ id: PluginID) {
        for key in Array(listReadings.keys) where key.source == id { invalidate(key) }
    }

    private func invalidate(_ key: ReadingKey) {
        guard var reading = listReadings[key] else { return }
        reading.task?.cancel()
        reading.task = nil
        reading.fill = nil
        nextToken += 1
        reading.token = nextToken
        listReadings[key] = reading
        // The budget counts from the change, also when the source is asked again a moment later.
        if listHolds[key] == nil { startHold(key) }
        // Nobody is left waiting on a state that has no call.
        stateChanged()
    }

    /// The plugin is off: every read ends, and a list that is still on its way starts none.
    func stop() {
        isStopped = true
        wishTimer?.cancel()
        cancelReadings()
    }

    func resume() { isStopped = false }

    /// Ends every read and forgets what it would have said (the plugin is off or the sources changed).
    func cancelReadings() {
        for key in Array(listReadings.keys) { stopReading(key) }
        for key in Array(listHolds.keys) { endHold(key) }
        stateChanged()
    }

    /// Each source's state for the list asked of it last, and its budget: how tests look at one source.
    var readings: [PluginID: SourceReading] {
        Dictionary(listReadings.map { ($0.key.source, $0.value) }) { $0.token > $1.token ? $0 : $1 }
    }

    var holds: [PluginID: SourceHold] {
        Dictionary(listHolds.map { ($0.key.source, $0.value) }) { $0.token > $1.token ? $0 : $1 }
    }

    /// How many reads run.
    var readingCount: Int { listReadings.values.count { $0.task != nil } }

    /// Ends the reads of one list, which its wish left. Whoever else still asks for it starts them again.
    private func end(_ list: ListRequest) {
        for key in Array(listReadings.keys) where key.list == list {
            stopReading(key)
            endHold(key)
        }
    }

    // MARK: Waiting for a change of state

    /// Returns when the state of a source changed after `seen` (`version`), or the caller was cancelled.
    func nextUpdate(after seen: Int) async {
        while version <= seen, !Task.isCancelled {
            nextToken += 1
            let token = nextToken
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            updateWaiters[token] = continuation
            for await _ in stream { break }
            updateWaiters[token] = nil
        }
    }

    private func stateChanged() {
        version += 1
        for waiter in updateWaiters.values { waiter.yield() }
    }

    // MARK: One source

    private func stopReading(_ key: ReadingKey) {
        listReadings.removeValue(forKey: key)?.task?.cancel()
    }

    private func startHold(_ key: ReadingKey) {
        nextToken += 1
        let token = nextToken
        let clock = clock
        let budget = budget
        let timer = Self.timer(clock, budget) { [weak self] in await self?.overdue(key, token) }
        listHolds[key] = SourceHold(token: token, timer: timer)
    }

    /// Returns `duration` after the call of this function, however late it is called.
    static func end<C: Clock>(_ clock: C, _ duration: Duration) -> @Sendable () async throws -> Void
    where C.Duration == Duration {
        let deadline = clock.now.advanced(by: duration)
        return { try await clock.sleep(until: deadline, tolerance: nil) }
    }

    /// Fires `duration` after the call of this function, however late its task starts.
    static func timer<C: Clock>(
        _ clock: C, _ duration: Duration, _ fire: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> where C.Duration == Duration {
        let deadline = clock.now.advanced(by: duration)
        return Task {
            do { try await clock.sleep(until: deadline, tolerance: nil) } catch { return }
            await fire()
        }
    }

    private func overdue(_ key: ReadingKey, _ token: Int) {
        guard listHolds[key]?.token == token else { return }
        listHolds[key]?.isOverdue = true
        stateChanged()
    }

    private func endHold(_ key: ReadingKey) {
        listHolds.removeValue(forKey: key)?.timer.cancel()
    }

    private func call(_ key: ReadingKey) {
        guard var reading = listReadings[key] else { return }
        let token = reading.token
        let source = reading.source
        let query = key.list.query
        let size = key.list.size
        let level = reading.level
        let clock = clock
        let logger = logger
        let budget = budget
        let timer = listHolds[key]?.timer
        let limit = LateSources.limits[level]
        let included = sources.order
        reading.task = Task { [weak self] in
            // One limit for the call, however many pages it takes: the first one's begins when the budget has
            // passed, a later one's at once.
            let end = Task {
                if level == 0 { await timer?.value }
                try Task.checkCancellation()
                try await clock.sleep(for: limit)
            }
            let deadline: @Sendable () async throws -> Void = {
                try await end.value
                try Task.checkCancellation()
            }
            // A search reads what Notes knows about it too, so a corrected layer is found by what it says now.
            var search: NoteSearch?
            if let query { search = await self?.readSearch(query, included: included) }
            let fill = await Self.fetch(
                source, state: SourceProgress(), query: query, search: search, size: size, budget: budget,
                deadline: deadline, clock: clock, logger: logger)
            end.cancel()
            await self?.finish(key, token, fill)
        }
        listReadings[key] = reading
    }

    /// One call ended. A late one is followed by the next, with a longer limit; anything else is the answer.
    private func finish(_ key: ReadingKey, _ token: Int, _ read: SourceFill) {
        guard var reading = listReadings[key], reading.token == token else { return }
        reading.task = nil
        if read.failure == .timedOut, reading.level + 1 < Self.callLevels {
            reading.level += 1
            listReadings[key] = reading
            call(key)
        } else {
            var answer = read
            let isOverdue = listHolds[key]?.isOverdue == true
            answer.limit = reading.level == 0 && !isOverdue ? nil : LateSources.limits[reading.level]
            reading.fill = answer
            listReadings[key] = reading
            endHold(key)
        }
        stateChanged()
    }
}
