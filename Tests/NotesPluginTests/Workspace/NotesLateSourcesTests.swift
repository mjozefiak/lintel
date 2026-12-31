import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

/// Holds the next calls that pass until `release()`; a call that is cancelled goes on at once.
private final class Hold: Sendable {
    private let next = Mutex(0)
    private let open = LintelTestSupport.Latch()
    /// How many calls were held.
    let held = LintelTestSupport.CountLatch()
    /// How many held calls were cancelled by their caller.
    let abandoned = LintelTestSupport.CountLatch()

    func hold(next count: Int = 1) { next.withLock { $0 = count } }
    func release() { open.open() }

    func pass() async {
        let isHeld = next.withLock { left in
            if left == 0 { return false }
            left -= 1
            return true
        }
        guard isHeld else { return }
        held.increment()
        await open.wait()
        if Task.isCancelled { abandoned.increment() }
    }
}

/// A source whose next list reads can be held. Reads of a page of one row are the sidebar's numbers and have a hold
/// of their own.
private final class HeldSource: NoteSource, Sendable {
    let inner: ScriptedNoteSource
    let gate = Hold()
    let numbers = Hold()
    let contents = Hold()
    /// How many list reads began.
    let reads = LintelTestSupport.CountLatch()

    init(_ inner: ScriptedNoteSource) { self.inner = inner }

    var pluginID: PluginID { inner.pluginID }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        if limit > 1 {
            reads.increment()
            await gate.pass()
        } else {
            await numbers.pass()
        }
        return try await inner.list(matching: matching, after: after, limit: limit)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await inner.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        await contents.pass()
        return try await inner.content(for: key)
    }
    func delete(_ key: NoteKey) async throws { try await inner.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { inner.actions(for: key) }
    func makeChanges() -> AsyncStream<Void> { inner.makeChanges() }
}

/// Two meetings and a dictation between them, over a library whose clock only the test moves.
@MainActor
private final class LateRig {
    let clock = TestClock()
    /// The clock of the half second before a wait is said.
    let quiet = TestClock()
    let meetings: HeldSource
    let dictation: ScriptedNoteSource
    let box: SourceBox
    let library: NoteLibrary
    let model: NotesWorkspaceModel
    let changes = ChangeCounter()
    /// Calls that ran out of time.
    private var expired = 0

    static let first = NoteItemID.live(Fixtures.key("meetings", "m1"))
    static let spoken = NoteItemID.live(Fixtures.key("dictation", "d1"))
    static let second = NoteItemID.live(Fixtures.key("meetings", "m2"))

    init(dictations: Int = 1, meetings count: Int = 2, pageSize: Int = 10, overlays: [OverlayRecord] = []) {
        let summaries = (1...count).map { index in
            Fixtures.summary(
                "meetings", "m\(index)", secondsAgo: Double(index * 120 - 60),
                title: index == 1 ? "Budget review" : "Planning \(index)")
        }
        let scripted = ScriptedNoteSource("meetings", items: summaries)
        for summary in summaries {
            scripted.contents[summary.id] = NoteContent(
                summary: summary,
                layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Agreed.", version: "1")],
                speakers: [], details: [])
        }
        meetings = HeldSource(scripted)
        dictation = ScriptedNoteSource(
            "dictation",
            items: (0..<dictations).map { index in
                Fixtures.summary(
                    "dictation", "d\(index + 1)", secondsAgo: Double(index * 120 + 120), title: "Call Ann",
                    kind: .dictation)
            })
        box = SourceBox([meetings, dictation])
        library = NoteLibrary(box: box, store: FakeOverlayStore(present: overlays), clock: clock)
        var environment = NotesWorkspaceModel.Environment(
            library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
            now: { Fixtures.epoch }, calendar: utc, locale: Locale(identifier: "en_US"), pageSize: pageSize)
        environment.clock = quiet
        environment.canDeleteNotes = true
        environment.changeNumbers = { [changes] in changes.numbers }
        // The set of sources never changes, and `run()` goes on until it is cancelled.
        environment.sourceSetChanges = { AsyncStream { _ in } }
        model = NotesWorkspaceModel(environment: environment)
    }

    /// The wait has become long enough to be said.
    func saidAfterAWhile() async {
        await quiet.waitForSleepers(1)
        quiet.advance(by: LateSources.quiet)
        await waitForObserved("the words about the wait") { self.model.lateNotice != nil }
    }

    /// Lets the limit of the one call that still waits pass: `calls` calls were made in all and every other one
    /// has answered or run out of time before.
    func expire(_ limit: Duration, calls: Int) async {
        await clock.waitForSleepCalls(calls)
        await clock.waitForCancelledSleeps(calls - expired - 1)
        expired += 1
        clock.advance(by: limit)
    }

    /// A refresh in which the meetings do not answer in time (their `calls`-th call is the last of this read).
    func refreshLate(holding: Int, calls: Int) async {
        meetings.gate.hold(next: holding)
        let reads = meetings.reads.count
        let refresh = Task { await model.refresh() }
        await meetings.reads.wait(atLeast: reads + 1)
        await expire(.milliseconds(150), calls: calls)
        await refresh.value
    }

    /// The next page, its read of the meetings held: the task that loads it, once the call has its limit.
    func heldPage(sleepCalls: Int) async -> Task<Void, Never> {
        meetings.gate.hold()
        let page = Task { await model.loadMore() }
        await meetings.gate.held.wait(atLeast: 1)
        await clock.waitForSleepCalls(sleepCalls)
        return page
    }

    var listed: [String] { model.rows.map(\.id.key.id) }

    /// The section on screen.
    func run() async -> Task<Void, Never> {
        let shown = LintelTestSupport.Latch()
        model.firstReadShown = { shown.open() }
        let run = Task { await model.run() }
        await shown.wait()
        model.firstReadShown = nil
        return run
    }

    /// `change` starts a read in which the meetings do not answer in time, and their time passes.
    func expireMeetings(after change: () -> Void) async {
        meetings.gate.hold(next: 10)
        await expireOne(after: change)
    }

    /// `change` starts a read of both sources in which one never answers, and its time passes.
    func expireOne(after change: () -> Void) async {
        let calls = clock.sleepCalls
        let cancelled = clock.cancelledSleeps
        change()
        await clock.waitForSleepCalls(calls + 2)
        await clock.waitForCancelledSleeps(cancelled + 1)
        clock.advance(by: .milliseconds(150))
    }

    func end() {
        meetings.gate.release()
        meetings.numbers.release()
        meetings.contents.release()
        clock.finish()
        quiet.finish()
    }
}

@MainActor
@Suite("Notes list: a source that does not answer in time", .hangGuard(after: .seconds(60)), .timeLimit(.minutes(5)))
struct NotesLateSourcesTests {
    @Test("with nothing else to show the list is still being read, and is read again with a longer limit")
    func firstReadWaits() async throws {
        let rig = LateRig(dictations: 0)
        defer { rig.end() }
        await rig.refreshLate(holding: 2, calls: 2)
        try #require(rig.model.screen == .loading)
        #expect(rig.model.loadState == .loading)
        #expect(rig.model.statusLine?.text == "Opening notes…")
        await rig.saidAfterAWhile()
        #expect(rig.model.statusLine?.text == "Still loading…")

        // The call goes on past the budget: its limit is the budget and the first of the longer ones.
        await rig.meetings.gate.held.wait(atLeast: 1)
        await rig.clock.waitForSleepCalls(5)
        await rig.clock.waitForCancelledSleeps(3)
        rig.meetings.numbers.hold()
        rig.clock.advance(by: .milliseconds(599))
        #expect(rig.clock.sleeperCount == 1)
        rig.meetings.gate.release()
        #expect(await waitForObserved("the next read") { rig.model.screen == .list })
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.second])
        #expect(rig.model.explorer.selection == LateRig.first)

        // The sidebar's numbers are read with the same limit.
        await rig.meetings.numbers.held.wait(atLeast: 1)
        await rig.clock.waitForSleepCalls(7)
        await rig.clock.waitForCancelledSleeps(5)
        rig.clock.advance(by: .milliseconds(599))
        #expect(rig.clock.sleeperCount == 1)
        rig.meetings.numbers.release()
        #expect(await waitForObserved("the next read") { rig.model.sidebarCount(of: .meetings) == 2 })
    }

    @Test("what the fast sources answered is shown at once, and the late rows join it")
    func fastSourcesDoNotWait() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.refreshLate(holding: 2, calls: 2)
        try #require(rig.model.screen == .list)
        #expect(rig.model.rows.map(\.id) == [LateRig.spoken])
        await rig.meetings.gate.held.wait(atLeast: 1)
        rig.meetings.gate.release()
        #expect(await waitForObserved("the next read") { rig.model.rows.count == 3 })
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken, LateRig.second])
    }

    @Test("rows on screen stay, with the selection and the open note, until the answer comes")
    func shownRowsStay() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.open(LateRig.second)
        await rig.model.loadContent(LateRig.second)

        await rig.refreshLate(holding: 2, calls: 6)
        try #require(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken, LateRig.second])
        #expect(rig.model.explorer.selection == LateRig.second)
        #expect(rig.model.currentID == LateRig.second)
        #expect(rig.model.currentDocument?.phase == .loaded)
        #expect(rig.model.total == 3)
        #expect(rig.model.sidebarCount(of: .all) == 3)
        #expect(rig.model.sidebarCount(of: .meetings) == 2)

        // The answer says the second meeting is gone: now it goes.
        await rig.meetings.gate.held.wait(atLeast: 1)
        rig.meetings.inner.items = [Fixtures.summary("meetings", "m1", secondsAgo: 60, title: "Budget review")]
        rig.meetings.gate.release()
        #expect(await waitForObserved("the next read") { rig.model.rows.count == 2 })
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken])
        #expect(rig.model.total == 2)
    }

    @Test(
        "a new and a deleted dictation leave the slow meetings alone",
        arguments: [true, false], [true, false])
    func dictationLeavesSlowMeetings(onScreen: Bool, opened: Bool) async throws {
        let rig = LateRig(dictations: 2)
        defer { rig.end() }
        var run: Task<Void, Never>?
        if onScreen { run = await rig.run() } else { await rig.model.refresh() }
        defer { run?.cancel() }
        rig.model.select(row: LateRig.first)
        if opened { rig.model.open(LateRig.first) }
        await rig.model.loadPreview(LateRig.first)
        await rig.model.loadContent(LateRig.first)
        let document = try #require(rig.model.documents[LateRig.first])
        try #require(document.phase == .loaded)
        await rig.model.requestDelete(LateRig.first)
        try #require(rig.model.pendingDelete?.id == LateRig.first)

        rig.dictation.items =
            rig.dictation.items.filter { $0.id.id != "d1" } + [
                Fixtures.summary("dictation", "d3", secondsAgo: 30, title: "Buy milk", kind: .dictation)
            ]
        let content = rig.meetings.contents
        content.hold()
        let quietCalls = rig.quiet.sleepCalls
        await rig.expireMeetings {
            rig.changes.raise("dictation")
            rig.model.somethingChanged()
            if onScreen {
                Task { await rig.model.refresh() }
            } else {
                // Before anything is read.
                #expect(rig.listed == ["m1", "m2"])
                #expect(rig.model.loadState == .loaded)
                #expect(rig.model.pendingDelete?.id == LateRig.first)
                #expect(rig.model.documents[LateRig.first] === document)
            }
        }
        #expect(await waitForObserved("the new dictation") { rig.listed.first == "d3" })
        #expect(rig.listed == ["d3", "m1", "m2", "d2"])
        #expect(rig.model.explorer.selection == LateRig.first)
        // The meeting's own read is slow too.
        await content.held.wait(atLeast: 1)
        await rig.quiet.waitForSleepCalls(quietCalls + 2)
        rig.quiet.advance(by: .milliseconds(150))
        content.release()
        #expect(rig.model.pendingDelete?.id == LateRig.first)
        #expect(rig.model.documents[LateRig.first] === document)
        #expect(document.phase == .loaded)
        #expect(document.layers.map(\.markdown) == ["Agreed."])
    }

    @Test("a deleted note is not counted while another source is slow")
    func countWithoutTheDeleted() async {
        let rig = LateRig(dictations: 2)
        defer { rig.end() }
        await rig.model.refresh()
        rig.dictation.items = rig.dictation.items.filter { $0.id.id != "d1" }
        rig.changes.raise("dictation")
        await rig.expireMeetings { Task { await rig.model.refresh() } }
        #expect(await waitForObserved("the deleted one to go") { rig.listed == ["m1", "m2", "d2"] })
        #expect(rig.model.total == 3)
    }

    @Test("the selection moves on once a changed source is given up on")
    func givenUpSourceLetsTheSelectionGo() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        rig.meetings.inner.behavior = .throwsError
        rig.changes.raise("meetings")
        await rig.model.refresh()
        #expect(rig.listed == ["d1"])
        #expect(rig.model.explorer.selection == LateRig.spoken)
    }

    @Test("a note with an unfinished entry stays selected after the list gives its source up")
    func entryHoldsSelection() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        let document = try #require(rig.model.documents[LateRig.first])
        let entry = UUID()
        document.holdEntry(entry, true)
        rig.meetings.inner.behavior = .throwsError
        rig.changes.raise("meetings")
        await rig.model.refresh()
        #expect(rig.listed == ["d1"])
        #expect(rig.model.explorer.selection == LateRig.first)
        #expect(rig.model.documents[LateRig.first] === document)
        // The entry ends: the selection is settled by itself.
        document.holdEntry(entry, false)
        #expect(rig.model.explorer.selection == LateRig.spoken)
        #expect(rig.model.documents[LateRig.first] == nil)
    }

    @Test("an unfinished entry does not hold the selection against the user's own move", arguments: [true, false])
    func userMovesPastAnEntry(search: Bool) async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        let document = try #require(rig.model.documents[LateRig.first])
        document.holdEntry(UUID(), true)
        rig.meetings.inner.behavior = .throwsError
        rig.changes.raise("meetings")
        await rig.model.refresh()
        try #require(rig.model.explorer.selection == LateRig.first)
        if search {
            rig.model.searchText = "Ann"
            await rig.model.runSearch()
        } else {
            rig.model.select(row: LateRig.spoken)
        }
        #expect(rig.model.explorer.selection == LateRig.spoken)
    }

    @Test("an unfinished entry does not hold a selected note its source no longer has")
    func deletedNoteWithAnEntry() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        let document = try #require(rig.model.documents[LateRig.first])
        document.holdEntry(UUID(), true)
        rig.meetings.inner.items = rig.meetings.inner.items.filter { $0.id.id != "m1" }
        rig.changes.raise("meetings")
        await rig.model.refresh()
        #expect(rig.model.explorer.selection == LateRig.spoken)
    }

    @Test("another source being late does not hold a selected note the answer no longer has")
    func anotherLateSourceHoldsNothing() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        rig.meetings.inner.items = rig.meetings.inner.items.filter { $0.id.id != "m1" }
        rig.changes.raise("meetings")
        rig.dictation.behavior = .hangs
        await rig.expireOne { Task { await rig.model.refresh() } }
        #expect(await waitForObserved("the deleted meeting to go") { rig.listed == ["d1", "m2"] })
        #expect(rig.model.explorer.selection == LateRig.spoken)
    }

    @Test("a selection moved while a source is waited for is followed like any other")
    func movedSelectionIsFollowed() async {
        let rig = LateRig(dictations: 2)
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        rig.changes.raise("meetings")
        await rig.expireMeetings { Task { await rig.model.refresh() } }
        #expect(await waitForObserved("the meetings to go") { rig.listed == ["d1", "d2"] })
        rig.model.select(row: LateRig.spoken)
        // The answer no longer has it; nobody has said yet that the dictations changed.
        rig.dictation.items = rig.dictation.items.filter { $0.id.id != "d1" }
        // The read that waits for the meetings has its own limit by now; it is ended and another takes its place.
        let calls = rig.clock.sleepCalls
        let cancelled = rig.clock.cancelledSleeps
        Task { await rig.model.refresh() }
        await rig.clock.waitForSleepCalls(calls + 2)
        await rig.clock.waitForCancelledSleeps(cancelled + 2)
        rig.clock.advance(by: .milliseconds(600))
        #expect(await waitForObserved("the deleted dictation to go") { rig.listed == ["d2"] })
        #expect(rig.model.explorer.selection == .live(Fixtures.key("dictation", "d2")))
    }

    @Test("a waiting note waits as long as the list does, then its own read gets the list's time and ends in a word")
    func waitingNoteEndsWithAWord() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        let content = rig.meetings.contents
        content.hold(next: 10)
        var quietCalls = rig.quiet.sleepCalls
        rig.changes.raise("meetings")
        await rig.expireMeetings { Task { await rig.model.refresh() } }
        await content.held.wait(atLeast: 1)
        await rig.quiet.waitForSleepCalls(quietCalls + 2)
        rig.quiet.advance(by: .milliseconds(150))
        #expect(await waitForObserved("the preview to wait") { rig.model.previewDocument?.isAwaited == true })
        let document = try #require(rig.model.previewDocument)
        // The read the note asked for by itself.
        await content.held.wait(atLeast: 2)
        await rig.quiet.waitForSleepCalls(quietCalls + 3)

        // Read again while the list is still waited for, late again, with no read of its own left.
        quietCalls = rig.quiet.sleepCalls
        let again = Task { await rig.model.loadContent(LateRig.first, attempt: LateSources.limits.count) }
        await content.held.wait(atLeast: 3)
        await rig.quiet.waitForSleepCalls(quietCalls + 1)
        rig.quiet.advance(by: .seconds(5))
        await again.value
        #expect(document.isAwaited)

        // The list answers: the note's read has the limit of that read, not the budget alone.
        quietCalls = rig.quiet.sleepCalls
        rig.meetings.gate.release()
        await content.held.wait(atLeast: 4)
        await rig.quiet.waitForSleepCalls(quietCalls + 1)
        rig.quiet.advance(by: .milliseconds(150))
        #expect(rig.quiet.sleeperCount == 1)
        rig.quiet.advance(by: .milliseconds(450))
        // Then its own reads, with the list's limits; after the last one it says so.
        for (call, limit) in [(5, 600), (6, 2000), (7, 5000)] {
            #expect(document.phase == .loading)
            await content.held.wait(atLeast: call)
            await rig.quiet.waitForSleepCalls(quietCalls + call - 3)
            rig.quiet.advance(by: .milliseconds(limit))
        }
        #expect(await waitForObserved("the note to say so") { document.phase == .unavailable })
        content.release()
    }

    @Test("a note that waits closes an editor nothing was typed into, and asks to edit again", .finishesRigs)
    func waitingNoteClosesItsEditor() async throws {
        let docs = try ReconRig()
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        let document = try #require(rig.model.previewDocument)
        let session = NoteEditingSession.make(
            content: try #require(document.content), layerID: "transcript", store: docs.store,
            registry: docs.registry, model: document, readOnly: false)
        document.startEditing(try #require(session))
        try #require(document.isEditing && !document.holdsTyping)

        let content = rig.meetings.contents
        content.hold(next: 10)
        let quietCalls = rig.quiet.sleepCalls
        rig.changes.raise("meetings")
        await rig.expireMeetings { Task { await rig.model.refresh() } }
        await content.held.wait(atLeast: 1)
        await rig.quiet.waitForSleepCalls(quietCalls + 2)
        rig.quiet.advance(by: .milliseconds(150))
        #expect(await waitForObserved("the preview to wait") { document.isAwaited })
        #expect(!document.isEditing)
        #expect(document.wantsEditing)
        content.release()
    }

    @Test("a slow source that changed is waited for, not called unreadable", arguments: [true, false])
    func changedSlowSourceIsWaitedFor(onScreen: Bool) async throws {
        let rig = LateRig()
        defer { rig.end() }
        var run: Task<Void, Never>?
        if onScreen { run = await rig.run() } else { await rig.model.refresh() }
        defer { run?.cancel() }
        rig.model.select(row: LateRig.first)
        await rig.model.loadPreview(LateRig.first)
        try #require(rig.model.previewDocument?.phase == .loaded)

        rig.meetings.inner.items = rig.meetings.inner.items.filter { $0.id.id != "m2" }
        let content = rig.meetings.contents
        content.hold(next: 10)
        let quietCalls = rig.quiet.sleepCalls
        await rig.expireMeetings {
            rig.changes.raise("meetings")
            rig.model.somethingChanged()
            if onScreen {
                Task { await rig.model.refresh() }
                // Still there while the source has its time.
                #expect(rig.listed == ["m1", "d1", "m2"])
            } else {
                #expect(rig.listed == ["d1"])
                #expect(rig.model.previewDocument?.isAwaited == true)
            }
        }
        #expect(await waitForObserved("the meetings to go") { rig.listed == ["d1"] })
        #expect(rig.model.explorer.selection == LateRig.first)
        if onScreen {
            await content.held.wait(atLeast: 1)
            await rig.quiet.waitForSleepCalls(quietCalls + 2)
            rig.quiet.advance(by: .milliseconds(150))
        }
        #expect(await waitForObserved("the preview to wait") { rig.model.previewDocument?.isAwaited == true })
        let waiting = try #require(rig.model.previewDocument)
        #expect(waiting.layers.isEmpty && waiting.blocks.isEmpty && waiting.summary == nil)
        #expect(waiting.phase == .loading)
        await rig.quiet.waitForSleepers(1)
        rig.quiet.advance(by: LateSources.quiet)
        #expect(await waitForObserved("the words about the wait") { rig.model.lateNotice != nil })
        #expect(rig.model.lateNotice?.sentence == "Still loading…")

        rig.meetings.gate.release()
        content.release()
        #expect(await waitForObserved("the meeting to return") { rig.listed == ["m1", "d1"] })
        #expect(await waitForObserved("its text") { rig.model.previewDocument?.phase == .loaded })
        #expect(rig.model.explorer.selection == LateRig.first)
        #expect(rig.model.previewDocument?.layers.map(\.markdown) == ["Agreed."])
    }

    @Test("rows read before a change are not kept for a source that does not answer")
    func rowsFromBeforeAChangeAreNotKept() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        try #require(rig.model.rows.count == 3)
        rig.changes.raise("meetings")
        await rig.refreshLate(holding: 2, calls: 6)
        #expect(rig.model.rows.map(\.id) == [LateRig.spoken])
    }

    @Test("a late source does not take the sidebar's numbers away")
    func numbersStay() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.meetings.numbers.hold()
        let refresh = Task { await rig.model.refresh() }
        await rig.meetings.numbers.held.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 8)
        await refresh.value
        #expect(rig.model.sidebarCount(of: .all) == 3)
        #expect(rig.model.sidebarCount(of: .meetings) == 2)
    }

    @Test("a source that is turned off takes its rows with it, and nothing waits for it")
    func sourceTurnedOff() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        await rig.refreshLate(holding: 2, calls: 6)
        try #require(rig.model.rows.count == 3)
        await rig.meetings.gate.held.wait(atLeast: 1)
        rig.box.sources = [rig.dictation]
        await rig.library.refreshSources()
        await rig.model.refresh()
        #expect(rig.model.rows.map(\.id) == [LateRig.spoken])
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test("a source that was turned off while Notes was away takes its rows with it, and nothing is said to be missing")
    func turnedOffWhileAway() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        #expect(rig.model.rows.count == 3)
        rig.meetings.inner.behavior = .throwsError
        rig.box.sources = [rig.dictation]
        let section = Task { await rig.model.run() }
        await waitForObserved("the list read again") { rig.model.rows.map(\.id) == [LateRig.spoken] }
        section.cancel()
        #expect(rig.model.lateNotice == nil)
        #expect(rig.meetings.reads.count == 1)
    }

    @Test("a note deleted here does not come back with the rows of a late source")
    func deletedNote() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.model.remove([LateRig.second])
        await rig.refreshLate(holding: 2, calls: 6)
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken])
        #expect(rig.model.total == 2)
    }

    @Test("a copy in Notes does not say its source is off while the source is only late")
    func keptCopyWhileLate() async throws {
        let started = Fixtures.epoch.addingTimeInterval(-60)
        let rig = LateRig(
            dictations: 0,
            overlays: [Fixtures.overlay(1, LateRig.first.key, layer: "notes", startedAt: started)])
        defer { rig.end() }
        await rig.refreshLate(holding: 2, calls: 2)
        #expect(rig.model.rows.isEmpty)
        #expect(rig.model.screen == .loading)
    }

    @Test("a search says nothing was found only when every source answered")
    func searchWaits() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.meetings.gate.hold(next: 2)
        rig.model.searchText = "budget"
        let search = Task { await rig.model.runSearch() }
        await rig.meetings.reads.wait(atLeast: 2)
        await rig.expire(.milliseconds(150), calls: 6)
        await search.value
        try #require(rig.model.screen == .loading)
        #expect(rig.model.rows.isEmpty)

        await rig.meetings.gate.held.wait(atLeast: 1)
        rig.meetings.gate.release()
        #expect(await waitForObserved("the next read") { rig.model.screen == .list })
        #expect(rig.model.rows.map(\.id) == [LateRig.first])
    }

    @Test("a source that never answers is read a few times and then left, and nothing claims there are no notes")
    func silentSource() async throws {
        let rig = LateRig(dictations: 0)
        defer { rig.end() }
        rig.meetings.gate.hold(next: 10)
        rig.model.searchText = "budget"
        let search = Task { await rig.model.runSearch() }
        await rig.meetings.reads.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 2)
        await search.value
        try #require(rig.model.screen == .loading)
        await rig.expire(.milliseconds(600), calls: 3)
        await rig.expire(.seconds(2), calls: 4)
        await rig.expire(.seconds(5), calls: 5)
        #expect(await waitForObserved("the next read") { rig.model.loadState == .loaded })
        #expect(rig.model.screen == .list)
        #expect(rig.model.rows.isEmpty)
        #expect(rig.model.statusRight.isEmpty)
        #expect(rig.meetings.reads.count == 3)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test("rows on screen stay after the last read of a source that never answers, and it is not asked again")
    func silentSourceKeepsRows() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        let shown = rig.model.pageToken
        await rig.refreshLate(holding: 10, calls: 6)
        try #require(rig.model.rows.count == 3)
        // Each call that follows: the late source's own, and the sidebar's numbers.
        await rig.expire(.milliseconds(600), calls: 9)
        await rig.expire(.seconds(2), calls: 12)
        await rig.expire(.seconds(5), calls: 15)
        #expect(await waitForObserved("the last read") { rig.model.pageToken == shown + 4 })
        await rig.clock.waitForSleepCalls(17)
        await rig.clock.waitForCancelledSleeps(13)
        #expect(rig.model.screen == .list)
        #expect(rig.model.statusLine == nil)
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken, LateRig.second])
        #expect(rig.model.explorer.selection == LateRig.first)
        #expect(rig.model.sidebarCount(of: .all) == 3)
        #expect(rig.meetings.reads.count == 4)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test("a source that throws is not read again, and its rows stay")
    func failingSource() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.meetings.inner.behavior = .throwsError
        await rig.model.refresh()
        #expect(rig.model.rows.map(\.id) == [LateRig.first, LateRig.spoken, LateRig.second])
        #expect(rig.meetings.reads.count == 2)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test("a next page gives a slow source the time it needs, and no row is left out")
    func slowPage() async {
        let rig = LateRig(dictations: 0, meetings: 4, pageSize: 2)
        defer { rig.end() }
        await rig.model.refresh()
        let page = await rig.heldPage(sleepCalls: 5)
        rig.clock.advance(by: .milliseconds(1999))
        #expect(rig.clock.sleeperCount == 1)
        rig.meetings.gate.release()
        await page.value
        #expect(rig.listed == ["m1", "m2", "m3", "m4"])
        #expect(rig.model.total == 4)
        #expect(!rig.model.hasMore)
    }

    @Test("a next page that does not come in time moves neither the cursor nor the count")
    func latePage() async {
        let rig = LateRig(dictations: 0, meetings: 4, pageSize: 2)
        defer { rig.end() }
        await rig.model.refresh()
        let page = await rig.heldPage(sleepCalls: 5)
        rig.clock.advance(by: .seconds(2))
        await page.value
        #expect(rig.listed == ["m1", "m2"])
        #expect(rig.model.total == 4)
        #expect(rig.model.hasMore)
        await rig.model.loadMore()
        #expect(rig.listed == ["m1", "m2", "m3", "m4"])
    }

    @Test("a source that was silent from the start does not stop the pages of the others")
    func silentSourcePaging() async {
        let rig = LateRig(dictations: 4, pageSize: 2)
        defer { rig.end() }
        rig.meetings.inner.behavior = .throwsError
        await rig.model.refresh()
        await rig.model.loadMore()
        #expect(rig.listed == ["d1", "d2", "d3", "d4"])
    }

    @Test("a page still being read for an old listing does not hold up the pages of the new one")
    func oldPageDoesNotBlock() async {
        let rig = LateRig(dictations: 0, meetings: 4, pageSize: 2)
        defer { rig.end() }
        await rig.model.refresh()
        let old = await rig.heldPage(sleepCalls: 5)
        await rig.model.refresh()
        await rig.model.loadMore()
        #expect(rig.listed == ["m1", "m2", "m3", "m4"])
        rig.meetings.gate.release()
        await old.value
        #expect(rig.listed == ["m1", "m2", "m3", "m4"])
    }

    @Test("a read that was too late is cancelled, so the source can stop reading")
    func lateReadIsCancelled() async {
        let rig = LateRig()
        defer { rig.end() }
        rig.meetings.gate.hold()
        let first = Task { await rig.model.refresh() }
        await rig.meetings.gate.held.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 2)
        await first.value
        await rig.expire(.milliseconds(600), calls: 5)
        await rig.meetings.gate.abandoned.wait(atLeast: 1)
    }

    @Test("a wait under half a second is not said at all")
    func shortWait() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        let shown = rig.model.pageToken
        await rig.refreshLate(holding: 2, calls: 6)
        await rig.quiet.waitForSleepers(1)
        rig.quiet.advance(by: LateSources.quiet - .milliseconds(1))
        #expect(rig.model.lateNotice == nil)
        #expect(rig.quiet.sleeperCount == 1)
        rig.meetings.gate.release()
        #expect(await waitForObserved("the answer") { rig.model.pageToken == shown + 2 })
        rig.quiet.advance(by: .seconds(1))
        #expect(rig.model.lateNotice == nil)
        #expect(rig.quiet.sleeperCount == 0)
    }

    @Test("beside an empty list that was not read there is no note to pick")
    func nothingToPick() async {
        let rig = LateRig(dictations: 0)
        defer { rig.end() }
        rig.meetings.inner.behavior = .throwsError
        await rig.model.refresh()
        #expect(rig.model.screen == .list)
        #expect(!rig.model.offersSelection)
        rig.meetings.inner.behavior = .answers
        await rig.model.refresh()
        #expect(rig.model.offersSelection)
    }

    @Test("a recording plugin that is on and does not answer is not said to be off")
    func silentIsNotOff() async {
        let rig = LateRig()
        defer { rig.end() }
        rig.box.sources = [rig.meetings]
        await rig.library.refreshSources()
        rig.meetings.inner.behavior = .throwsError
        await rig.model.refresh()
        #expect(!rig.model.recordingOff)
        #expect(rig.model.statusLine == nil)
    }

    @Test("under the rows it says it is still loading, then that some notes could not be read")
    func notices() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        #expect(rig.model.lateNotice == nil)
        await rig.refreshLate(holding: 10, calls: 6)
        await rig.saidAfterAWhile()
        #expect(rig.model.lateNotice == .reading(searching: false))
        #expect(rig.model.lateAnnouncement() == "Still loading…")
        #expect(rig.model.lateAnnouncement() == nil)
        await rig.expire(.milliseconds(600), calls: 9)
        await rig.expire(.seconds(2), calls: 12)
        await rig.expire(.seconds(5), calls: 15)
        #expect(await waitForObserved("the reads given up") { rig.model.lateNotice == .missing })
        #expect(rig.model.lateAnnouncement() == "Couldn’t read some of your notes.")
        #expect(rig.model.lateAnnouncement() == nil)
    }

    @Test("a source that threw is said to be missing, and no longer once it answers")
    func missingSource() async {
        let rig = LateRig()
        defer { rig.end() }
        rig.meetings.inner.behavior = .throwsError
        await rig.model.refresh()
        #expect(rig.model.lateNotice == .missing)
        rig.meetings.inner.behavior = .answers
        await rig.model.refresh()
        #expect(rig.model.lateNotice == nil)
    }

    @Test("a search with nothing to show yet says so where the status bar said it opens the notes")
    func stillSearching() async {
        let rig = LateRig(dictations: 0)
        defer { rig.end() }
        rig.meetings.gate.hold(next: 2)
        rig.model.searchText = "Budget"
        let search = Task { await rig.model.runSearch() }
        await rig.meetings.gate.held.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 2)
        await search.value
        await rig.saidAfterAWhile()
        #expect(rig.model.statusLine?.text == "Still searching…")
    }

    @Test("the palette over the list says it is still searching before the list says anything")
    func paletteDoesNotWaitToSayIt() async {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        await rig.refreshLate(holding: 2, calls: 6)
        rig.model.showPalette()
        #expect(rig.model.lateNotice == nil)
        #expect(rig.model.paletteNotice == .reading(searching: false))
    }

    @Test("the palette over Start waits for a late source instead of saying nothing matches")
    func everyNotePalette() async {
        let rig = LateRig()
        defer { rig.end() }
        rig.meetings.gate.hold()
        let opened = Task { await rig.model.toggleAllNotesPalette() }
        await rig.meetings.gate.held.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 2)
        await waitForObserved("the palette is up") { rig.model.palette != nil }
        #expect(rig.model.paletteNotice == .reading(searching: true))
        rig.meetings.gate.release()
        await opened.value
        #expect(rig.model.paletteNotice == nil)
        #expect(rig.model.palette?.everyNote?.map(\.id) == [LateRig.first, LateRig.spoken, LateRig.second])
    }

    @Test("a new search ends the reading of the old one")
    func newQueryEndsTheOld() async throws {
        let rig = LateRig()
        defer { rig.end() }
        rig.meetings.gate.hold()
        rig.model.searchText = "budget"
        let search = Task { await rig.model.runSearch() }
        await rig.meetings.reads.wait(atLeast: 1)
        await rig.expire(.milliseconds(150), calls: 2)
        await search.value
        try #require(rig.model.screen == .loading)
        await rig.meetings.gate.held.wait(atLeast: 1)

        rig.model.searchText = "invoice"
        await rig.model.runSearch()
        #expect(rig.model.screen == .noResults("invoice"))
        rig.meetings.gate.release()
        #expect(rig.meetings.reads.count == 2)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test("a search read whose caller was cancelled shows no empty answer and is read by the list itself")
    func cancelledCaller() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.meetings.gate.hold()
        rig.model.searchText = "budget"
        let typing = Task { await rig.model.runSearch() }
        await rig.meetings.gate.held.wait(atLeast: 1)
        typing.cancel()
        await typing.value
        try #require(rig.model.rows.count == 3)
        #expect(rig.model.screen == .list)

        // The read goes on, and the list that reads by itself joins it.
        rig.meetings.gate.release()
        #expect(await waitForObserved("the next read") { rig.model.rows.map(\.id) == [LateRig.first] })
        #expect(rig.meetings.reads.count == 2)
    }

    @Test("a read for another search does not join the read of the one before, which is ended")
    func changedSearchDoesNotJoin() async throws {
        let rig = LateRig()
        defer { rig.end() }
        await rig.model.refresh()
        rig.meetings.gate.hold()
        rig.model.searchText = "budget"
        let typing = Task { await rig.model.runSearch() }
        await rig.meetings.gate.held.wait(atLeast: 1)
        typing.cancel()
        await typing.value

        rig.model.searchText = "planning"
        await rig.model.runSearch()
        #expect(await rig.meetings.gate.abandoned.wait(atLeast: 1))
        #expect(rig.model.rows.map(\.id) == [LateRig.second])
        #expect(rig.meetings.reads.count == 3)
    }
}
