import Foundation
import LintelKit

// Each source has its own state here (LIN-144): the last answer and the change number it was read under, or the
// call that runs, or that it was given up. A list is only put together from these states (`NoteLibrary.list`).
// Nothing one source does starts another one over, and no source is waited for with another.
//
// The explorer has one wish at a time (`begin`): the list of one search and one collection, under a number that only
// grows. Only a newer wish ends the reads of the one before, once, and a number that is not the newest starts and
// ends nothing. The list of a wish is first put together when every source has answered, or one budget after the wish
// was asked for (`ready`), whatever the sources do meanwhile.
//
// A read of a source has `callLevels` calls. The first one is not ended at the library's budget: its answer is
// listed when it comes, and it ends `LateSources.limits[0]` after the budget. The later ones have the longer limits.
// After the last one the source is given up until it changes or a list is asked for anew.

/// What one source last said to the first page of a list, or the call that runs.
struct SourceReading {
    var token: Int
    /// The source's change number when the read was asked for. A read of an older one is not used: whatever the
    /// source said, something may have been deleted.
    var number: Int
    var query: NormalizedQuery?
    var size: Int
    /// Which of the calls this is.
    var level: Int
    var source: any NoteSource
    var task: Task<Void, Never>?
    /// What the source said under `number`: what was read, that it threw, or that it was given up.
    var fill: SourceFill?

    func isOf(_ query: NormalizedQuery?, _ size: Int, _ number: Int) -> Bool {
        self.query == query && self.size == size && self.number >= number
    }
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
        for id in ids {
            guard let source = set.accepted[id] else { continue }
            let number = numbers.of(id)
            let known = readings[id]
            if let known, known.isOf(query, size, number), known.task != nil || known.fill != nil { continue }
            known?.task?.cancel()
            // Another search is another read, with its own budget and its own limits.
            if let known, known.query != query { endHold(id) }
            let level = known.map { $0.query == query ? $0.level : 0 } ?? 0
            nextToken += 1
            readings[id] = SourceReading(
                token: nextToken, number: number, query: query, size: size, level: level, source: source)
            if holds[id] == nil { startHold(id) }
            call(id)
        }
    }

    // MARK: The wish

    /// The wish numbered `wish` replaces the one before: what that one read and this one does not is ended, what was
    /// answered is read anew, and the budget of its first list begins. A number that is not newer does nothing.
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
        cancelReadings(exceptFor: query)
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
        while wish == wishSerial, !isStopped, !isWishDue, !included(in: collection).allSatisfy({ isSettled($0) }),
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

    private func isSettled(_ id: PluginID) -> Bool {
        guard let reading = readings[id] else { return false }
        return reading.fill != nil || holds[id]?.isOverdue == true
    }

    /// A first page asked for outside a wish: returns when every one of these sources has answered or is past its
    /// budget. A read that a change ended is asked again; no read of another list is ended or started over here.
    func settle(
        matching query: NormalizedQuery?, limit: Int, collection: NoteCollection?, numbers: ChangeNumbers
    ) async {
        await ensureSources()
        cancelReadings(exceptFor: query)
        let ids = included(in: collection)
        ensureReadings(sources, ids: ids, query: query, size: max(1, limit), numbers: numbers)
        while !Task.isCancelled {
            // An answer that another list let go of is asked for again; nothing that runs is ended for it.
            let missing = ids.filter { readings[$0] == nil }
            ensureReadings(sources, ids: missing, query: query, size: max(1, limit), numbers: numbers)
            var isAwaited = false
            for id in ids {
                guard let reading = readings[id], reading.query == query, reading.fill == nil else { continue }
                if reading.task == nil { call(id) }
                if holds[id]?.isOverdue != true { isAwaited = true }
            }
            if !isAwaited { return }
            await nextUpdate(after: version)
        }
    }

    /// What each source has to say now. Nothing is waited for.
    func fills(_ ids: [PluginID]) -> [SourceFill] {
        ids.compactMap { id -> SourceFill? in
            guard sources.accepted[id] != nil else { return nil }
            if let fill = readings[id]?.fill { return fill }
            let level = readings[id]?.level ?? 0
            let isOverdue = holds[id]?.isOverdue ?? true
            return SourceFill(
                pluginID: id, failure: .timedOut, isPending: true, isHeld: !isOverdue,
                limit: level == 0 ? nil : LateSources.limits[level])
        }
    }

    /// The next list reads anew what was already answered. A read that runs goes on.
    func forgetAnswers() {
        for (id, reading) in readings where reading.fill != nil { readings[id] = nil }
    }

    /// A source changed: what it said before is let go now, not when the next list asks, and a call that runs is
    /// ended. Which call it had reached and its budget stay.
    func forgetStale(_ numbers: ChangeNumbers) {
        for (id, reading) in readings where reading.number < numbers.of(id) { invalidate(id) }
    }

    /// `forgetStale` for one source that said it changed.
    func invalidate(_ id: PluginID) {
        guard var reading = readings[id] else { return }
        reading.task?.cancel()
        reading.task = nil
        reading.fill = nil
        nextToken += 1
        reading.token = nextToken
        readings[id] = reading
        // The budget counts from the change, also when the source is asked again a moment later.
        if holds[id] == nil { startHold(id) }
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
        for id in Array(readings.keys) { stopReading(id) }
        for id in Array(holds.keys) { endHold(id) }
        stateChanged()
    }

    /// How many sources are being read.
    var readingCount: Int { readings.values.count { $0.task != nil } }

    /// Ends the reads of another search: nobody will ask for them.
    func cancelReadings(exceptFor query: NormalizedQuery?) {
        var ended = false
        for (id, reading) in readings where reading.query != query {
            stopReading(id)
            endHold(id)
            ended = true
        }
        if ended { stateChanged() }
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

    private func stopReading(_ id: PluginID) {
        readings.removeValue(forKey: id)?.task?.cancel()
    }

    private func startHold(_ id: PluginID) {
        nextToken += 1
        let token = nextToken
        let clock = clock
        let budget = budget
        let timer = Self.timer(clock, budget) { [weak self] in await self?.overdue(id, token) }
        holds[id] = SourceHold(token: token, timer: timer)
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

    private func overdue(_ id: PluginID, _ token: Int) {
        guard holds[id]?.token == token else { return }
        holds[id]?.isOverdue = true
        stateChanged()
    }

    private func endHold(_ id: PluginID) {
        holds.removeValue(forKey: id)?.timer.cancel()
    }

    private func call(_ id: PluginID) {
        guard var reading = readings[id] else { return }
        let token = reading.token
        let source = reading.source
        let query = reading.query
        let size = reading.size
        let level = reading.level
        let clock = clock
        let logger = logger
        let timer = holds[id]?.timer
        let limit = LateSources.limits[level]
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
            let fill = await Self.fetch(
                source, state: SourceProgress(), query: query, size: size, deadline: deadline, clock: clock,
                logger: logger)
            end.cancel()
            await self?.finish(id, token, fill)
        }
        readings[id] = reading
    }

    /// One call ended. A late one is followed by the next, with a longer limit; anything else is the answer.
    private func finish(_ id: PluginID, _ token: Int, _ read: SourceFill) {
        guard var reading = readings[id], reading.token == token else { return }
        reading.task = nil
        if read.failure == .timedOut, reading.level + 1 < Self.callLevels {
            reading.level += 1
            readings[id] = reading
            call(id)
        } else {
            var answer = read
            let isOverdue = holds[id]?.isOverdue == true
            answer.limit = reading.level == 0 && !isOverdue ? nil : LateSources.limits[reading.level]
            reading.fill = answer
            readings[id] = reading
            endHold(id)
        }
        stateChanged()
    }
}
