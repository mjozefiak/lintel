import Foundation
import LintelKit

/// A source that gave no answer for a listing. It is "unknown", never "gone": its notes are not shown for now
/// and nothing about it is detached.
struct UnavailableSource: Sendable, Equatable {
    enum Reason: Sendable, Equatable {
        case timedOut
        case failed
    }

    var pluginID: PluginID
    var reason: Reason
}

/// What a source has handed over and not yet been shown: the library merges several newest-first streams, so a
/// page can stop in the middle of one source's page.
struct SourceProgress: Sendable {
    struct Item: Sendable {
        var summary: NoteSummary
        var overlays: [OverlayRecord]
    }

    var next: NoteCursor?
    var exhausted = false
    var total = 0
    /// How many of the source's search hits were left out (they matched only replaced text).
    var removed = 0
    var buffer: [Item] = []
}

/// The position after a page. Opaque to callers; valid only while the set of sources is the one it was made
/// for (a changed set starts the listing over, see `NoteListing.restarted`).
struct NoteListCursor: Sendable {
    var generation: Int
    var boundary: NoteSortPosition?
    var sources: [PluginID: SourceProgress]
    /// What the first page of a search read from `notes.sqlite`; `nil` while browsing.
    var search: NoteSearch?
}

struct NoteListing: Sendable {
    var rows: [NoteRow]
    /// `nil` when nothing more can be listed.
    var next: NoteListCursor?
    /// Rows known across the sources and Notes' own rows.
    var total: Int
    var unavailable: [UnavailableSource]
    /// `false` when `notes.sqlite` could not be read: sources are listed without overlays.
    var overlaysAvailable: Bool
    /// The set of sources changed since the cursor was made, so this page is the first one again.
    var restarted: Bool
    /// Sources that have not answered and are still being read.
    var pending: Set<PluginID> = []
    /// The longest limit a source of this listing needed; `nil` when the budget was enough for all.
    var limit: Duration?
    /// Sources still within their budget since they changed or were first asked: what is shown of them stays.
    var held: Set<PluginID> = []
    /// The library's state the first page was put together from (`NoteLibrary.nextUpdate`).
    var version = 0
}

extension NoteListing {
    /// Takes out what was read from sources that changed since they were asked: they are asked again.
    mutating func drop(_ changed: Set<PluginID>) {
        let gone = rows.filter { changed.contains($0.id.key.pluginID) }.count
        rows.removeAll { changed.contains($0.id.key.pluginID) }
        total -= gone
        unavailable.removeAll { changed.contains($0.pluginID) }
        unavailable += changed.sorted().map { UnavailableSource(pluginID: $0, reason: .timedOut) }
        pending.formUnion(changed)
        held.subtract(changed)
        next = nil
    }
}
