import Foundation
import LintelKit

/// A source that did not answer within its budget has not said that its notes are gone: the list keeps the rows it
/// shows of that source while the library reads it on (LIN-144, `NoteLibrary+Reading`).
struct LateSources {
    /// The limits of the reads that follow one in which a source was late. After the last one nothing asks again
    /// until a source says that something changed, or another list is asked for.
    static let limits: [Duration] = [.milliseconds(600), .seconds(2), .seconds(5)]

    /// A source is still being read, so an empty list is no answer yet.
    private(set) var isAwaited = false
    /// The sources still within their budget: what is shown of them stays.
    private(set) var held: Set<PluginID> = []
    /// The longer limit a source of the list last shown needed; `nil` for the budget alone.
    private(set) var limit: Duration?
    /// The wait for a source that is read on.
    var reading: Task<Void, Never>?
    /// What the rows on screen answer.
    private var query: NormalizedQuery?
    private var collection: NoteCollection?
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

    /// Whether the rows on screen are of this list.
    func shows(_ query: NormalizedQuery?, _ collection: NoteCollection) -> Bool {
        self.query == query && self.collection == collection
    }

    /// A read begins: it ends the wait of the one before. Another list, or one asked for again after it was given
    /// up, has its own half second.
    mutating func start(_ query: NormalizedQuery?, _ collection: NoteCollection) {
        reading?.cancel()
        reading = nil
        if !isAwaited || query != self.query || collection != self.collection { hush() }
    }

    mutating func hush() {
        saying?.cancel()
        saying = nil
        isSlow = false
    }

    #if DEBUG
    /// The design gallery draws the waiting state of a source that will not be read again.
    mutating func awaitForGallery() { (isAwaited, isSlow) = (true, true) }
    #endif

    /// What the list shows: what was listed, and of a source that did not answer the rows the screen already showed
    /// for the same list. A source that is off is not asked, so its rows go.
    mutating func show(
        _ listing: NoteListing, over shown: (rows: [NoteRow], total: Int), query: NormalizedQuery?,
        collection: NoteCollection
    ) -> (rows: [NoteRow], total: Int) {
        let sameList = query == self.query && collection == self.collection
        self.query = query
        self.collection = collection
        limit = listing.limit
        held = listing.held
        isAwaited = !listing.pending.isEmpty
        if !isAwaited { hush() }

        let silent = Set(listing.unavailable.map(\.pluginID))
        if silent.isEmpty {
            said = []
            return (listing.rows, listing.total)
        }
        let before = sameList ? shown.rows : []
        let kept = before.filter { row in
            guard case .live(let key) = row.id else { return false }
            return silent.contains(key.pluginID)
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
        return (rows, max(rows.count, shown.total))
    }
}
