import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that answers its lists after a set time, or never, and says when its notes changed.
final class SlowNoteSource: NoteSource, Sendable {
    enum Pace: Equatable, Sendable, CustomTestStringConvertible {
        case after(Int)
        case silent

        var testDescription: String {
            switch self {
            case .after(let milliseconds): "\(milliseconds) ms"
            case .silent: "silent"
            }
        }
    }

    private struct State {
        var items: [NoteSummary]
        var pace = Pace.after(0)
        var reads = 0
        var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    let pluginID: PluginID
    private let state: Mutex<State>

    init(_ id: PluginID, offset: Double = 0) {
        pluginID = id
        let kind: NoteKind = id == "dictation" ? .dictation : .meeting
        let items = (0..<3).map {
            NoteSummary(
                id: NoteKey(pluginID: id, id: "\(id.rawValue)-\($0)"), kind: kind, title: "word \(id.rawValue)-\($0)",
                startedAt: Date(timeIntervalSinceNow: -Double($0 * 30 + 60) - offset), durationMs: 20_000,
                state: .ready)
        }
        state = Mutex(State(items: items))
    }

    /// How many lists were asked for, the sidebar's numbers aside.
    var reads: Int { state.withLock { $0.reads } }

    func answer(_ pace: Pace) { state.withLock { $0.pace = pace } }

    func signal() {
        for listener in state.withLock({ Array($0.listeners.values) }) { listener.yield() }
    }

    /// Deletes the newest note and says so.
    func deleteNewest() {
        state.withLock { _ = $0.items.removeFirst() }
        signal()
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        let (items, pace) = state.withLock { state in
            if limit > 1 { state.reads += 1 }
            return (state.items, limit > 1 ? state.pace : .after(0))
        }
        switch pace {
        case .after(let milliseconds):
            if milliseconds > 0 { try await Task.sleep(for: .milliseconds(milliseconds)) }
        case .silent: try await Task.sleep(for: .seconds(3600))
        }
        let found = matching.map { query in items.filter { ($0.title ?? "").contains(query.normalized) } } ?? items
        return NotePage(items: Array(found.prefix(limit)), next: nil, total: found.count)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? { nil }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }

    func makeChanges() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { $0.listeners[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.listeners[id] = nil } }
        return stream
    }
}

/// The plugin with its real library, Notes and Start, over two sources.
@MainActor
private final class Rig {
    let meetings = SlowNoteSource("meetings")
    let dictation = SlowNoteSource("dictation", offset: 7)
    /// A third source, whose rows Start lists: its own deletion shows that Start has read again.
    let voice = SlowNoteSource("voice", offset: 14)
    let storage = FileManager.default.temporaryDirectory.appending(
        path: "lintel-slow-source-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let plugin: NotesPlugin
    private var screen: Task<Void, Never>?

    var notes: NotesWorkspaceModel { plugin.workspace }
    var start: StartModel { plugin.startModel }

    init(withVoice: Bool = false) async throws {
        let box = SourceBox(withVoice ? [meetings, dictation, voice] : [meetings, dictation])
        // The set of sources never changes, and the sources' own changes are followed for as long as the plugin runs.
        plugin = NotesPlugin(
            context: makeContext(
                storage: storage, noteSources: { box.sources }, noteSourcesChanged: { AsyncStream { _ in } }))
        try await plugin.activate()
    }

    /// The Notes section on screen, its first list read.
    func showNotes() async {
        screen?.cancel()
        let shown = Latch()
        notes.firstReadShown = { shown.open() }
        screen = Task { [notes] in await notes.run() }
        await shown.wait()
        notes.firstReadShown = nil
    }

    /// Start on screen, as the window hosts it.
    func showStart() {
        screen?.cancel()
        screen = Task { [start, notes] in
            async let shown: Void = start.run()
            async let counts: Void = notes.runCounts()
            _ = await (shown, counts)
        }
    }

    func end() async {
        screen?.cancel()
        await plugin.deactivate()
        try? FileManager.default.removeItem(at: storage)
    }

    var onStart: [String] {
        (start.meetings.value ?? []).map(\.title) + (start.recent.value ?? []).compactMap(\.summary.title)
    }

    var inPalette: [String] { (notes.palette?.everyNote ?? []).compactMap(\.summary.title) }

    var reads: Int { meetings.reads + dictation.reads }
}

/// Far above what a list takes and below the limits after which a silent source is given up (7.75 s).
private let soon = Duration.seconds(4)

@MainActor
@Suite("Start, Notes and the palette beside a slow source", .serialized, .timeLimit(.minutes(5)))
struct StartSlowSourceTests {
    @Test(
        "a search left in Notes and Start do not end each other's reads",
        arguments: [SlowNoteSource.Pace.after(40), .after(90), .after(200), .silent])
    func searchAndStart(pace: SlowNoteSource.Pace) async throws {
        let rig = try await Rig()
        await rig.showNotes()
        rig.notes.searchText = "word"
        await rig.notes.runSearch()
        rig.showStart()
        #expect(await waitForObserved("Start's notes") { rig.onStart.contains("word meetings-0") })

        rig.meetings.answer(pace == .silent ? .after(0) : pace)
        rig.dictation.answer(pace)
        let before = rig.reads
        rig.meetings.deleteNewest()
        #expect(
            await waitForObserved("the deleted note leaves", guard: soon) { !rig.onStart.contains("word meetings-0") })

        await rig.showNotes()
        #expect(
            await waitForObserved("the search", guard: .seconds(15)) {
                rig.notes.searchQuery != nil && !rig.notes.rows.isEmpty
                    && !rig.notes.rows.contains { $0.summary.title == "word meetings-0" }
            })
        // Two places, one change and the limits of a silent source: a handful of reads each, never a loop.
        #expect(rig.reads - before <= 40)
        await rig.end()
    }

    @Test(
        "Try Again on Start does not hold up a search in Notes",
        arguments: [SlowNoteSource.Pace.after(40), .after(90), .after(200), .silent])
    func retryThenSearch(pace: SlowNoteSource.Pace) async throws {
        let rig = try await Rig()
        await rig.showNotes()
        rig.dictation.answer(pace)
        rig.showStart()
        #expect(await waitForObserved("Start's notes", guard: soon) { rig.onStart.contains("word meetings-0") })
        let again = Task { await rig.start.retry(.recent) }
        await rig.showNotes()
        let before = rig.reads
        rig.notes.searchText = "meetings-1"
        let search = Task { await rig.notes.runSearch() }
        #expect(
            await waitForObserved("the search", guard: soon) {
                rig.notes.searchQuery != nil && rig.notes.rows.compactMap(\.summary.title) == ["word meetings-1"]
            })
        #expect(rig.reads - before <= 20)
        again.cancel()
        search.cancel()
        await rig.end()
    }

    @Test("Start shows what answered and fills in the rest", arguments: [SlowNoteSource.Pace.after(900), .silent])
    func startDoesNotWait(pace: SlowNoteSource.Pace) async throws {
        let rig = try await Rig()
        rig.dictation.answer(pace)
        rig.showStart()
        #expect(
            await waitForObserved("the meetings", guard: soon) {
                rig.start.meetings.value?.count == 3 && rig.start.recent.value?.isEmpty == false
            })
        #expect(!rig.start.meetings.isFailed)
        // Not an error while the source is still being read.
        #expect(!rig.start.recent.isFailed)
        #expect(!rig.start.isFirstDay)
        await rig.end()
    }

    @Test(
        "a deleted note leaves Start although another source is slow",
        arguments: [SlowNoteSource.Pace.after(3000), .silent], [false, true])
    func deletedLeavesStart(pace: SlowNoteSource.Pace, whileWaiting: Bool) async throws {
        let rig = try await Rig()
        rig.showStart()
        #expect(await waitForObserved("Start's notes") { rig.onStart.contains("word meetings-0") })
        rig.dictation.answer(pace)
        if whileWaiting {
            let before = rig.dictation.reads
            rig.dictation.signal()
            #expect(await waitForObserved("the read", guard: soon) { rig.dictation.reads > before })
        }
        rig.meetings.deleteNewest()
        #expect(
            await waitForObserved("the line of the day and the last notes", guard: .seconds(2)) {
                !rig.onStart.contains("word meetings-0")
            })
        #expect(rig.start.meetings.value?.count == 2)
        await rig.end()
    }

    @Test("Start keeps a silent source's notes until that source changes")
    func silentSourceOnStart() async throws {
        let rig = try await Rig(withVoice: true)
        rig.showStart()
        #expect(
            await waitForObserved("Start's notes") {
                rig.onStart.contains("word meetings-0") && rig.onStart.contains("word voice-0")
            })
        rig.meetings.answer(.silent)
        // Another source changes and Start reads again: what the silent one said before stays.
        rig.voice.deleteNewest()
        #expect(await waitForObserved("the new read", guard: .seconds(2)) { !rig.onStart.contains("word voice-0") })
        #expect(rig.onStart.contains("word meetings-0"))
        #expect(rig.start.meetings.value?.contains { $0.title == "word meetings-0" } == true)
        // The silent one changes: its rows go, as they go from the Notes list.
        rig.meetings.deleteNewest()
        #expect(
            await waitForObserved("its rows go", guard: .seconds(2)) {
                !rig.onStart.contains { $0.hasPrefix("word meetings") }
            })
        await rig.end()
    }

    @Test("the palette drops the notes of a silent source that changed, and keeps those of one that did not")
    func silentSourceInPalette() async throws {
        let rig = try await Rig()
        rig.showStart()
        #expect(await waitForObserved("Start's notes") { rig.onStart.contains("word meetings-0") })
        let opened = Task { await rig.notes.toggleAllNotesPalette() }
        #expect(await waitForObserved("the palette") { rig.inPalette.contains("word dictation-0") })
        // Silent and unchanged, beside a change elsewhere: its notes stay.
        rig.dictation.answer(.silent)
        rig.meetings.deleteNewest()
        #expect(
            await waitForObserved("the new read", guard: .seconds(2)) { !rig.inPalette.contains("word meetings-0") })
        #expect(rig.inPalette.contains("word dictation-0"))
        // Silent and changed: they go.
        rig.dictation.deleteNewest()
        #expect(
            await waitForObserved("its notes go", guard: .seconds(2)) {
                !rig.inPalette.contains { $0.hasPrefix("word dictation") }
            })
        #expect(rig.inPalette.contains("word meetings-1"))
        rig.notes.hidePalette()
        opened.cancel()
        await rig.end()
    }

    @Test(
        "a note deleted while the palette is open over Start leaves it",
        arguments: [SlowNoteSource.Pace.after(0), .after(3000), .silent])
    func paletteOverStart(pace: SlowNoteSource.Pace) async throws {
        let rig = try await Rig()
        rig.showStart()
        #expect(await waitForObserved("Start's notes") { rig.onStart.contains("word meetings-0") })
        let opened = Task { await rig.notes.toggleAllNotesPalette() }
        #expect(await waitForObserved("the palette") { rig.inPalette.contains("word meetings-0") })
        rig.notes.palette?.query = "word"
        rig.dictation.answer(pace)
        rig.meetings.deleteNewest()
        #expect(
            await waitForObserved("the deleted note leaves", guard: .seconds(2)) {
                !rig.inPalette.contains("word meetings-0")
            })
        // The palette stays as the user left it, with the other notes.
        #expect(rig.notes.palette?.query == "word")
        #expect(rig.inPalette.contains("word meetings-1"))
        rig.notes.hidePalette()
        opened.cancel()
        await rig.end()
    }
}
