import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that, while slow, answers each list and content read only when the test says so.
private final class PacedSource: NoteSource, Sendable {
    let inner: ScriptedNoteSource
    private struct State {
        var isSlow = false
        var isContentSlow = false
        var waiting: [LintelTestSupport.Latch] = []
        var reads = 0
        var contentReads = 0
    }
    private let state = Mutex(State())
    /// Held reads that began: of the list, and of a note's content.
    let held = LintelTestSupport.CountLatch()
    let contentHeld = LintelTestSupport.CountLatch()
    /// Held reads that were ended before they answered.
    let cancelled = LintelTestSupport.CountLatch()

    init(_ inner: ScriptedNoteSource) { self.inner = inner }

    var pluginID: PluginID { inner.pluginID }
    var reads: Int { state.withLock { $0.reads } }
    var isSlow: Bool {
        get { state.withLock { $0.isSlow } }
        set { state.withLock { $0.isSlow = newValue } }
    }
    var isContentSlow: Bool {
        get { state.withLock { $0.isContentSlow } }
        set { state.withLock { $0.isContentSlow = newValue } }
    }

    /// Lets every held read answer.
    func answer() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for latch in waiting { latch.open() }
    }

    private func pass(_ count: LintelTestSupport.CountLatch, if isHeld: (inout State) -> Bool) async throws {
        let latch: LintelTestSupport.Latch? = state.withLock { state in
            guard isHeld(&state) else { return nil }
            let latch = LintelTestSupport.Latch()
            state.waiting.append(latch)
            return latch
        }
        guard let latch else { return }
        count.increment()
        await latch.wait()
        if Task.isCancelled { cancelled.increment() }
        try Task.checkCancellation()
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        // A page of one row is the sidebar's number: never held.
        if limit > 1 {
            state.withLock { $0.reads += 1 }
            try await pass(held) { $0.isSlow }
        }
        return try await inner.list(matching: matching, after: after, limit: limit)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await inner.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        state.withLock { $0.contentReads += 1 }
        try await pass(contentHeld) { $0.isContentSlow }
        return try await inner.content(for: key)
    }
    func delete(_ key: NoteKey) async throws { try await inner.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { inner.actions(for: key) }
    func makeChanges() -> AsyncStream<Void> { inner.makeChanges() }
}

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

/// Meetings that answer at once (A) and dictations that answer when the test says (B), both behind clocks only the
/// test moves.
@MainActor
private final class PaceRig {
    let clock = TestClock()
    let quiet = TestClock()
    let meetings: ScriptedNoteSource
    let dictation: PacedSource
    let library: NoteLibrary
    let model: NotesWorkspaceModel
    let changes = ChangeCounter()
    let pasteboard = RecordingPasteboard()
    /// How often the list asked what had changed.
    let asked = LintelTestSupport.CountLatch()
    private var added = 0
    private var run: Task<Void, Never>?

    static func meeting(_ id: String) -> NoteItemID { .live(Fixtures.key("meetings", id)) }
    static func spoken(_ id: String) -> NoteItemID { .live(Fixtures.key("dictation", id)) }

    static func summary(_ source: PluginID, _ id: String, secondsAgo: Double) -> NoteSummary {
        Fixtures.summary(
            source, id, secondsAgo: secondsAgo, title: "Budget \(id)",
            kind: source == "dictation" ? .dictation : .meeting)
    }

    static func content(_ summary: NoteSummary) -> NoteContent {
        NoteContent(
            summary: summary,
            layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Words of \(summary.id.id).", version: "1")],
            speakers: [], details: [])
    }

    init(
        meetings: [String: Double] = ["m1": 100, "m2": 300, "m3": 500],
        dictations: [String: Double] = ["d1": 200, "d2": 400], pageSize: Int = 20,
        textRunsOutAtOnce: Bool = false
    ) {
        self.meetings = ScriptedNoteSource(
            "meetings", items: meetings.map { Self.summary("meetings", $0.key, secondsAgo: $0.value) })
        let spoken = ScriptedNoteSource(
            "dictation", items: dictations.map { Self.summary("dictation", $0.key, secondsAgo: $0.value) })
        dictation = PacedSource(spoken)
        for source in [self.meetings, spoken] {
            for summary in source.items { source.contents[summary.id] = Self.content(summary) }
        }
        library = NoteLibrary(
            box: SourceBox([self.meetings, dictation]), store: FakeOverlayStore(present: []), clock: clock)
        var environment = NotesWorkspaceModel.Environment(
            library: library, pasteboard: pasteboard, saver: ScriptedSaver(), now: { Fixtures.epoch }, calendar: utc,
            locale: Locale(identifier: "en_US"), pageSize: pageSize)
        environment.clock = textRunsOutAtOnce ? ImmediateClock() : quiet
        environment.canDeleteNotes = true
        environment.changeNumbers = { [changes, asked] in
            asked.increment()
            return changes.numbers
        }
        environment.sourceSetChanges = { AsyncStream { _ in } }
        let meetingsSource = self.meetings
        environment.deleteNote = { [changes] item in
            meetingsSource.items = meetingsSource.items.filter { $0.id != item.key }
            meetingsSource.contents[item.key] = nil
            changes.raise(item.key.pluginID)
        }
        model = NotesWorkspaceModel(environment: environment)
    }

    var listed: [String] { model.rows.map(\.id.key.id) }
    var listedMeetings: [String] { model.rows.filter { $0.id.key.pluginID == "meetings" }.map(\.id.key.id) }
    var expectedMeetings: [String] { meetings.items.map(\.id.id) }
    var listedDictations: [String] { model.rows.filter { $0.id.key.pluginID == "dictation" }.map(\.id.key.id) }

    /// The titles the command palette offers.
    var paletteTitles: [String] {
        model.showPalette()
        defer { model.hidePalette() }
        return model.paletteItems.map(\.title)
    }

    var copied: String { pasteboard.writes.last.map { "\($0.items)" } ?? "" }

    func start(onScreen: Bool) async {
        guard onScreen else { return await model.refresh() }
        let shown = LintelTestSupport.Latch()
        model.firstReadShown = { shown.open() }
        run = Task { await model.run() }
        await shown.wait()
        model.firstReadShown = nil
    }

    /// The section goes off screen.
    func leave() async {
        run?.cancel()
        await run?.value
    }

    /// A newer meeting than any.
    func append() -> String {
        added += 1
        let id = "n\(added)"
        let summary = Self.summary("meetings", id, secondsAgo: -Double(added))
        meetings.contents[summary.id] = Self.content(summary)
        meetings.items = meetings.items + [summary]
        return id
    }

    func delete(_ id: String) {
        meetings.items = meetings.items.filter { $0.id.id != id }
        meetings.contents[Fixtures.key("meetings", id)] = nil
    }

    /// The meetings say their notes changed, and the list is read as the screen it is on reads it.
    func signal(onScreen: Bool, _ source: PluginID = "meetings") async {
        changes.raise(source)
        if onScreen { await model.refresh() } else { await model.sourceSetChanged() }
    }

    /// The first read in which the dictations do not answer: the budget passes, and the list reads by itself.
    func firstLate(onScreen: Bool, _ change: () -> Void = {}) async {
        dictation.isSlow = true
        change()
        let held = dictation.held.count
        let sleeps = clock.sleepCalls
        let cancelled = clock.cancelledSleeps
        changes.raise("dictation")
        let refresh = Task { if onScreen { await model.refresh() } else { await model.sourceSetChanged() } }
        await dictation.held.wait(atLeast: held + 1)
        await clock.waitForSleepCalls(sleeps + 2)
        await clock.waitForCancelledSleeps(cancelled + 1)
        clock.advance(by: .milliseconds(150))
        await refresh.value
        await clock.waitForSleepers(1)
    }

    /// The limit of the read that runs passes, and the next one begins.
    func timeOut(_ limit: Duration) async {
        let held = dictation.held.count
        clock.advance(by: limit)
        await dictation.held.wait(atLeast: held + 1)
        await clock.waitForSleepers(1)
    }

    func end() {
        run?.cancel()
        dictation.isSlow = false
        dictation.answer()
        clock.finish()
        quiet.finish()
    }
}

/// How late the dictations answer; `nil` never. `attempt` is which read's limit the answer fits.
private struct Lateness: Sendable, CustomTestStringConvertible {
    var delay: Duration?
    static let all = [
        Lateness(delay: .milliseconds(200)), Lateness(delay: .seconds(1)), Lateness(delay: .seconds(4)),
        Lateness(delay: nil),
    ]
    var testDescription: String { delay.map { "\($0)" } ?? "silent" }
}

private struct SeededRandom {
    var seed: UInt64
    mutating func next(_ limit: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(limit))
    }
}

@MainActor
@Suite("Notes list: each source on its own", .timeLimit(.minutes(5)))
struct NotesPerSourceTests {
    @Test(
        "while one source is late, the other is shown as it changes, and the late one is read once per limit",
        arguments: Lateness.all, [90, 400, 1000])
    fileprivate func lateAndChanging(lateness: Lateness, period: Int) async throws {
        for onScreen in [true, false] {
            try await lateAndChanging(lateness: lateness, period: .milliseconds(period), onScreen: onScreen)
        }
    }

    private func lateAndChanging(lateness: Lateness, period: Duration, onScreen: Bool) async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: onScreen)
        rig.model.select(row: PaceRig.meeting("m1"))
        await rig.model.loadPreview(PaceRig.meeting("m1"))
        await rig.firstLate(onScreen: onScreen) {
            rig.dictation.inner.items += [PaceRig.summary("dictation", "d3", secondsAgo: 50)]
        }
        let before = rig.dictation.reads

        var limits: [Duration] = [.milliseconds(600), .seconds(2), .seconds(5)]
        var waited: Duration = .zero
        var reads = 0
        var answered = false
        var turn = 0
        while !answered, let limit = limits.first {
            var appended: String?
            var deleted: String?
            switch turn % 3 {
            case 0: appended = rig.append()
            case 1:
                deleted = rig.expectedMeetings.first { $0 != "m1" }
                if let deleted { rig.delete(deleted) }
            default: break  // progress only
            }
            turn += 1
            await rig.signal(onScreen: onScreen)

            #expect(rig.listedMeetings == rig.expectedMeetings, "turn \(turn)")
            #expect(rig.listedDictations == [], "turn \(turn): changed and not answered")
            #expect(rig.model.explorer.selection == PaceRig.meeting("m1"))
            if let deleted { #expect(!rig.paletteTitles.contains("Budget \(deleted)")) }
            if let appended { #expect(rig.paletteTitles.contains("Budget \(appended)")) }

            waited += period
            if let delay = lateness.delay, delay <= limit, waited >= delay {
                rig.dictation.isSlow = false
                rig.dictation.answer()
                #expect(await waitForObserved("the late rows") { rig.listedDictations == ["d3", "d1", "d2"] })
                answered = true
            } else if waited >= limit {
                limits.removeFirst()
                waited = .zero
                if limits.isEmpty { break }
                await rig.timeOut(limit)
                reads += 1
            }
        }

        // Nothing but a passed limit started the dictations' read over.
        #expect(rig.dictation.reads - before == reads)
        #expect(answered == (lateness.delay != nil))
        #expect(rig.listedMeetings == rig.expectedMeetings)
    }

    @Test("a late source that joins leaves the list as if all had answered at once", arguments: [false, true])
    func lateJoinIsAsTogether(fullWindow: Bool) async throws {
        let meetings = ["m1": 100.0, "m2": 300, "m3": 500, "m4": 700, "m5": 900]
        let dictations = ["d1": 50.0, "d2": 200, "d3": 600, "d4": 800, "d5": 90_000]
        func shape(_ rig: PaceRig) -> [String] {
            [
                rig.listed.joined(separator: " "), "\(rig.model.total)", "\(rig.model.hasMore)",
                rig.model.groups.map { "\($0.key)" }.joined(separator: " "),
                NoteCollection.allCases.map { "\(rig.model.sidebarCount(of: $0).map(String.init) ?? "-")" }.joined(),
            ]
        }
        func pages(_ rig: PaceRig) async -> [String] {
            var seen = [rig.listed.joined(separator: " ")]
            for _ in 0..<10 where rig.model.hasMore {
                await rig.model.loadMore()
                seen.append(rig.listed.joined(separator: " "))
            }
            return seen
        }
        func pick(_ rig: PaceRig) async {
            rig.model.select(row: PaceRig.meeting("m2"))
            await rig.model.loadPreview(PaceRig.meeting("m2"))
            if fullWindow {
                rig.model.open(PaceRig.meeting("m2"))
                await rig.model.loadContent(PaceRig.meeting("m2"))
            }
        }

        let together = PaceRig(meetings: meetings, dictations: dictations, pageSize: 4)
        defer { together.end() }
        await together.model.refresh()
        await pick(together)

        let late = PaceRig(meetings: meetings, dictations: dictations, pageSize: 4)
        defer { late.end() }
        late.dictation.isSlow = true
        await late.firstLate(onScreen: true)
        #expect(late.listedDictations == [])
        await pick(late)
        let selection = late.model.explorer.selection
        let opened = late.model.openedID

        late.dictation.isSlow = false
        late.dictation.answer()
        #expect(await waitForObserved("the late rows") { !late.listedDictations.isEmpty })
        #expect(await waitForObserved("the numbers") { shape(late) == shape(together) })

        #expect(late.model.explorer.selection == selection)
        #expect(late.model.openedID == opened)
        #expect(late.model.previewDocument?.markdown == together.model.previewDocument?.markdown)
        #expect(await pages(late) == pages(together))
    }

    @Test(
        "what Notes deletes leaves the list, the preview, the full window, the palette and copying in the same step",
        arguments: [false, true])
    func ownDeletionWaitsForNothing(fullWindow: Bool) async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.model.refresh()
        let id = PaceRig.meeting("m2")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        if fullWindow {
            rig.model.open(id)
            await rig.model.loadContent(id)
        }
        await rig.firstLate(onScreen: true)
        await rig.model.requestDelete(id)
        let request = try #require(rig.model.pendingDelete)
        // The meetings do not answer the list that follows either.
        let gate = Gate()
        gate.hold(next: 10)
        rig.meetings.listGate = gate
        let starts = rig.meetings.started

        let delete = Task { await rig.model.confirmDelete(request) }
        await rig.meetings.waitForListStarts(starts + 1)

        #expect(!rig.listed.contains("m2"))
        #expect(rig.model.explorer.selection != id)
        #expect(rig.model.openedID == nil)
        #expect(rig.model.documents[id] == nil)
        #expect(!rig.paletteTitles.contains("Budget m2"))
        rig.model.copyMarkdown()
        #expect(!rig.copied.contains("Words of m2"))
        rig.meetings.listGate = nil
        gate.release()
        await delete.value
    }

    @Test(
        "a note its source deleted is gone within the budget while another source is late",
        arguments: [true, false], [false, true])
    func sourceDeletionWhileLate(onScreen: Bool, searching: Bool) async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: onScreen)
        let id = PaceRig.meeting("m2")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        rig.model.open(id)
        await rig.model.loadContent(id)
        rig.dictation.isSlow = true
        if searching {
            // Another query is another read: it waits for the dictations once.
            rig.model.searchText = "budget"
            let held = rig.dictation.held.count
            let sleeps = rig.clock.sleepCalls
            let cancelled = rig.clock.cancelledSleeps
            let search = Task { await rig.model.runSearch() }
            await rig.dictation.held.wait(atLeast: held + 1)
            await rig.clock.waitForSleepCalls(sleeps + 2)
            await rig.clock.waitForCancelledSleeps(cancelled + 1)
            rig.clock.advance(by: .milliseconds(150))
            await search.value
            await rig.clock.waitForSleepers(1)
        } else {
            await rig.firstLate(onScreen: onScreen)
        }

        rig.delete("m2")
        // No time passes: the dictations are known to be late.
        await rig.signal(onScreen: onScreen)

        #expect(rig.listedMeetings == ["m1", "m3"])
        #expect(rig.model.documents[id]?.content == nil)
        #expect(!rig.paletteTitles.contains("Budget m2"))
        rig.model.copyMarkdown()
        #expect(!rig.copied.contains("Words of m2"))
    }

    @Test("a source removed from the set loses its rows and what an open note read at once")
    func removedSource() async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.model.refresh()
        let id = PaceRig.meeting("m1")
        rig.model.select(row: id)
        rig.model.open(id)
        await rig.model.loadContent(id)

        rig.model.keepSources(["dictation"])

        #expect(rig.listed == ["d1", "d2"])
        #expect(rig.model.total == 2)
        #expect(rig.model.currentDocument?.content == nil)
        #expect(rig.model.currentDocument?.phase == .unavailable)
    }

    @Test("kept copies and Notes' own rows that are deleted leave without a read")
    func ownRows() async throws {
        let store = FakeOverlayStore(present: [
            OverlayRecord(
                docID: 7, key: Fixtures.key("meetings", "gone"), layer: "body", kind: .meeting,
                sourcePluginID: "meetings", startedAtMs: 1_000, isKept: true)
        ])
        let library = NoteLibrary(box: SourceBox([]), store: store, clock: TestClock())
        var environment = NotesWorkspaceModel.Environment(
            library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), now: { Fixtures.epoch },
            calendar: utc, locale: Locale(identifier: "en_US"), pageSize: 10)
        environment.clock = TestClock()
        let model = NotesWorkspaceModel(environment: environment)
        await model.refresh()
        try #require(model.rows.count == 1)

        model.removeCopies([8])
        #expect(model.rows.count == 1)
        model.removeCopies([7])
        #expect(model.rows.isEmpty)
        #expect(model.total == 0)

        await model.refresh()
        try #require(model.rows.count == 1)
        model.removeOwnRows()
        #expect(model.rows.isEmpty)
    }

    @Test("with My notes there, another tab says after the note's own reads that it cannot be read")
    func hiddenFieldEndsInWords() async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.model.refresh()
        let id = PaceRig.meeting("m1")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        rig.model.selectPreviewTab(.mine)
        let document = try #require(rig.model.previewDocument)
        let pad = try #require(document.myNotes)
        rig.model.selectPreviewTab(.transcript)

        // The meetings' text stops coming; the list goes on answering.
        rig.meetings.contentBehavior = .hangs
        rig.changes.raise("meetings")
        var sleeps = rig.quiet.sleepCalls
        let refresh = Task { await rig.model.refresh() }
        // The read the change asks for, then the note's own three.
        for limit in [150, 600, 2_000, 5_000] {
            #expect(!document.gaveUp)
            await rig.quiet.waitForSleepCalls(sleeps + 1)
            sleeps = rig.quiet.sleepCalls
            rig.quiet.advance(by: .milliseconds(limit))
        }
        await refresh.value
        #expect(await waitForObserved("the words") { document.gaveUp })
        #expect(document.drawnPhase(showingPad: true) == .loaded)
        #expect(document.myNotes === pad)

        // "Try Again" waits again, and the answer shows.
        rig.meetings.contentBehavior = .answers
        await rig.model.retryContent(id)
        #expect(!document.gaveUp)
        #expect(document.phase == .loaded)
        #expect(document.myNotes === pad)
    }

    enum GivesUp: CaseIterable { case textFirst, textFirstNoPad, listFirst }

    @Test(
        "when the list gives a source up, a note that waits for it gives up too, whichever ends first",
        arguments: GivesUp.allCases)
    func theNoteGivesUpWithTheList(order: GivesUp) async throws {
        let rig = PaceRig(textRunsOutAtOnce: order != .listFirst)
        defer { rig.end() }
        await rig.start(onScreen: true)
        let id = PaceRig.meeting("m1")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        if order != .textFirstNoPad { rig.model.selectPreviewTab(.mine) }
        // The full window keeps its note when the list drops the row.
        rig.model.open(id)
        let document = try #require(rig.model.documents[id])
        await rig.model.loadContent(id)

        // The whole source goes silent.
        rig.meetings.behavior = .hangs
        rig.meetings.contentBehavior = .hangs
        let text = rig.meetings.contentCalls
        rig.changes.raise("meetings")
        rig.meetings.signalChange()
        if order != .listFirst { await rig.meetings.waitForContentStarts(text + 4) }
        if order == .listFirst {
            // The first read of the text runs out: the note waits, and its next read runs.
            await rig.meetings.waitForContentStarts(text + 1)
            await rig.quiet.waitForSleepers(2, dueWithin: .seconds(1))
            rig.quiet.advance(by: .milliseconds(150))
            await rig.meetings.waitForContentStarts(text + 2)
            #expect(document.isAwaited)
        }
        // Every read of the list runs out of time, until the list gives the source up.
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(20))
            guard rig.model.late.isAwaited else { break }
            rig.clock.advance(by: .seconds(5))
        }
        #expect(!rig.model.late.isAwaited)
        if order == .listFirst {
            // Its own read runs: that one decides.
            #expect(!document.gaveUp)
            for _ in 0..<25 where !document.gaveUp {
                rig.quiet.advance(by: .seconds(5))
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(await waitForObserved("the words") { document.gaveUp })
        if order == .textFirstNoPad { #expect(document.phase == .unavailable) }

        // A read that works takes the mark away, and nothing puts it back. (The clock that runs out at once lets none
        // work.)
        guard order == .listFirst else { return }
        rig.meetings.contentBehavior = .answers
        await rig.model.loadContent(id)
        #expect(document.phase == .loaded)
        #expect(!document.gaveUp)
        let token = rig.model.pageToken
        rig.changes.raise("dictation")
        rig.dictation.inner.signalChange()
        await waitForObserved("the list after the change") {
            rig.model.pageToken > token && !rig.model.late.isAwaited
        }
        #expect(!document.gaveUp)
    }

    @Test(
        "after the words that it cannot be read, only a change of its own source reads the note by itself",
        arguments: [true])
    func aGivenUpNoteIsLeftAlone(onScreen: Bool) async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: onScreen)
        let id = PaceRig.meeting("m1")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        rig.model.selectPreviewTab(.mine)
        let document = try #require(rig.model.previewDocument)
        _ = try #require(document.myNotes)

        rig.meetings.contentBehavior = .hangs
        rig.changes.raise("meetings")
        var sleeps = rig.quiet.sleepCalls
        let refresh = Task { await rig.model.refresh() }
        for limit in [150, 600, 2_000, 5_000] {
            await rig.quiet.waitForSleepCalls(sleeps + 1)
            sleeps = rig.quiet.sleepCalls
            rig.quiet.advance(by: .milliseconds(limit))
        }
        await refresh.value
        #expect(await waitForObserved("the words") { document.gaveUp })

        /// Another source changes, and the list that follows is shown.
        func changeElsewhere() async throws {
            let token = rig.model.pageToken
            rig.changes.raise("dictation")
            if onScreen {
                rig.dictation.inner.signalChange()
                await waitForObserved("the list after the change") { rig.model.pageToken > token }
            } else {
                await rig.model.refresh()
            }
            // A read that had started would reach the source and end well within this.
            try await Task.sleep(for: .milliseconds(200))
        }
        rig.meetings.contentBehavior = .answers
        let calls = rig.meetings.contentCalls
        try await changeElsewhere()
        #expect(rig.meetings.contentCalls == calls)
        #expect(document.gaveUp)

        rig.changes.raise("meetings")
        await rig.model.refresh()
        #expect(await waitForObserved("the text") { document.phase == .loaded })
    }

    enum Asks: CaseIterable { case offScreen, tryAgain, sectionAgain }

    /// Advances the content's clock until the note gives up.
    private static func runOut(_ rig: PaceRig, _ document: NoteDocumentModel) async throws {
        for _ in 0..<100 where !document.gaveUp {
            rig.quiet.advance(by: .seconds(5))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(document.gaveUp)
    }

    /// The preview's note, used in "My notes" and open in the full window, whose source then stops giving its text.
    private static func givenUp(_ rig: PaceRig) async throws -> NoteDocumentModel {
        let id = PaceRig.meeting("m1")
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        rig.model.selectPreviewTab(.mine)
        rig.model.open(id)
        let document = try #require(rig.model.documents[id])
        await rig.model.loadContent(id)
        rig.meetings.contentBehavior = .hangs
        rig.changes.raise("meetings")
        let asked = Task { await rig.model.refresh() }
        try await runOut(rig, document)
        await asked.value
        return document
    }

    @Test(
        "Try Again, or coming back to the section, reads a given-up note anew: one series, and the note comes back",
        arguments: Asks.allCases)
    func askingReadsAGivenUpNoteAnew(asks: Asks) async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: asks != .offScreen)
        let document = try await Self.givenUp(rig)

        // `refresh()` waits for the text: it runs beside the clock that ends its reads.
        func ask() async -> Task<Void, Never> {
            if asks == .sectionAgain { await rig.leave() }
            return Task {
                if asks == .sectionAgain {
                    await rig.start(onScreen: true)
                } else {
                    await rig.model.refresh()
                }
            }
        }
        // The source is still silent: one series of four reads, and the words again.
        var calls = rig.meetings.contentCalls
        var asked = await ask()
        #expect(await waitForObserved("the mark to go") { !document.gaveUp })
        try await Self.runOut(rig, document)
        await asked.value
        #expect(rig.meetings.contentCalls == calls + 4)

        // The source is back, and says nothing about it.
        rig.meetings.contentBehavior = .answers
        calls = rig.meetings.contentCalls
        asked = await ask()
        await asked.value
        #expect(await waitForObserved("the text") { document.phase == .loaded && !document.isAwaited })
        #expect(await waitForObserved("one read") { rig.meetings.contentCalls == calls + 1 })
        #expect(!document.gaveUp)
    }

    @Test("what is typed in My notes stays through giving up and asking again", .finishesRigs)
    func typedTextStaysThroughAskingAgain() async throws {
        let screen = try SlowNote()
        defer { screen.end() }
        let (document, pad) = try await screen.openWithMyNotes()
        let typed = pad.text

        screen.rig.source.contentBehavior = .hangs
        screen.changes.raise("meetings")
        let asked = Task { await screen.model.refresh() }
        for _ in 0..<100 where !document.gaveUp {
            screen.clock.advance(by: .seconds(5))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(document.gaveUp)
        await asked.value
        screen.rig.source.contentBehavior = .answers
        await screen.model.refresh()
        #expect(!document.gaveUp)
        #expect(document.myNotes === pad)
        #expect(!typed.isEmpty && pad.text == typed)
    }

    @Test("a list that is read again by itself leaves a given-up note alone")
    func aListReadByItselfLeavesItAlone() async throws {
        let rig = PaceRig(pageSize: 4)
        defer { rig.end() }
        await rig.start(onScreen: false)
        let document = try await Self.givenUp(rig)
        rig.meetings.contentBehavior = .answers
        let calls = rig.meetings.contentCalls

        // The next page of rows that something changed under.
        var token = rig.model.pageToken
        rig.changes.raise("dictation")
        await rig.model.loadMore()
        #expect(rig.model.pageToken > token)
        // The registry discarded a document behind the UI's back.
        token = rig.model.pageToken
        rig.model.documentsDiscarded([PaceRig.spoken("d1")])
        await waitForObserved("the list") { rig.model.pageToken > token }
        // A new search.
        rig.model.searchText = "budget"
        await rig.model.runSearch()
        // A read that had started would reach the source and end well within this.
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.meetings.contentCalls == calls)
        #expect(document.gaveUp)
    }

    @Test(
        "random changes, deletions and reads that run out of time, one after the other",
        arguments: [1, 2, 3, 5, 8, 13, 21, 34] as [UInt64])
    func randomInterleavings(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        var onScreen = random.next(2) == 0
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: onScreen)
        await rig.firstLate(onScreen: onScreen)
        let before = rig.dictation.reads
        var limits: [Duration] = [.milliseconds(600), .seconds(2)]
        var timedOut = 0
        var gone: Set<String> = []
        var opened: String?

        for step in 0..<60 {
            let meetings = rig.expectedMeetings
            let choice = random.next(8)
            switch choice {
            case 0: _ = rig.append()
            case 1, 2:
                if !meetings.isEmpty {
                    let id = meetings[random.next(meetings.count)]
                    rig.delete(id)
                    gone.insert(id)
                }
            case 3: break  // progress only
            case 4:
                // The list is under the full window: no row is picked while a note is open.
                if !meetings.isEmpty, opened == nil {
                    let id = PaceRig.meeting(meetings[random.next(meetings.count)])
                    rig.model.select(row: id)
                    await rig.model.loadPreview(id)
                }
            case 5:
                if !meetings.isEmpty {
                    let id = meetings[random.next(meetings.count)]
                    opened = id
                    rig.model.open(PaceRig.meeting(id))
                    await rig.model.loadContent(PaceRig.meeting(id))
                }
            case 6:
                rig.model.closeFullWindow()
                opened = nil
            default:
                if !limits.isEmpty {
                    await rig.timeOut(limits.removeFirst())
                    timedOut += 1
                }
            }
            if choice < 4 { await rig.signal(onScreen: onScreen) }
            // Back from a note that is gone; the list that follows moves the selection on.
            if let id = opened, gone.contains(id) {
                #expect(rig.model.currentDocument?.content == nil, "seed \(seed), step \(step)")
                rig.model.closeFullWindow()
                opened = nil
                await rig.signal(onScreen: onScreen)
            }

            let note = "seed \(seed), step \(step), choice \(choice)"
            #expect(rig.listedMeetings == rig.expectedMeetings, "\(note)")
            #expect(Set(rig.paletteTitles).isDisjoint(with: gone.map { "Budget \($0)" }), "\(note)")
            rig.model.copyMarkdown()
            #expect(!gone.contains { rig.copied.contains("Words of \($0).") }, "\(note)")
            for document in [rig.model.previewDocument, rig.model.currentDocument] {
                if let document, gone.contains(document.id.key.id) { #expect(document.content == nil, "\(note)") }
            }
            #expect(rig.model.explorer.selection.map { !gone.contains($0.key.id) } ?? true, "\(note)")
        }
        #expect(rig.dictation.reads - before == timedOut, "seed \(seed)")

        rig.dictation.isSlow = false
        rig.dictation.answer()
        #expect(await waitForObserved("the late rows") { rig.listedDictations == ["d1", "d2"] })
        #expect(rig.listedMeetings == rig.expectedMeetings)
    }

    @Test("what was read before a source changed is let go with the change, not when a list asks next")
    func staleAnswersGo() async throws {
        let meetings = ScriptedNoteSource(
            "meetings", items: [PaceRig.summary("meetings", "m1", secondsAgo: 100)])
        let dictation = ScriptedNoteSource(
            "dictation", items: [PaceRig.summary("dictation", "d1", secondsAgo: 200)])
        let library = NoteLibrary(
            box: SourceBox([meetings, dictation]), store: FakeOverlayStore(present: []), clock: TestClock())
        var numbers = ChangeNumbers()
        // Read, and never taken: the list that asked was replaced.
        _ = await library.list(matching: nil, after: nil, limit: 20, numbers: numbers, keeping: true)
        try #require(await library.readings["meetings"]?.fill?.fetched.count == 1)

        numbers.raise(["meetings"])
        await library.forgetStale(numbers)
        #expect(await library.readings["meetings"]?.fill == nil)
        #expect(await library.readings["dictation"]?.fill?.fetched.count == 1)
    }

    @Test("a change ends the read of that source that runs")
    func staleReadEnds() async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.start(onScreen: true)
        await rig.firstLate(onScreen: true)
        let cancelled = rig.dictation.cancelled.count

        rig.changes.raise("dictation")
        rig.model.somethingChanged()
        await rig.dictation.cancelled.wait(atLeast: cancelled + 1)
    }

    @Test("a source that changes during both reads of a list shows nothing read before the last change")
    func changedDuringBothReads() async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.model.refresh()
        try #require(rig.listedMeetings.contains("m1"))

        let gate = Gate()
        gate.hold()
        rig.meetings.listGate = gate
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        rig.changes.raise("meetings")
        gate.hold()
        gate.release()
        // The second read has its answer, with m1 in it; then m1 is deleted.
        await gate.held.wait(atLeast: 2)
        rig.delete("m1")
        rig.changes.raise("meetings")
        gate.release()
        await refresh.value
        #expect(!rig.listed.contains("m1"))
        #expect(rig.listedDictations == ["d1", "d2"])
    }

    @Test("a changed search lets go what another collection's source had to say")
    func otherSearchLetGo() async throws {
        let meetings = ScriptedNoteSource(
            "meetings", items: [PaceRig.summary("meetings", "m1", secondsAgo: 100)])
        let dictation = ScriptedNoteSource(
            "dictation", items: [PaceRig.summary("dictation", "d1", secondsAgo: 200)])
        let library = NoteLibrary(
            box: SourceBox([meetings, dictation]), store: FakeOverlayStore(present: []), clock: TestClock())
        // Read, and never taken.
        _ = await library.list(matching: nil, after: nil, limit: 20, keeping: true)
        try #require(await library.readings["meetings"] != nil)

        _ = await library.list(
            matching: NormalizedQuery(raw: "budget", normalized: "budget"), after: nil, limit: 20,
            collection: .dictations, keeping: true)
        #expect(await library.readings["meetings"] == nil)
    }

    @Test("a kept copy stays when the set of sources is told")
    func keptCopyStays() async throws {
        let key = Fixtures.key("meetings", "m1")
        let dictation = ScriptedNoteSource(
            "dictation", items: [PaceRig.summary("dictation", "d1", secondsAgo: 200)])
        let library = NoteLibrary(
            box: SourceBox([dictation]),
            store: FakeOverlayStore(present: [Fixtures.overlay(1, key, layer: "notes", startedAt: Fixtures.epoch)]),
            clock: TestClock())
        let model = NotesWorkspaceModel(
            environment: .init(library: library, pasteboard: RecordingPasteboard()))
        await model.refresh()
        try #require(model.rows.contains { $0.id == .live(key) && $0.isCopy })

        model.keepSources(["dictation"])
        #expect(model.rows.contains { $0.id == .live(key) })
    }

    @Test("switching the plugin off ends every read, and none starts after")
    func deactivation() async throws {
        let rig = PaceRig()
        defer { rig.end() }
        await rig.model.refresh()
        await rig.firstLate(onScreen: true)
        #expect(await rig.library.readingCount == 1)

        await rig.model.stopReading()
        #expect(await rig.library.readingCount == 0)
        rig.dictation.isSlow = false
        rig.dictation.answer()
        let shown = rig.listed
        _ = rig.append()
        // A read that was already on its way changes nothing, and nothing reads on after it.
        await rig.signal(onScreen: true)
        #expect(rig.listed == shown)
        #expect(rig.model.late.reading == nil)
        // A stopped list does not even begin a read, so no open note is read for one.
        let asked = rig.asked.count
        await rig.model.refresh()
        #expect(rig.asked.count == asked)
    }
}

private final class Subscribers: Sendable {
    private let continuations = Mutex<[AsyncStream<Void>.Continuation]>([])
    var all: [AsyncStream<Void>.Continuation] { continuations.withLock { $0 } }
    func add(_ continuation: AsyncStream<Void>.Continuation) { continuations.withLock { $0.append(continuation) } }
}

/// The plugin over a real store and two sources. A list read that follows is held, so what is seen is what the step
/// itself did.
@MainActor
private final class HandRig {
    let harness: NotesHarness
    let store: NotesStore
    let meetings = ScriptedNoteSource(
        "meetings",
        items: [
            PaceRig.summary("meetings", "m1", secondsAgo: 100), PaceRig.summary("meetings", "m2", secondsAgo: 200),
        ])
    let dictation = ScriptedNoteSource(
        "dictation", items: [PaceRig.summary("dictation", "d1", secondsAgo: 300)])
    let sources: SourceBox
    let clock = ManualClock()
    let passes = LintelTestSupport.CountLatch()
    let plugin: NotesPlugin
    /// Who asked to be told of a change of the source set, in the order they asked.
    private let told = Subscribers()
    private var run: Task<Void, Never>?

    var model: NotesWorkspaceModel { plugin.workspace }
    var listed: [String] { model.rows.map(\.id.key.id).sorted() }

    init(meetingsAreOn: Bool = true) throws {
        harness = try NotesHarness()
        store = try harness.openStore()
        // A source without a note's text says the note is gone.
        for source in [meetings, dictation] {
            for summary in source.items { source.contents[summary.id] = PaceRig.content(summary) }
        }
        let box = SourceBox(meetingsAreOn ? [meetings, dictation] : [dictation])
        sources = box
        let told = told
        plugin = NotesPlugin(
            context: makeContext(
                storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain,
                noteSources: { box.sources },
                noteSourcesChanged: {
                    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                    told.add(continuation)
                    return stream
                },
                clock: clock))
        plugin.trashSweepPassFinished = { [passes] in passes.increment() }
    }

    var subscribers: [AsyncStream<Void>.Continuation] { told.all }

    func show() async {
        let shown = LintelTestSupport.Latch()
        model.firstReadShown = { shown.open() }
        run = Task { await model.run() }
        await shown.wait()
        model.firstReadShown = nil
    }

    func holdNextRead(of source: ScriptedNoteSource) -> Gate {
        let gate = Gate()
        gate.hold()
        source.listGate = gate
        return gate
    }

    func finish() async {
        run?.cancel()
        await run?.value
        await plugin.deactivate()
        clock.finish()
    }
}

@MainActor
@Suite("Notes list: what the plugin hands over", .timeLimit(.minutes(5)))
struct NotesHandOverTests {
    @Test("Erase Notes Data takes the notes written here off the list before it reads")
    func erased() async throws {
        let rig = try HandRig()
        let key = try rig.store.createManualNote(body: "porzeczka", now: Fixtures.epoch)
        await rig.show()
        try #require(rig.listed.contains(key.id))

        let gate = rig.holdNextRead(of: rig.meetings)
        let erase = Task { try await rig.plugin.eraseNotesData() }
        await gate.held.wait(atLeast: 1)
        #expect(rig.listed == ["d1", "m1", "m2"])
        gate.release()
        try await erase.value
        await rig.finish()
    }

    @Test("deleted kept copies leave the list before it reads")
    func copiesDeleted() async throws {
        let rig = try HandRig(meetingsAreOn: false)
        try rig.store.insertDocument(.overlay("gone", body: "my words", author: "human"))
        await rig.show()
        try #require(rig.listed == ["d1", "gone"])

        let gate = rig.holdNextRead(of: rig.dictation)
        let delete = Task { await rig.plugin.deleteKeptNoteCopies(ofOwner: "meetings", ownerErased: true) }
        await gate.held.wait(atLeast: 1)
        #expect(rig.listed == ["d1"])
        gate.release()
        #expect(await delete.value)
        await rig.finish()
    }

    @Test("a source that leaves the set takes its rows before anything reads")
    func sourceLeft() async throws {
        let rig = try HandRig()
        try await rig.plugin.activate()
        await rig.passes.wait(atLeast: 1)
        let plugins = rig.subscribers
        await rig.show()
        try #require(rig.listed == ["d1", "m1", "m2"])

        rig.sources.sources = [rig.meetings]
        // Only the plugin is told: nothing reads the list, so what goes is what the plugin took.
        for continuation in plugins { continuation.yield() }
        #expect(await waitForObserved("the rows of the source that left") { rig.listed == ["m1", "m2"] })
        await rig.finish()
    }

    @Test("a recording a sweep finds gone leaves the list before it reads")
    func swept() async throws {
        let rig = try HandRig()
        let recording = try #require(rig.meetings.items.first { $0.id.id == "m1" })
        try rig.store.insertDocument(
            .overlay(
                "m1", body: "my words", author: "human",
                startedAtMs: NoteTime.milliseconds(recording.startedAt)))
        rig.meetings.existing = [Fixtures.key("meetings", "m2")]
        await rig.show()
        try #require(rig.model.rows.contains { $0.id == PaceRig.meeting("m1") })

        rig.meetings.items = rig.meetings.items.filter { $0.id.id != "m1" }
        let gate = rig.holdNextRead(of: rig.dictation)
        try await rig.plugin.activate()
        await rig.passes.wait(atLeast: 1)
        #expect(!rig.model.rows.contains { $0.id == PaceRig.meeting("m1") })
        gate.release()
        await rig.finish()
    }

    @Test("switching the plugin off ends its reads, and on again it reads")
    func offAndOn() async throws {
        let rig = try HandRig()
        try await rig.plugin.activate()
        rig.meetings.behavior = .hangs
        await rig.model.refresh()
        try #require(await rig.model.environment.library.readings["meetings"] != nil)

        await rig.plugin.deactivate()
        #expect(await rig.model.environment.library.readings.isEmpty)
        // A list that was on its way starts no read.
        _ = await rig.model.environment.library.list(matching: nil, after: nil, limit: 20, keeping: true)
        #expect(await rig.model.environment.library.readings.isEmpty)

        rig.meetings.behavior = .answers
        try await rig.plugin.activate()
        await rig.model.refresh()
        #expect(rig.listed == ["d1", "m1", "m2"])
        await rig.finish()
    }
}
