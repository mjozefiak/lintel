import Foundation
import LintelCore
import LintelKit
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that searches its own, uncorrected text the way the real ones do: every word of the query starts a
/// word of the title, or of one layer, or of the title and the notes together (then no layer is reported).
private final class SearchingSource: NoteSource, Sendable {
    struct Recording: Sendable {
        var id: String
        var secondsAgo: Double
        var title: String
        var notes = ""
        var transcript = ""
    }

    let pluginID: PluginID
    let kind: NoteKind
    let recordings: [Recording]
    /// In Recently deleted: not listed, and `content` says when.
    let trashed = Mutex<Set<String>>([])
    /// Only the first page is answered.
    let failsAfterFirstPage = Mutex(false)

    init(_ pluginID: PluginID, kind: NoteKind = .meeting, _ recordings: [Recording]) {
        self.pluginID = pluginID
        self.kind = kind
        self.recordings = recordings.sorted { $0.secondsAgo < $1.secondsAgo }
    }

    private static func has(_ words: [String], _ text: String) -> Bool {
        let present = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !($0.isLetter || $0.isNumber) }
        return words.allSatisfy { word in present.contains { $0.hasPrefix(word) } }
    }

    private func summary(_ recording: Recording) -> NoteSummary {
        Fixtures.summary(
            pluginID, recording.id, secondsAgo: recording.secondsAgo, title: recording.title, kind: kind)
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        if after != nil, failsAfterFirstPage.withLock({ $0 }) { throw ScriptedError() }
        let hidden = trashed.withLock { $0 }
        var found: [NoteSummary] = []
        for recording in recordings where !hidden.contains(recording.id) {
            var item = summary(recording)
            if let query = matching {
                let words = query.normalized.split(separator: " ").map(String.init)
                item.titleMatched = Self.has(words, recording.title)
                for (layer, text) in [("notes", recording.notes), ("transcript", recording.transcript)]
                where Self.has(words, text) {
                    item.matches.append(NoteLayerMatch(layerID: layer, snippet: text))
                }
                let spread = Self.has(words, recording.title + " " + recording.notes)
                guard item.titleMatched || !item.matches.isEmpty || spread else { continue }
            }
            found.append(item)
        }
        let start = after.flatMap { Int($0.token) } ?? 0
        let end = min(found.count, start + limit)
        return NotePage(
            items: Array(found[min(start, end)..<end]), next: end < found.count ? NoteCursor(token: "\(end)") : nil,
            total: found.count)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        Set(keys.filter { key in recordings.contains { $0.id == key.id } })
    }

    func content(for key: NoteKey) async throws -> NoteContent? {
        guard let recording = recordings.first(where: { $0.id == key.id }) else { return nil }
        var summary = summary(recording)
        if trashed.withLock({ $0.contains(recording.id) }) { summary.deletedAt = Fixtures.epoch }
        return NoteContent(
            summary: summary,
            layers: [
                NoteLayer(id: "notes", author: .agent, markdown: recording.notes, version: "v"),
                NoteLayer(id: "transcript", author: .stt, markdown: recording.transcript, version: "v"),
            ], speakers: [])
    }

    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// The library over a real `notes.sqlite` and sources that search their own text.
@MainActor
private struct Rig {
    let harness: NotesHarness
    let store: NotesStore

    init() throws {
        harness = try NotesHarness()
        store = try harness.openStore()
    }

    func library(_ sources: [any NoteSource]) -> NoteLibrary {
        let index = StoreOverlayIndex(store: store)
        return NoteLibrary(
            sources: { sources }, overlays: index, detacher: index, clock: ContinuousClock(),
            budget: .seconds(30))
    }

    func manual(_ id: String, body: String, title: String? = nil, secondsAgo: Double = 100) throws {
        try store.insertDocument(
            .manual(id, body: body, title: title, now: Fixtures.epoch.addingTimeInterval(-secondsAgo)))
    }

    /// What the user wrote over one layer of a recording that started `secondsAgo`.
    func correct(
        _ id: String, layer: String = "notes", to body: String, secondsAgo: Double, plugin: PluginID = "meetings",
        state: NoteSourceState = .present
    ) throws {
        try store.insertDocument(
            .overlay(
                id, layer: layer, body: body, author: "human",
                startedAtMs: NoteTime.milliseconds(Fixtures.epoch.addingTimeInterval(-secondsAgo)), state: state,
                plugin: plugin))
    }
}

private func query(_ text: String) -> NormalizedQuery { TextNormalizer.query(text) }

private func keys(_ listing: NoteListing) -> [String] { listing.rows.map(\.id.key.rawValue) }

private func search(
    _ library: NoteLibrary, _ text: String, collection: NoteCollection? = nil, limit: Int = 20
) async -> NoteListing {
    await library.list(matching: query(text), after: nil, limit: limit, collection: collection)
}

@MainActor
@Suite("Notes search: Notes' own text", .timeLimit(.minutes(1)))
struct NoteLibrarySearchOwnTextTests {
    @Test("a note written by hand is found by its title and by its text, newest first with the sources' hits")
    func titleAndBody() async throws {
        let rig = try Rig()
        try rig.manual("plan", body: "nothing here", title: "Budget plan", secondsAgo: 20)
        try rig.manual("body", body: "the budget is tight", secondsAgo: 40)
        try rig.manual("other", body: "lunch", secondsAgo: 5)
        let source = SearchingSource("meetings", [.init(id: "m", secondsAgo: 30, title: "Budget sync")])
        let found = await search(rig.library([source]), "budget")
        #expect(keys(found) == ["notes:plan", "meetings:m", "notes:body"])
        #expect(found.total == 3)
        #expect(found.rows.first?.summary.titleMatched == true)
        #expect(found.rows.last?.summary.matches.first?.snippet == "the budget is tight")
        #expect(found.rows.last?.summary.matches.first?.layerID == "body")
    }

    @Test(
        "Polish letters are found with and without their marks",
        arguments: ["żółć łódź", "zolc lodz", "ZOLC Łodz", "Z\u{0307}o\u{0301}łc"])
    func polish(text: String) async throws {
        let rig = try Rig()
        try rig.manual("a", body: "Żółć w Łodzi", title: "Spotkanie")
        let found = await search(rig.library([]), text)
        #expect(keys(found) == ["notes:a"])
        #expect(found.total == 1)
    }

    @Test("kept copies are found: of a removed recording and of a source that is off")
    func copies() async throws {
        let rig = try Rig()
        try rig.correct("gone", to: "kiwi from the old meeting", secondsAgo: 500, state: .detached)
        try rig.correct("off", to: "kiwi while dictation is off", secondsAgo: 200, plugin: "dictation")
        try rig.correct("quiet", to: "nothing", secondsAgo: 100, plugin: "dictation")
        let source = SearchingSource("meetings", [])
        let found = await search(rig.library([source]), "kiwi")
        #expect(keys(found) == ["dictation:off", "meetings:gone"])
        #expect(found.rows.map(\.badge) == [.sourceOff("dictation"), .recordingRemoved])
        let started = NoteTime.milliseconds(Fixtures.epoch.addingTimeInterval(-500))
        #expect(found.rows.last?.id == .detached(Fixtures.key("meetings", "gone"), startedAtMs: started))
        #expect(found.total == 2)
    }

    @Test("corrected text is found, and a word the user removed does not find the old version")
    func correctedText() async throws {
        let rig = try Rig()
        try rig.correct("m", to: "we ship in May", secondsAgo: 30)
        let source = SearchingSource(
            "meetings", [.init(id: "m", secondsAgo: 30, title: "Sync", notes: "we ship in April")])
        let library = rig.library([source])
        let new = await search(library, "may")
        #expect(keys(new) == ["meetings:m"])
        #expect(new.total == 1)
        #expect(new.rows.first?.summary.matches == [NoteLayerMatch(layerID: "notes", snippet: "we ship in May")])
        #expect(new.rows.first?.summary.title == "Sync")
        #expect(new.rows.first?.overlays.map(\.layer) == ["notes"])
        let old = await search(library, "april")
        #expect(old.rows.isEmpty)
        #expect(old.total == 0)
    }

    @Test("a note matched by its source and by the corrected text is one row and counted once")
    func once() async throws {
        let rig = try Rig()
        try rig.correct("m", to: "budget is 40k", secondsAgo: 30)
        let source = SearchingSource(
            "meetings",
            [.init(id: "m", secondsAgo: 30, title: "Budget", notes: "budget is 30k", transcript: "the budget")])
        let found = await search(rig.library([source]), "budget")
        #expect(keys(found) == ["meetings:m"])
        #expect(found.total == 1)
        // The corrected layer says what it says now; the transcript was not corrected.
        #expect(found.rows.first?.summary.matches.map(\.layerID) == ["transcript", "notes"])
        #expect(found.rows.first?.summary.matches.last?.snippet == "budget is 40k")
    }

    @Test("words may be spread over the title and one layer, corrected or not, but not over removed text")
    func spreadOverTitleAndText() async throws {
        let rig = try Rig()
        try rig.correct("notes-edited", to: "the campaign starts", secondsAgo: 10)
        try rig.correct("transcript-edited", layer: "transcript", to: "hello", secondsAgo: 20)
        let source = SearchingSource(
            "meetings",
            [
                .init(id: "notes-edited", secondsAgo: 10, title: "Budget", notes: "the launch"),
                .init(id: "transcript-edited", secondsAgo: 20, title: "Budget", notes: "the launch"),
            ])
        let library = rig.library([source])
        let new = await search(library, "budget campaign")
        #expect(keys(new) == ["meetings:notes-edited"])
        #expect(new.total == 1)
        let kept = await search(library, "budget launch")
        #expect(keys(kept) == ["meetings:transcript-edited"])
        #expect(kept.total == 1)
    }

    @Test("My notes are found, and a note they share with the source's hit is listed once")
    func myNotes() async throws {
        let rig = try Rig()
        try rig.correct("m", layer: NotesStore.mineLayer, to: "ask about kiwi", secondsAgo: 10)
        try rig.correct("quiet", layer: NotesStore.mineLayer, to: "kiwi again", secondsAgo: 20)
        let source = SearchingSource(
            "meetings",
            [
                .init(id: "m", secondsAgo: 10, title: "Kiwi"),
                .init(id: "quiet", secondsAgo: 20, title: "Standup"),
            ])
        let found = await search(rig.library([source]), "kiwi")
        #expect(keys(found) == ["meetings:m", "meetings:quiet"])
        #expect(found.total == 2)
        #expect(found.rows.first?.summary.titleMatched == true)
        #expect(found.rows.last?.summary.matches.map(\.snippet) == ["kiwi again"])
    }

    @Test("a correction written against another recording of the key is listed as its own removed note")
    func staleCorrection() async throws {
        let rig = try Rig()
        try rig.correct("m", to: "kiwi old", secondsAgo: 900)
        let source = SearchingSource("meetings", [.init(id: "m", secondsAgo: 30, title: "New")])
        let found = await search(rig.library([source]), "kiwi")
        #expect(found.rows.map(\.badge) == [.recordingRemoved])
        #expect(found.total == 1)
    }

    @Test("notes in Recently deleted are not found, by hand or corrected, even before the sweep marked them")
    func trash() async throws {
        let rig = try Rig()
        try rig.manual("kept", body: "kiwi stays", secondsAgo: 10)
        try rig.manual("binned", body: "kiwi binned", secondsAgo: 20)
        _ = try rig.store.trashManualNotes([Fixtures.key("notes", "binned")], at: Fixtures.epoch)
        try rig.correct("live", to: "kiwi live", secondsAgo: 30)
        try rig.correct("trashed", to: "kiwi trashed", secondsAgo: 40)
        let source = SearchingSource(
            "meetings",
            [.init(id: "live", secondsAgo: 30, title: "A"), .init(id: "trashed", secondsAgo: 40, title: "B")])
        source.trashed.withLock { $0 = ["trashed"] }
        let found = await search(rig.library([source]), "kiwi")
        #expect(keys(found) == ["notes:kept", "meetings:live"])
        #expect(found.total == 2)
    }

    @Test("every page follows newest first, once each, with a total that is right from the first page")
    func paging() async throws {
        let rig = try Rig()
        // The sources' hits fill several pages; the corrected ones sit deep in them.
        let recordings = (0..<7).map {
            SearchingSource.Recording(id: "m\($0)", secondsAgo: Double($0 * 10 + 1), title: "Pricing \($0)")
        }
        let source = SearchingSource(
            "meetings",
            recordings + [.init(id: "old", secondsAgo: 200, title: "Old", notes: "pricing")]
                + [.init(id: "new-word", secondsAgo: 45, title: "Sync")])
        try rig.correct("m5", to: "pricing again", secondsAgo: 51)
        try rig.correct("old", to: "rewritten", secondsAgo: 200)
        try rig.correct("new-word", to: "pricing added", secondsAgo: 45)
        try rig.manual("first", body: "pricing", secondsAgo: 5)
        try rig.manual("last", body: "pricing", secondsAgo: 300)
        let library = rig.library([source])

        var listed: [String] = []
        var totals: [Int] = []
        var cursor: NoteListCursor?
        repeat {
            let page = await library.list(matching: query("pricing"), after: cursor, limit: 3)
            listed += keys(page)
            totals.append(page.total)
            cursor = page.next
        } while cursor != nil && totals.count < 10

        #expect(
            listed == [
                "meetings:m0", "notes:first", "meetings:m1", "meetings:m2", "meetings:m3", "meetings:m4",
                "meetings:new-word", "meetings:m5", "meetings:m6", "notes:last",
            ])
        #expect(totals == [10, 10, 10, 10])
    }

    @Test("a source that fails while reading on keeps its page, and a note listed already does not come twice")
    func readingOnFails() async throws {
        let rig = try Rig()
        try rig.correct("old", to: "pricing rewritten", secondsAgo: 200)
        try rig.manual("hand", body: "pricing", secondsAgo: 300)
        let source = SearchingSource(
            "meetings",
            (0..<4).map {
                SearchingSource.Recording(id: "m\($0)", secondsAgo: Double($0 * 10 + 1), title: "Pricing \($0)")
            } + [.init(id: "old", secondsAgo: 200, title: "Old", notes: "pricing")])
        source.failsAfterFirstPage.withLock { $0 = true }
        let library = rig.library([source])
        let first = await library.list(matching: query("pricing"), after: nil, limit: 2)
        #expect(keys(first) == ["meetings:m0", "meetings:m1"])
        #expect(first.unavailable.isEmpty)

        source.failsAfterFirstPage.withLock { $0 = false }
        var listed = keys(first)
        var cursor = first.next
        var last = first
        while let next = cursor {
            last = await library.list(matching: query("pricing"), after: next, limit: 2)
            listed += keys(last)
            cursor = last.next
        }
        #expect(listed == ["meetings:m0", "meetings:m1", "meetings:m2", "meetings:m3", "meetings:old", "notes:hand"])
        #expect(last.total == 6)
    }

    @Test("many newer hits on removed text do not hide an older hit or make the source look broken")
    func manyRemoved() async throws {
        let rig = try Rig()
        var recordings: [SearchingSource.Recording] = []
        for index in 0..<6 {
            let secondsAgo = Double(index * 10 + 1)
            try rig.correct("m\(index)", to: "rewritten", secondsAgo: secondsAgo)
            recordings.append(.init(id: "m\(index)", secondsAgo: secondsAgo, title: "Sync", notes: "kiwi"))
        }
        recordings.append(.init(id: "good", secondsAgo: 500, title: "Kiwi"))
        try rig.manual("hand", body: "kiwi", secondsAgo: 600)
        let found = await search(rig.library([SearchingSource("meetings", recordings)]), "kiwi", limit: 1)
        #expect(keys(found) == ["meetings:good"])
        #expect(found.total == 2)
        #expect(found.unavailable.isEmpty)
    }

    @Test("a hit with no layer is the source's to decide when no layer of the note was corrected")
    func onlyMyNotesWritten() {
        let summary = Fixtures.summary("meetings", "m", secondsAgo: 1)
        let merged = NotesSearchMerge.merge(sourceHits: [summary], liveOverlayLayers: [summary.id: []], ftsHits: [])
        #expect(merged.map(\.id) == [.live(summary.id)])
    }

    @Test("each collection finds its own notes only")
    func collections() async throws {
        let rig = try Rig()
        try rig.manual("hand", body: "kiwi by hand", secondsAgo: 10)
        try rig.correct("m", to: "kiwi meeting", secondsAgo: 20)
        try rig.correct("d", layer: "cleaned", to: "kiwi dictation", secondsAgo: 30, plugin: "dictation")
        let library = rig.library([
            SearchingSource("meetings", [.init(id: "m", secondsAgo: 20, title: "M")]),
            SearchingSource("dictation", kind: .dictation, [.init(id: "d", secondsAgo: 30, title: "D")]),
        ])
        let all = await search(library, "kiwi", collection: .all)
        #expect(keys(all) == ["notes:hand", "meetings:m", "dictation:d"])
        #expect(all.total == 3)
        let meetings = await search(library, "kiwi", collection: .meetings)
        #expect(keys(meetings) == ["meetings:m"])
        #expect(meetings.total == 1)
        let dictations = await search(library, "kiwi", collection: .dictations)
        #expect(keys(dictations) == ["dictation:d"])
        #expect(dictations.total == 1)
    }

    @Test("a locked library keeps the sources' hits and says so; once it opens, Notes' own text is found")
    func locked() async throws {
        let rig = try Rig()
        try rig.manual("hand", body: "kiwi by hand")
        try rig.correct("m", to: "rewritten", secondsAgo: 20)
        let source = SearchingSource("meetings", [.init(id: "m", secondsAgo: 20, title: "M", notes: "kiwi")])
        let index = StoreOverlayIndex(store: rig.store)
        let unavailable = Mutex(true)
        let store = rig.store
        let overlays = LazyStoreOverlays(
            store: { unavailable.withLock { $0 } ? nil : store }, registry: NoteDocumentRegistry())
        let library = NoteLibrary(
            sources: { [source] }, overlays: overlays, detacher: index, clock: ContinuousClock(), budget: .seconds(30))
        let locked = await search(library, "kiwi")
        #expect(keys(locked) == ["meetings:m"])
        #expect(!locked.overlaysAvailable)
        #expect(locked.total == 1)
        unavailable.withLock { $0 = false }
        let opened = await search(library, "kiwi")
        #expect(keys(opened) == ["notes:hand"])
        #expect(opened.overlaysAvailable)
    }
}
