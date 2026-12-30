import Foundation
import LintelKit

/// One source's first page, read on a task of its own that outlives the list that asked: a later list joins it, so
/// another source's change never starts it over. There is never more than one per source.
struct SourceReading {
    let token: Int
    /// The source's change number when the read was asked for. A read of an older one is not used: whatever the
    /// source said, something may have been deleted.
    let number: Int
    let query: NormalizedQuery?
    let size: Int
    /// 0 has the library's budget; `n` has `LateSources.limits[n - 1]`.
    var level: Int
    var task: Task<Void, Never>?
    /// The answer, kept until a list takes it; one of a `keeping` list, until that list says it showed it.
    var fill: SourceFill?
    var waiters: [Int: AsyncStream<SourceFill>.Continuation] = [:]

    func answers(_ query: NormalizedQuery?, _ size: Int, _ number: Int) -> Bool {
        self.query == query && self.size == size && self.number == number
    }
}

/// What one source handed over for one list.
struct SourceFill: Sendable {
    var pluginID: PluginID
    var fetched: [NoteSummary] = []
    var next: NoteCursor?
    var exhausted = false
    var total: Int?
    var failure: UnavailableSource.Reason?
    /// The source is still being read: it was late and will be heard again.
    var isPending = false
    /// The limit the read needed, when the budget was not enough.
    var limit: Duration?
    /// The read this answer is of.
    var token = 0
}

extension NoteLibrary {
    /// The source's answer to this list, or a pending one when it has not come within the budget. A `patient` list
    /// (the one that reads by itself for a late source) waits for the whole read. With `keeping`, an answer stays
    /// until `took` says it was shown: a list that was replaced meanwhile loses nothing.
    func firstPage(
        _ source: any NoteSource, query: NormalizedQuery?, size: Int, number: Int, patient: Bool, keeping: Bool,
        serial: Int
    ) async -> SourceFill {
        let id = source.pluginID
        guard !isStopped, !keeping || serial == listSerial else { return pending(id, level: 0) }
        var within: Duration?
        if let reading = readings[id], reading.answers(query, size, number) {
            if let fill = reading.fill {
                if !keeping { readings[id] = nil }
                return fill
            }
            // Late before: this list starts the next read, with the next limit.
            if reading.task == nil { start(source, query: query, size: size, number: number, level: reading.level) }
            // Already known to be late: only a patient list waits for it again.
            guard patient || reading.level == 0 else { return pending(id, level: reading.level) }
        } else {
            // The same list goes on from the limit it had reached, so a source that keeps changing is not held to
            // the budget for good.
            let level = readings[id].map { $0.query == query ? $0.level : 0 } ?? 0
            stopReading(id)
            start(source, query: query, size: size, number: number, level: level)
            if level > 0, !patient { within = budget }
        }
        let level = readings[id]?.level ?? 0
        guard let fill = await outcome(of: id, within: within) else { return pending(id, level: level) }
        if !keeping, !fill.isPending, readings[id]?.token == fill.token { readings[id] = nil }
        return fill
    }

    /// A source changed: what it said before is let go now, not when the next list asks, and a read of it that runs
    /// is ended. Only the limit it had reached stays.
    func forgetStale(_ numbers: ChangeNumbers) {
        for (id, reading) in readings where reading.number < numbers.of(id) {
            stopReading(id)
            readings[id] = SourceReading(
                token: 0, number: reading.number, query: reading.query, size: reading.size, level: reading.level)
        }
    }

    /// The list showed these answers: what comes next is read anew.
    func took(_ answers: [PluginID: Int]) {
        for (id, token) in answers where readings[id]?.token == token && readings[id]?.fill != nil {
            readings[id] = nil
        }
    }

    /// The plugin is off: every read ends, and a list that is still on its way starts none.
    func stop() {
        isStopped = true
        cancelReadings()
    }

    func resume() { isStopped = false }

    /// Ends every read and forgets what it would have said (the plugin is off, the sources or the search changed).
    func cancelReadings() {
        for id in Array(readings.keys) { stopReading(id) }
    }

    /// Ends the reads of another search: nobody will ask for them.
    func cancelReadings(exceptFor query: NormalizedQuery?) {
        for (id, reading) in readings where reading.query != query { stopReading(id) }
    }

    /// How many sources are being read.
    var readingCount: Int { readings.values.count { $0.task != nil } }

    private func pending(_ id: PluginID, level: Int) -> SourceFill {
        SourceFill(pluginID: id, failure: .timedOut, isPending: true, limit: limit(ofLevel: level))
    }

    private func limit(ofLevel level: Int) -> Duration? {
        level == 0 ? nil : max(budget, LateSources.limits[level - 1])
    }

    private func stopReading(_ id: PluginID) {
        guard let reading = readings.removeValue(forKey: id) else { return }
        reading.task?.cancel()
        for waiter in reading.waiters.values { waiter.finish() }
    }

    private func start(_ source: any NoteSource, query: NormalizedQuery?, size: Int, number: Int, level: Int) {
        nextToken += 1
        let token = nextToken
        var reading = SourceReading(token: token, number: number, query: query, size: size, level: level)
        let limit = limit(ofLevel: level) ?? budget
        let clock = clock
        let logger = logger
        reading.task = Task { [weak self] in
            let fill = await Self.fetch(
                source, state: SourceProgress(), query: query, size: size, budget: limit, clock: clock, logger: logger)
            await self?.finish(source.pluginID, token, fill)
        }
        readings[source.pluginID] = reading
    }

    /// One read ended. A late one is read again with the next limit, by the next list that asks; the answer of any
    /// other is kept for a list.
    private func finish(_ id: PluginID, _ token: Int, _ read: SourceFill) {
        guard var reading = readings[id], reading.token == token else { return }
        let waiters = reading.waiters.values
        var fill = read
        fill.limit = limit(ofLevel: reading.level)
        fill.token = token
        reading.task = nil
        reading.waiters = [:]
        if fill.failure == .timedOut, reading.level < LateSources.limits.count {
            fill.isPending = true
            reading.level += 1
        } else {
            reading.fill = fill
        }
        readings[id] = reading
        for waiter in waiters { waiter.yield(fill) }
    }

    /// The outcome of the read that runs; `nil` when the caller was cancelled, the read was stopped, or `within`
    /// passed. The read itself goes on.
    private func outcome(of id: PluginID, within: Duration?) async -> SourceFill? {
        nextToken += 1
        let token = nextToken
        let (stream, continuation) = AsyncStream.makeStream(of: SourceFill.self, bufferingPolicy: .bufferingNewest(1))
        readings[id]?.waiters[token] = continuation
        defer { readings[id]?.waiters[token] = nil }
        let first: @Sendable () async -> SourceFill? = {
            for await fill in stream { return fill }
            return nil
        }
        guard let within else { return await first() }
        guard case .value(let fill) = await SourceFanOut.call(budget: within, clock: clock, first) else { return nil }
        return fill
    }
}
