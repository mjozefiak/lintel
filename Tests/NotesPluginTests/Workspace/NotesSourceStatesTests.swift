import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that answers at once, or holds each read until the test lets it answer. The sidebar's number (a page of
/// one row) is never held.
private final class StepSource: NoteSource, Sendable {
    let inner: ScriptedNoteSource
    private struct State {
        var holdsList = false
        var holdsContent = false
        var list: [LintelTestSupport.Latch] = []
        var content: [LintelTestSupport.Latch] = []
    }
    private let state = Mutex(State())
    let reads = LintelTestSupport.CountLatch()
    let contentReads = LintelTestSupport.CountLatch()

    init(_ id: PluginID, _ names: [String], offset: Double) {
        let kind: NoteKind = id == "dictation" ? .dictation : .meeting
        let items = names.enumerated().map { index, name in
            Fixtures.summary(id, name, secondsAgo: Double(index * 100) + offset, title: "Note \(name)", kind: kind)
        }
        inner = ScriptedNoteSource(id, items: items)
        for summary in items {
            inner.contents[summary.id] = NoteContent(
                summary: summary,
                layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Words.", version: "1")],
                speakers: [], details: [])
        }
    }

    var pluginID: PluginID { inner.pluginID }
    var holdsList: Bool {
        get { state.withLock { $0.holdsList } }
        set { state.withLock { $0.holdsList = newValue } }
    }
    var holdsContent: Bool {
        get { state.withLock { $0.holdsContent } }
        set { state.withLock { $0.holdsContent = newValue } }
    }

    /// The oldest and every other list read that is held answers.
    func answer() {
        let waiting = state.withLock { state in
            defer { state.list = [] }
            return state.list
        }
        for latch in waiting { latch.open() }
    }

    func answerContent() {
        let waiting = state.withLock { state in
            defer { state.content = [] }
            return state.content
        }
        for latch in waiting { latch.open() }
    }

    var names: [String] { inner.items.map(\.id.id) }

    /// A note newer than any.
    func add(_ name: String) {
        let kind: NoteKind = pluginID == "dictation" ? .dictation : .meeting
        let age = -Double(inner.items.count + 1)
        let summary = Fixtures.summary(pluginID, name, secondsAgo: age, title: "Note \(name)", kind: kind)
        inner.contents[summary.id] = NoteContent(
            summary: summary,
            layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Words.", version: "1")],
            speakers: [], details: [])
        inner.items = [summary] + inner.items
    }

    func remove(_ name: String) {
        inner.items = inner.items.filter { $0.id.id != name }
        inner.contents[Fixtures.key(pluginID, name)] = nil
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        // What is answered is what the source held when it was asked.
        let page = try await inner.list(matching: matching, after: after, limit: limit)
        guard limit > 1 else { return page }
        let latch: LintelTestSupport.Latch? = state.withLock { state in
            guard state.holdsList else { return nil }
            let latch = LintelTestSupport.Latch()
            state.list.append(latch)
            return latch
        }
        reads.increment()
        await latch?.wait()
        try Task.checkCancellation()
        return page
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await inner.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        let content = try await inner.content(for: key)
        let latch: LintelTestSupport.Latch? = state.withLock { state in
            guard state.holdsContent else { return nil }
            let latch = LintelTestSupport.Latch()
            state.content.append(latch)
            return latch
        }
        contentReads.increment()
        await latch?.wait()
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

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Three sources over clocks only the test moves: `clock` times the list's reads, `quiet` a note's text.
@MainActor
private final class StatesRig {
    let clock = TestClock()
    let quiet = TestClock()
    let dictation = StepSource("dictation", ["d1", "d2", "d3"], offset: 0)
    let meetings = StepSource("meetings", ["m1", "m2"], offset: 10)
    let voice = StepSource("voice", ["v1"], offset: 20)
    let library: NoteLibrary
    let model: NotesWorkspaceModel
    let changes = ChangeCounter()
    private var run: Task<Void, Never>?

    init() {
        library = NoteLibrary(
            box: SourceBox([dictation, meetings, voice]), store: FakeOverlayStore(present: []), clock: clock)
        var environment = NotesWorkspaceModel.Environment(
            library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), now: { Fixtures.epoch },
            calendar: utc, locale: Locale(identifier: "en_US"), pageSize: 20)
        environment.clock = quiet
        environment.changeNumbers = { [changes] in changes.numbers }
        environment.sourceSetChanges = { AsyncStream { _ in } }
        model = NotesWorkspaceModel(environment: environment)
    }

    var listed: [String] { model.rows.map(\.id.key.id) }

    /// The section on screen; the first list is shown after the budget when a source is held.
    func start() async {
        let shown = LintelTestSupport.Latch()
        model.firstReadShown = { shown.open() }
        run = Task { await model.run() }
        let held = [dictation, meetings, voice].filter(\.holdsList)
        for source in held { await source.reads.wait(atLeast: 1) }
        if !held.isEmpty { await passBudget() }
        await shown.wait()
        model.firstReadShown = nil
    }

    /// The budget of every source that is being read passes.
    func passBudget() async {
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
    }

    func change(_ source: StepSource) {
        changes.raise(source.pluginID)
        source.inner.signalChange()
    }

    /// `source` changes, and the list that follows is put together.
    func changeAndCompose(_ source: StepSource) async {
        let token = model.pageToken
        let reads = source.reads.count
        change(source)
        await source.reads.wait(atLeast: reads + 1)
        await waitForObserved("the list after the change") { self.model.pageToken > token }
    }

    func shows(_ name: String) async {
        await waitForObserved("\(name) to be listed") { self.listed.contains(name) }
    }

    func drops(_ name: String) async {
        await waitForObserved("\(name) to leave the list") { !self.listed.contains(name) }
    }

    func end() {
        run?.cancel()
        clock.finish()
        quiet.finish()
        for source in [dictation, meetings, voice] {
            source.holdsList = false
            source.holdsContent = false
            source.answer()
            source.answerContent()
        }
    }
}

@MainActor
@Suite("Notes list: each source has its own state", .timeLimit(.minutes(2)))
struct NotesSourceStatesTests {
    @Test("a source that answers after the budget is listed then, also while another never answers")
    func aSlowSourceDoesNotWaitForASilentOne() async {
        let rig = StatesRig()
        defer { rig.end() }
        rig.meetings.holdsList = true
        rig.voice.holdsList = true
        await rig.start()
        #expect(rig.listed == ["d1", "d2", "d3"])

        rig.meetings.answer()
        await rig.shows("m1")

        // It changes while the silent one is read: listed again as soon as it answers.
        rig.meetings.remove("m2")
        let reads = rig.meetings.reads.count
        rig.change(rig.meetings)
        await rig.meetings.reads.wait(atLeast: reads + 1)
        rig.meetings.answer()
        await rig.drops("m2")
        await rig.shows("m1")
    }

    @Test("a source that answered is not read again because another one is late")
    func anAnswerThatIsCurrentIsNotReadAgain() async {
        let rig = StatesRig()
        defer { rig.end() }
        rig.voice.holdsList = true
        await rig.start()
        for limit in [Duration.milliseconds(600), .seconds(2), .seconds(5)] {
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: limit)
        }
        await waitForObserved("the silent source to be given up") { !rig.model.late.isAwaited }
        #expect(rig.dictation.reads.count == 1)
        #expect(rig.meetings.reads.count == 1)
        #expect(rig.voice.reads.count == 3, "a call past the budget, then the two longer ones")
        #expect(rig.model.unavailable.map(\.pluginID) == ["voice"])
    }

    @Test("another source's change does not start a silent source over: the wait ends")
    func theWaitEndsWhateverAnotherSourceDoes() async {
        let rig = StatesRig()
        defer { rig.end() }
        rig.meetings.holdsList = true
        rig.voice.holdsList = true
        await rig.start()
        rig.meetings.answer()
        await rig.shows("m1")
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(600))
        await rig.voice.reads.wait(atLeast: 2)

        let reads = rig.meetings.reads.count
        rig.change(rig.meetings)
        await rig.meetings.reads.wait(atLeast: reads + 1)
        rig.meetings.answer()
        await rig.shows("m1")
        for limit in [Duration.seconds(2), .seconds(5)] {
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: limit)
        }
        await waitForObserved("the silent source to be given up") { !rig.model.late.isAwaited }
        #expect(rig.voice.reads.count == 3)
        #expect(rig.listed == ["d1", "m1", "d2", "m2", "d3"])
        #expect(rig.model.unavailable.map(\.pluginID) == ["voice"])
    }

    @Test("a note its source deleted leaves 150 ms after the change, also while the source keeps changing")
    func aDeletedRowLeavesInTheBudget() async {
        let rig = StatesRig()
        defer { rig.end() }
        await rig.start()
        rig.meetings.holdsList = true
        rig.meetings.remove("m2")
        await rig.changeAndCompose(rig.meetings)
        rig.clock.advance(by: .milliseconds(90))
        await rig.changeAndCompose(rig.meetings)
        // Within the budget the row stays; it goes 150 ms after the first change, not after the last.
        #expect(rig.listed.contains("m2"))
        rig.clock.advance(by: .milliseconds(60))
        await rig.drops("m2")
    }

    @Test("a note's text that is slow to read holds up neither the list nor another source's deletion")
    func aNotesTextDoesNotHoldUpTheList() async {
        let rig = StatesRig()
        defer { rig.end() }
        await rig.start()
        let open = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.select(row: open)
        await rig.model.loadPreview(open)
        #expect(rig.model.documents[open]?.content != nil)

        rig.meetings.holdsContent = true
        var texts = rig.meetings.contentReads.count
        rig.change(rig.meetings)
        await rig.meetings.contentReads.wait(atLeast: texts + 1)
        // A second change while the text is read: the answer that comes is already old.
        rig.change(rig.meetings)
        texts = rig.meetings.contentReads.count
        rig.meetings.answerContent()
        await rig.meetings.contentReads.wait(atLeast: texts + 1)
        await waitForObserved("the text read before the change to leave the screen") {
            rig.model.documents[open]?.content == nil
        }

        rig.dictation.remove("d2")
        rig.change(rig.dictation)
        await rig.drops("d2")
    }

    @Test("while the list is still waited for, a note whose last read timed out does not say it cannot be read")
    func noGiveUpWhileTheListWaits() async throws {
        let rig = StatesRig()
        defer { rig.end() }
        await rig.model.refresh()
        let open = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.select(row: open)
        await rig.model.loadPreview(open)
        let document = try #require(rig.model.documents[open])
        document.myNotes = MyNotesPad(text: "mine", session: nil)
        rig.voice.holdsList = true
        let refresh = Task { await rig.model.refresh() }
        await rig.voice.reads.wait(atLeast: 2)
        await rig.passBudget()
        await refresh.value
        try #require(rig.model.late.isAwaited)

        rig.meetings.holdsContent = true
        rig.changes.raise("meetings")
        let texts = rig.meetings.contentReads.count
        let last = Task { await rig.model.loadContent(open, attempt: LateSources.limits.count) }
        await rig.meetings.contentReads.wait(atLeast: texts + 1)
        await rig.quiet.waitForSleepers(1)
        rig.quiet.advance(by: .seconds(5))
        await last.value
        #expect(document.isAwaited)
        #expect(!document.gaveUp)
    }

    @Test("a refresh does not wait for a note that already waits for its source")
    func aWaitingNoteDoesNotHoldTheRefresh() async throws {
        let rig = StatesRig()
        defer { rig.end() }
        await rig.model.refresh()
        let open = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.select(row: open)
        await rig.model.loadPreview(open)
        let document = try #require(rig.model.documents[open])

        rig.meetings.holdsContent = true
        rig.changes.raise("meetings")
        let texts = rig.meetings.contentReads.count
        let read = Task { await rig.model.loadContent(open) }
        await rig.meetings.contentReads.wait(atLeast: texts + 1)
        await rig.quiet.waitForSleepers(1)
        rig.quiet.advance(by: .milliseconds(150))
        await read.value
        await rig.meetings.contentReads.wait(atLeast: texts + 2)
        try #require(document.isAwaited)

        let done = LintelTestSupport.Latch()
        Task {
            await rig.model.refresh()
            done.open()
        }
        await done.wait()
        #expect(document.isAwaited)
    }

    /// Three sources change, delete and answer in any order. A deleted note is off the list once the budget has
    /// passed, and after the last change the reads end: a source that never answers is asked at most three times more.
    @Test("in any order a deletion shows within the budget, and after the last change all ends", arguments: 1...24)
    func anyOrder(seed: Int) async {
        var random = SeededRandom(state: UInt64(seed))
        let rig = StatesRig()
        defer { rig.end() }
        rig.meetings.holdsList = seed % 3 != 0
        rig.voice.holdsList = seed % 2 == 0
        await rig.start()
        let sources = [rig.dictation, rig.meetings, rig.voice]
        var added = 0
        for step in 0..<25 {
            let source = sources[Int.random(in: 0..<3, using: &random)]
            let note: Comment = "seed \(seed) step \(step) \(source.pluginID.rawValue)"
            let reads = source.reads.count
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1:
                guard let name = source.names.randomElement(using: &random) else { continue }
                source.remove(name)
                rig.change(source)
                await source.reads.wait(atLeast: reads + 1)
                if source.holdsList { rig.clock.advance(by: .milliseconds(150)) }
                #expect(
                    await waitForObserved("\(name) to leave") { !rig.listed.contains(name) }, note)
            case 2:
                added += 1
                source.add("\(source.pluginID.rawValue)-\(added)")
                rig.change(source)
                await source.reads.wait(atLeast: reads + 1)
            case 3: source.answer()
            case 4: rig.clock.advance(by: .milliseconds([40, 200, 700].randomElement(using: &random) ?? 40))
            default: source.holdsList.toggle()
            }
        }

        // The end: at most one source stays silent, the others answer.
        let silent = [rig.meetings, rig.voice].randomElement(using: &random) ?? rig.voice
        for source in sources where source !== silent {
            source.holdsList = false
            source.answer()
        }
        silent.holdsList = true
        let before = silent.reads.count
        rig.change(silent)
        await silent.reads.wait(atLeast: before + 1)
        for source in sources where source !== silent {
            let reads = source.reads.count
            rig.change(source)
            await source.reads.wait(atLeast: reads + 1)
        }
        let others = Set(sources.filter { $0 !== silent }.flatMap(\.names))
        #expect(
            await waitForObserved("the sources that answer") { others.isSubset(of: Set(rig.listed)) }, "seed \(seed)")
        for _ in 0..<5 {
            if await rig.library.readingCount == 0 { break }
            await rig.clock.waitForSleepers(1)
            let version = await rig.library.version
            rig.clock.advance(by: .seconds(5))
            await rig.library.nextUpdate(after: version)
        }
        #expect(await rig.library.readingCount == 0, "seed \(seed)")
        #expect(await waitForObserved("the wait to end") { !rig.model.late.isAwaited }, "seed \(seed)")
        #expect(silent.reads.count <= before + 3, "seed \(seed)")
        #expect(Set(rig.listed) == others, "seed \(seed)")
        #expect(rig.model.unavailable.map(\.pluginID) == [silent.pluginID], "seed \(seed)")
    }
}
