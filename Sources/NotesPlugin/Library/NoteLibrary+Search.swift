import Foundation
import LintelKit

/// What Notes itself knows about one search: made for its first page and carried by the cursor.
///
/// A source searches its own text. Where the user corrected a layer, only `note_fts` decides about that layer
/// (`NotesSearchMerge`), so a note is found by what it says now. A recorded note's title is its owner's and not
/// in `note_fts`, so a query may take some words from the title and the rest from one layer of the note.
struct NoteSearch: Sendable {
    /// A document of a recorded note that matched, with the words it lacks: they have to be in the note's title.
    struct Hit: Sendable {
        var hit: NoteSearchHit
        var missing: [String]
    }

    /// A recorded note with live overlays. `layers` are the corrected source layers (My notes is none of them).
    struct Overlaid: Sendable {
        var layers: Set<String> = []
        var startedAtMs: Int64?
    }

    /// More words than this are a pasted text, not a query that spreads over a title and a layer.
    static let maxSpreadWords = 20

    var words: [String] = []
    /// Every document that holds all the words, by `docID` (manual notes and kept copies are matched by these).
    var documents: [Int64: NoteSearchHit] = [:]
    var hits: [NoteKey: [Hit]] = [:]
    var overlaid: [NoteKey: Overlaid] = [:]
    /// The matching rows no source lists: manual notes, kept copies, and notes found only in Notes' text.
    var rows: [NoteRow] = []
    /// `false` when `notes.sqlite` could not be read; the sources' hits are then listed as they are.
    var available = true

    /// The words of `text`, folded the way `note_fts` compares them.
    static func words(of text: String) -> [String] {
        let folded = NotesFullTextFolding.fold(text.precomposedStringWithCanonicalMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Whether every one of `wanted` starts a word of `texts`.
    static func covers(_ wanted: [String], in texts: [String?]) -> Bool {
        let present = texts.compactMap(\.self).flatMap(words(of:))
        return wanted.allSatisfy { word in present.contains { $0.hasPrefix(word) } }
    }

    /// The overlay facts that apply to this summary: none when they were written against another recording.
    func overlay(of summary: NoteSummary) -> Overlaid? {
        guard let note = overlaid[summary.id] else { return nil }
        let started = NoteTime.milliseconds(summary.startedAt)
        return note.startedAtMs.map { $0 == started } ?? true ? note : nil
    }

    /// The documents that make this note a result on their own.
    func found(for summary: NoteSummary) -> [NoteSearchHit] {
        guard overlay(of: summary) != nil else { return [] }
        return (hits[summary.id] ?? []).filter { Self.covers($0.missing, in: [summary.title]) }.map(\.hit)
    }

    /// A source's hit with Notes' matches added and the ones on corrected layers taken away; `nil` when nothing
    /// is left of it.
    func merged(_ summary: NoteSummary) -> NoteSummary? {
        guard let note = overlay(of: summary) else { return summary }
        let merged = NotesSearchMerge.merge(
            sourceHits: [summary], liveOverlayLayers: [summary.id: note.layers], ftsHits: found(for: summary))
        guard let result = merged.first else { return nil }
        var summary = summary
        summary.matches = result.matches
        summary.titleMatched = result.titleMatched
        return summary
    }
}

extension NoteLibrary {
    /// Reads what `notes.sqlite` says about a query, for the notes of the `included` sources.
    func readSearch(_ query: NormalizedQuery, included: [PluginID]) async -> NoteSearch {
        var search = NoteSearch()
        search.words = NoteSearch.words(of: query.raw)
        do {
            let full = try await overlays.search(query.raw)
            search.documents = Dictionary(full.map { ($0.docID, $0) }) { first, _ in first }
            let keys = try await overlays.liveOverlayKeys().filter { included.contains($0.pluginID) }
            for record in try await overlays.overlays(for: keys) {
                var note = search.overlaid[record.key] ?? NoteSearch.Overlaid()
                if record.layer != NotesStore.mineLayer { note.layers.insert(record.layer) }
                note.startedAtMs = record.startedAtMs ?? note.startedAtMs
                search.overlaid[record.key] = note
            }
            for hit in full where !hit.isDetached && search.overlaid[hit.key] != nil {
                search.hits[hit.key, default: []].append(NoteSearch.Hit(hit: hit, missing: []))
            }
            // Documents with only some of the words: the recorded title may hold the others.
            let typed = NotesStore.matchWords(query.raw) ?? []
            if typed.count > 1, typed.count <= NoteSearch.maxSpreadWords {
                var partial: [Int64: (hit: NoteSearchHit, has: Set<String>)] = [:]
                for word in typed {
                    for hit in try await overlays.search(word)
                    where !hit.isDetached && search.documents[hit.docID] == nil && search.overlaid[hit.key] != nil {
                        partial[hit.docID, default: (hit, [])].has.formUnion(NoteSearch.words(of: word))
                    }
                }
                for (_, document) in partial.sorted(by: { $0.key < $1.key }) {
                    let missing = search.words.filter { !document.has.contains($0) }
                    search.hits[document.hit.key, default: []].append(
                        NoteSearch.Hit(hit: document.hit, missing: missing))
                }
            }
        } catch {
            logger.error(
                "overlay index unreadable while searching: \(String(describing: type(of: error)), privacy: .public)")
            return NoteSearch(words: search.words, available: false)
        }
        return search
    }

    /// The rows no source lists, read after the sources answered (a stale overlay is detached by then).
    ///
    /// - A recorded note whose source did not return it but whose Notes text matches: its summary comes from
    ///   `content(for:)`. A trashed or gone one is left out; a source that does not answer is unavailable.
    /// - Manual notes, kept copies and detached notes with a matching document.
    func searchRows(
        _ search: NoteSearch, included: [PluginID], listed: Set<NoteKey>, live: Set<PluginID>,
        collection: NoteCollection?
    ) async -> (rows: [NoteRow], unavailable: [UnavailableSource], overlaysAvailable: Bool) {
        var rows: [NoteRow] = []
        var unavailable: [PluginID: UnavailableSource.Reason] = [:]
        var overlaysAvailable = search.available
        let candidates = search.hits.keys.filter { live.contains($0.pluginID) && !listed.contains($0) }
        // One after another: reads that queue behind each other would spend their budgets waiting.
        for key in candidates.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard included.contains(key.pluginID), unavailable[key.pluginID] == nil,
                let source = source(accepted: key.pluginID)
            else { continue }
            let outcome = await SourceFanOut.call(budget: budget, clock: clock) {
                try await source.content(for: key)
            }
            switch outcome {
            case .value(let content):
                guard var summary = content?.summary, summary.id == key, summary.deletedAt == nil else { continue }
                summary.matches = []
                summary.titleMatched = false
                // Detaches an overlay of another recording before it can count.
                let resolved = await resolve([summary])
                if !resolved.overlaysAvailable { overlaysAvailable = false }
                guard !search.found(for: summary).isEmpty, var item = resolved.items.first,
                    !item.overlays.isEmpty, let merged = search.merged(summary)
                else { continue }
                item.summary = merged
                rows.append(Self.row(for: item))
            case .timedOut: unavailable[key.pluginID] = .timedOut
            case .failed: unavailable[key.pluginID] = .failed
            case .cancelled: continue
            }
        }
        if search.available {
            let local = await localRows(excludingPlugins: live)
            if !local.available { overlaysAvailable = false }
            for var row in local.rows where collection?.contains(row) ?? true {
                let found = row.overlays.compactMap { search.documents[$0.docID] }
                guard !found.isEmpty, !listed.contains(row.id.key) || row.badge == .recordingRemoved else {
                    continue
                }
                row.summary.matches = found.map { NoteLayerMatch(layerID: $0.layer, snippet: $0.snippet) }
                row.summary.titleMatched = found.contains(where: \.titleMatched)
                rows.append(row)
            }
        }
        return (rows, unavailable.map { UnavailableSource(pluginID: $0.key, reason: $0.value) }, overlaysAvailable)
    }
}
