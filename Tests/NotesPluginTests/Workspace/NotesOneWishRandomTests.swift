import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// A source whose reads take a time on the test's clock, or never end by themselves.
private final class ClockedSource: NoteSource, Sendable {
    let inner: ScriptedNoteSource
    let clock: TestClock
    private struct State {
        var delay: Duration = .zero
        var listReads = 0
        var contentReads = 0
    }
    private let state = Mutex(State())

    init(_ id: PluginID, count: Int, offset: Double, clock: TestClock) {
        let kind: NoteKind = id == "dictation" ? .dictation : .meeting
        let items = (1...count).map { index in
            let name = "\(id.rawValue.prefix(1))\(index)"
            return Fixtures.summary(
                id, name, secondsAgo: Double(index * 100) + offset, title: "Note \(name)", kind: kind)
        }
        inner = ScriptedNoteSource(id, items: items)
        for summary in items {
            inner.contents[summary.id] = NoteContent(
                summary: summary,
                layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Words.", version: "1")],
                speakers: [], details: [])
        }
        self.clock = clock
    }

    var pluginID: PluginID { inner.pluginID }
    var delay: Duration {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }
    var listReads: Int { state.withLock { $0.listReads } }
    var contentReads: Int { state.withLock { $0.contentReads } }
    var keys: [NoteKey] { inner.items.map(\.id) }

    func remove(_ key: NoteKey) {
        inner.items = inner.items.filter { $0.id != key }
        inner.contents[key] = nil
    }

    private func wait() async throws {
        let delay = delay
        if delay > .zero { try await clock.sleep(for: delay) }
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        let page = try await inner.list(matching: matching, after: after, limit: limit)
        guard limit > 1 else { return page }
        state.withLock { $0.listReads += 1 }
        try await wait()
        return page
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await inner.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        let content = try await inner.content(for: key)
        state.withLock { $0.contentReads += 1 }
        try await wait()
        return content
    }
    func delete(_ key: NoteKey) async throws { try await inner.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { inner.makeChanges() }
}

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

/// Never answers within the longest limit of a read.
private let silent = Duration.seconds(3600)

@MainActor
private final class WishRig {
    let clock = TestClock()
    let sources: [ClockedSource]
    let library: NoteLibrary
    let model: NotesWorkspaceModel
    let changes = ChangeCounter()
    private var run: Task<Void, Never>?

    init() {
        sources = [
            ClockedSource("dictation", count: 12, offset: 0, clock: clock),
            ClockedSource("meetings", count: 10, offset: 10, clock: clock),
            ClockedSource("voice", count: 8, offset: 20, clock: clock),
        ]
        library = NoteLibrary(box: SourceBox(sources), store: FakeOverlayStore(present: []), clock: clock)
        var environment = NotesWorkspaceModel.Environment(
            library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), now: { Fixtures.epoch },
            calendar: utc, locale: Locale(identifier: "en_US"), pageSize: 100)
        environment.clock = clock
        environment.changeNumbers = { [changes] in changes.numbers }
        environment.sourceSetChanges = { AsyncStream { _ in } }
        model = NotesWorkspaceModel(environment: environment)
    }

    var reads: Int { sources.reduce(0) { $0 + $1.listReads + $1.contentReads } }
    var listed: Set<NoteItemID> { Set(model.rows.map(\.id)) }

    func start() async {
        let shown = LintelTestSupport.Latch()
        model.firstReadShown = { shown.open() }
        run = Task { await model.run() }
        await shown.wait()
    }

    /// The library has the list the model asked for last, so its budget counts.
    func asked() async {
        while true {
            let version = await library.version
            if await library.wishSerial >= model.wish { return }
            await library.nextUpdate(after: version)
        }
    }

    /// What the plugin does when a source says that something changed.
    func change(_ source: ClockedSource) {
        changes.raise(source.pluginID)
        model.somethingChanged()
        source.inner.signalChange()
    }

    /// The library has taken the last change of `source`: its budget counts, or it was read again already.
    func heard(_ source: ClockedSource) async {
        let id = source.pluginID
        let number = changes.numbers.of(id)
        while true {
            let version = await library.version
            if await library.holds[id] != nil { return }
            if let reading = await library.readings[id], reading.number >= number { return }
            await library.nextUpdate(after: version)
        }
    }

    func advance(_ milliseconds: Int) async {
        var left = milliseconds
        while left > 0 {
            clock.advance(by: .milliseconds(min(10, left)))
            left -= 10
            await Task.yield()
        }
    }

    /// Time passes until no list is being read.
    func drain() async {
        await asked()
        // A read ends by the clock and then on its own task, so neither is waited for alone.
        var turns = 0
        while turns < 10_000, await library.readingCount > 0 {
            turns += 1
            clock.advance(by: .seconds(1))
            await Task.yield()
        }
        #expect(await library.readingCount == 0)
    }

    func end() {
        run?.cancel()
        clock.finish()
    }
}

/// Something the user does in the explorer, not waited for.
@MainActor
private func act(_ action: Int, _ rig: WishRig) {
    let model = rig.model
    Task.immediate {
        switch action {
        case 0:
            model.searchText = "Note"
            await model.runSearch()
        case 1: await model.clearSearch()
        case 2: await model.setCollection(.all)
        case 3: await model.setCollection(.meetings)
        case 4: await model.setCollection(.dictations)
        case 5: await model.searchAllNotes()
        default: await model.refresh()  // "Try Again", a return to the section
        }
    }
}

@MainActor
@Suite("Notes list: actions that overlap", .timeLimit(.minutes(5)))
struct NotesOneWishRandomTests {
    @Test("any order of overlapping actions, changes and slow sources", arguments: 0..<16)
    func anyOrder(seed: Int) async {
        var random = StateRandom(state: UInt64(seed) &+ 11)
        let rig = WishRig()
        defer { rig.end() }
        await rig.start()
        let delays: [Duration] = [.zero, .milliseconds(40), .milliseconds(120), .milliseconds(200), silent]
        for source in rig.sources { source.delay = delays.randomElement(using: &random) ?? .zero }
        let note = NoteItemID.live(rig.sources[1].keys[3])
        rig.model.open(note)

        var deleted: Set<NoteItemID> = []
        var nextChange = 0
        var period = 90
        var time = 0
        var events = 0
        var reads = rig.reads

        for round in 0..<8 {
            // A burst: actions and changes on top of each other.
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                act(Int.random(in: 0..<7, using: &random), rig)
                events += 1
                let pause = Int.random(in: 0...120, using: &random)
                await rig.advance(pause)
                time += pause
                if time >= nextChange {
                    rig.change(rig.sources[events % 3])
                    events += 1
                    period = [90, 130, 400].randomElement(using: &random) ?? 90
                    nextChange = time + period
                }
                // No read without something that asked for it: a bound per event, however time passes.
                #expect(rig.reads - reads <= 12 + 6 * 8, "seed \(seed) round \(round): \(rig.reads - reads) reads")
                reads = rig.reads
            }

            // The list of the last action is on screen one budget after it, at most saying that it waits.
            await rig.asked()
            for tick in 0..<15 {
                await rig.advance(10)
                if tick % 9 == 8 { rig.change(rig.sources[tick % 3]) }
            }
            time += 150
            await waitForObserved("seed \(seed) round \(round): the list of the last action") {
                rig.model.late.shows(rig.model.searchQuery, rig.model.collection)
            }

            // A deleted note is gone one budget after its source said so.
            let victims = rig.model.rows.map(\.id).filter { $0 != note || round == 5 }
            if let victim = victims.randomElement(using: &random),
                let source = rig.sources.first(where: { $0.pluginID == victim.key.pluginID })
            {
                source.remove(victim.key)
                deleted.insert(victim)
                rig.change(source)
                await rig.heard(source)
                await rig.advance(150)
                time += 150
                await waitForObserved("seed \(seed) round \(round): \(victim.key.id) to leave") {
                    !rig.listed.contains(victim) && rig.model.documents[victim]?.content == nil
                }
            }
            #expect(rig.listed.isDisjoint(with: deleted), "seed \(seed) round \(round)")
            reads = rig.reads
        }

        #expect(!deleted.isEmpty, "seed \(seed): the deletion check ran \(deleted.count) times")

        // Once nothing happens any more, a source is read at most once for each limit.
        await rig.asked()
        let listReads = rig.sources.map(\.listReads)
        await rig.drain()
        for (source, before) in zip(rig.sources, listReads) {
            #expect(source.listReads - before <= NoteLibrary.callLevels, "seed \(seed): \(source.pluginID)")
        }

        // And with every source answering again, the list is what one ordinary read gives.
        for source in rig.sources { source.delay = .zero }
        // A read of a note that still hangs ends at its limit.
        for _ in 0..<5 {
            rig.clock.advance(by: .seconds(10))
            await Task.yield()
        }
        await rig.model.clearSearch()
        await rig.model.setCollection(.all)
        await rig.model.refresh()
        let expected = Set(rig.sources.flatMap(\.keys).map { NoteItemID.live($0) })
        await waitForObserved("seed \(seed): the list at the end") { rig.listed == expected }
        if !deleted.contains(note) {
            await waitForObserved("seed \(seed): the open note") { rig.model.documents[note]?.content != nil }
        }
    }
}
