import Foundation
import LintelKit

/// A source that did not answer within its budget has not said that its notes are gone: the list keeps the rows it
/// shows of that source and reads itself again with a longer limit, a few times (LIN-144).
struct LateSources {
    /// The limits of the reads that follow one in which a source was late. After the last one nothing asks again
    /// until a source says that something changed, or another list is asked for.
    static let limits: [Duration] = [.milliseconds(600), .seconds(2), .seconds(5)]

    /// Another read of this list is coming, so an empty one is no answer yet.
    private(set) var isAwaited = false
    /// The longer limit of the read last shown; `nil` for the budget alone.
    private(set) var limit: Duration?
    /// The read that waits or runs by itself.
    var reading: Task<Void, Never>?
    /// The number of the coming read; the first read of a list is 0.
    private var coming = 0
    /// What the rows on screen answer.
    private var query: NormalizedQuery?
    private var collection: NoteCollection?
    /// Deleted here: a source that is late cannot take them off the list itself.
    private var deleted: Set<NoteItemID> = []
    /// What VoiceOver was told since every source last answered.
    var said: Set<String> = []
    /// "Still loading…" waits until the wait is about half a second old; the first read took the budget already.
    static let quiet: Duration = .milliseconds(350)
    /// The wait is long enough to be said.
    var isSlow = false
    var saying: Task<Void, Never>?

    /// The limit of a next page: at least the one the list was answered with. Nothing on screen waits on a page, so
    /// it has no reason to be as short as the budget.
    var pageLimit: Duration { max(limit ?? .zero, Self.limits[1]) }

    static func limit(ofRead number: Int) -> Duration? {
        number == 0 ? nil : limits[min(number, limits.count) - 1]
    }

    /// The number of a read somebody asks for. It ends the one that runs by itself; for the same list it goes on
    /// from there, so a source that keeps saying "changed" does not start a slow one over.
    mutating func start(_ query: NormalizedQuery?, _ collection: NoteCollection) -> Int {
        reading?.cancel()
        reading = nil
        let number = isAwaited && query == self.query && collection == self.collection ? coming : 0
        // Another list, or one asked for again after it was given up, has its own half second.
        if number == 0 { hush() }
        return number
    }

    mutating func hush() {
        saying?.cancel()
        saying = nil
        isSlow = false
    }

    mutating func forget(_ id: NoteItemID) { deleted.insert(id) }

    /// What the list shows after read `number`: what was listed, and of a source that did not answer the rows the
    /// screen already showed for the same list. A source that is off is not asked, so its rows go.
    mutating func show(
        _ listing: NoteListing, over shown: (rows: [NoteRow], total: Int), query: NormalizedQuery?,
        collection: NoteCollection, number: Int
    ) -> (rows: [NoteRow], total: Int) {
        let sameList = query == self.query && collection == self.collection
        self.query = query
        self.collection = collection
        limit = Self.limit(ofRead: number)
        // Only a late source is asked again: one that threw is left until it says something changed.
        isAwaited = number < Self.limits.count && listing.unavailable.contains { $0.reason == .timedOut }
        coming = isAwaited ? number + 1 : 0
        if !isAwaited { hush() }

        let silent = Set(listing.unavailable.map(\.pluginID))
        if silent.isEmpty {
            deleted = []
            said = []
            return (listing.rows, listing.total)
        }
        let before = sameList ? shown.rows : []
        let kept = before.filter { row in
            guard case .live(let key) = row.id else { return false }
            return silent.contains(key.pluginID) && !deleted.contains(row.id)
        }
        let keptIDs = Set(kept.map(\.id))
        let listed = listing.rows.filter { row in
            if keptIDs.contains(row.id) { return false }
            // A kept copy says its source is turned off, which is not so while the source is only late.
            if isAwaited, case .sourceOff? = row.badge { return !silent.contains(row.id.key.pluginID) }
            return true
        }
        guard !kept.isEmpty else { return (listed, listing.total) }
        let rows = (listed + kept).sorted { NoteSortPosition($0).isBefore(NoteSortPosition($1)) }
        // The number known before stays: the late source's own count is not part of this listing's.
        let gone = before.filter { deleted.contains($0.id) }.count
        return (rows, max(rows.count, shown.total - gone))
    }
}
