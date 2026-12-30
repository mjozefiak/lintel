import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

extension SourceStatesRig {
    /// The read of `source` that runs has been let answer and the library has heard it.
    fileprivate func answered(_ source: StepSource) async {
        let version = await library.version
        source.answer()
        await library.nextUpdate(after: version)
    }

    /// `source` changes and is asked again. Nothing has to be put on screen for this.
    fileprivate func changeAndAsk(_ source: StepSource) async {
        let reads = source.reads.count
        change(source)
        await source.reads.wait(atLeast: reads + 1)
    }

    fileprivate func search(_ text: String) -> Task<Void, Never> {
        model.searchText = text
        return Task { await model.runSearch() }
    }
}

@MainActor
@Suite("Notes list: one wish at a time", .timeLimit(.minutes(1)))
struct NotesOneWishTests {
    @Test("a click while a search is still waited for does not end the search's reads, nor the search the click's")
    func twoRefreshesAtOnceEnd() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        await rig.model.setCollection(.meetings)
        rig.meetings.holdsList = true
        let reads = rig.meetings.reads.count

        // "All notes" is clicked, and the field's pause ends before the list of the click is there.
        let click = Task { await rig.model.setCollection(.all) }
        await rig.meetings.reads.wait(atLeast: reads + 1)
        let search = rig.search("Note")
        await rig.meetings.reads.wait(atLeast: reads + 2)
        await click.value
        await rig.passBudget()
        await search.value

        #expect(rig.model.loadState == .loaded)
        #expect(rig.listed == ["d1", "v1", "d2", "d3"])
        // One read for the click and one for the search: none was started again.
        #expect(rig.meetings.reads.count == reads + 2)
        await rig.answered(rig.meetings)
        await rig.shows("m1")
        #expect(rig.meetings.reads.count == reads + 2)
    }

    @Test("two sources that change in turns, each within its budget, do not keep a new list from being shown")
    func alternatingSourcesDoNotMoveTheDeadline() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        rig.dictation.holdsList = true
        rig.meetings.holdsList = true
        let dictation = rig.dictation.reads.count
        let meetings = rig.meetings.reads.count
        let search = rig.search("Note")
        await rig.dictation.reads.wait(atLeast: dictation + 1)
        await rig.meetings.reads.wait(atLeast: meetings + 1)

        // Dictation answers and changes again at 100 ms, meetings at 120 ms: one of them is always within its budget.
        rig.clock.advance(by: .milliseconds(100))
        await rig.answered(rig.dictation)
        await rig.changeAndAsk(rig.dictation)
        rig.clock.advance(by: .milliseconds(20))
        await rig.answered(rig.meetings)
        await rig.changeAndAsk(rig.meetings)
        rig.clock.advance(by: .milliseconds(30))
        await search.value

        // 150 ms after the search was asked for, it is what the screen shows.
        #expect(rig.model.late.shows(rig.model.searchQuery, .all))
        #expect(rig.model.loadState == .loaded)
        #expect(rig.listed == ["v1"])
    }

    @Test("typed words, the tab and the selection stay while sources are late, and switching off ends the reads")
    func typedWordsStayAndOffEndsTheReads() async throws {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        let id = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.select(row: id)
        await rig.model.loadPreview(id)
        let document = try #require(rig.model.documents[id])
        let pad = MyNotesPad(text: "typed words", session: nil)
        document.myNotes = pad
        document.showsMine = true

        rig.meetings.holdsList = true
        rig.voice.holdsList = true
        await rig.changeAndAsk(rig.meetings)
        await rig.changeAndAsk(rig.voice)
        let refresh = Task { await rig.model.refresh() }
        rig.dictation.remove("d2")
        rig.change(rig.dictation)
        await rig.passBudget()
        await refresh.value
        await rig.drops("d2")
        #expect(rig.model.documents[id] === document)
        #expect(document.myNotes === pad)
        #expect(pad.text == "typed words")
        #expect(document.showsMine)

        // The late source answers: its row and the selection are back.
        await rig.answered(rig.meetings)
        await rig.shows("m1")
        await waitForObserved("the selection to come back") { rig.model.explorer.selection == id }
        #expect(document.myNotes === pad)

        await rig.model.stopReading()
        let reads = [rig.dictation, rig.meetings, rig.voice].map(\.reads.count)
        rig.change(rig.dictation)
        rig.clock.advance(by: .seconds(10))
        #expect([rig.dictation, rig.meetings, rig.voice].map(\.reads.count) == reads)
        #expect(await rig.library.readingCount == 0)

        rig.meetings.holdsList = false
        rig.voice.holdsList = false
        await rig.model.resumeReading()
        await rig.model.refresh()
        await waitForObserved("the whole list") { rig.listed == ["d1", "m1", "v1", "m2", "d3"] }
        #expect(document.myNotes === pad)
        #expect(pad.text == "typed words")
    }

    @Test("who waits for a list leaves as soon as another one is asked for, also when no read is ended for it")
    func anOlderCallerLeavesAtOnce() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        for source in [rig.dictation, rig.meetings, rig.voice] { source.holdsList = true }
        let reads = rig.voice.reads.count
        let first = Task { await rig.model.refresh() }
        await rig.voice.reads.wait(atLeast: reads + 1)
        // The same search and every read still running: nothing is ended and nothing answers.
        let second = Task { await rig.model.refresh() }
        await first.value
        await rig.passBudget()
        await second.value
        #expect(rig.voice.reads.count == reads + 1)
    }

    @Test("a wish that is not the newest starts and ends no read")
    func anOlderNumberDoesNothing() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        for source in [rig.dictation, rig.meetings, rig.voice] { source.holdsList = true }
        let library = rig.library
        let newer = TextNormalizer.query("note")
        await library.begin(wish: 5, matching: newer, limit: 20, collection: nil, numbers: ChangeNumbers())
        await rig.voice.reads.wait(atLeast: 1)
        await rig.meetings.reads.wait(atLeast: 1)
        await rig.dictation.reads.wait(atLeast: 1)

        await library.begin(wish: 4, matching: nil, limit: 20, collection: nil, numbers: ChangeNumbers())
        await library.ensure(wish: 4, matching: nil, limit: 20, collection: nil, numbers: ChangeNumbers())
        _ = await library.list(
            matching: nil, after: nil, limit: 20, keeping: true, waits: false, wish: 4)
        #expect(await library.ready(wish: 4, collection: nil) == false)
        #expect(await library.readingCount == 3)
        #expect([rig.dictation, rig.meetings, rig.voice].map(\.reads.count) == [1, 1, 1])
    }

    @Test("rows of a changed source leave one budget after the change, also when another list is asked for meanwhile")
    func rowsLeaveOnTimeWhileAnotherListIsWaitedFor() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        for source in [rig.dictation, rig.meetings, rig.voice] { source.holdsList = true }
        rig.voice.remove("v1")
        await rig.changeAndAsk(rig.voice)
        rig.quiet.advance(by: .milliseconds(100))
        #expect(rig.listed.contains("v1"))

        let search = rig.search("Note")
        await rig.dictation.reads.wait(atLeast: 2)
        await rig.quiet.waitForSleepers(1)
        rig.quiet.advance(by: .milliseconds(50))
        await rig.drops("v1")
        #expect(rig.listed == ["d1", "m1", "d2", "m2", "d3"])
        await rig.passBudget()
        await search.value
    }

    @Test("a read of a note that began before a change decides nothing, also when it fails")
    func anOldReadDecidesNothing() async throws {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        let id = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.open(id)
        await rig.model.loadContent(id)
        let document = try #require(rig.model.documents[id])

        // The list does not answer either, so nothing but the read itself can ask again.
        rig.meetings.holdsList = true
        rig.meetings.holdsContent = true
        let reads = rig.meetings.contentReads.count
        rig.change(rig.meetings)
        await rig.meetings.contentReads.wait(atLeast: reads + 1)
        let token = rig.model.pageToken
        await rig.changeAndAsk(rig.meetings)
        // The change is dealt with to its end before the old read answers, so it starts no read of its own.
        await waitForObserved("the list after the second change") { rig.model.pageToken > token }
        for _ in 0..<10 { await Task.yield() }
        rig.meetings.failsContent = true
        rig.meetings.answerContent()
        await rig.meetings.contentReads.wait(atLeast: reads + 2)
        rig.meetings.failsContent = false
        rig.meetings.answerContent()

        await waitForObserved("the text to be there") { document.content != nil }
        #expect(rig.model.documents[id] === document)
        #expect(document.phase == .loaded)
    }

    @Test("a read of a note that another one replaced writes nothing, wherever it was held")
    func aReplacedReadWritesNothing() async throws {
        let held = Mutex<LintelTestSupport.Latch?>(nil)
        let entered = LintelTestSupport.CountLatch()
        let left = LintelTestSupport.CountLatch()
        let rig = SourceStatesRig(heads: { _ in
            let latch = held.withLock { held in
                defer { held = nil }
                return held
            }
            if let latch {
                entered.increment()
                // Also a read that was replaced, and so cancelled, stays here until the test lets it on.
                await Task.detached { await latch.wait() }.value
                left.increment()
            }
            return []
        })
        defer { rig.end() }
        await rig.start()
        let key = Fixtures.key("meetings", "m1")
        let id = NoteItemID.live(key)
        rig.model.open(id)
        await rig.model.loadContent(id)
        let document = try #require(rig.model.documents[id])

        let latch = LintelTestSupport.Latch()
        held.withLock { $0 = latch }
        let older = Task { await rig.model.loadContent(id) }
        await entered.wait(atLeast: 1)
        let summary = try #require(rig.meetings.inner.contents[key]).summary
        rig.meetings.inner.contents[key] = NoteContent(
            summary: summary,
            layers: [NoteLayer(id: "transcript", author: .stt, markdown: "New words.", version: "2")],
            speakers: [], details: [])
        await rig.model.loadContent(id)
        await older.value
        latch.open()
        await left.wait(atLeast: 1)
        // The replaced read goes on to its end on the main actor.
        for _ in 0..<10 { await Task.yield() }

        #expect(document.selectedLayer?.markdown == "New words.")
    }

    @Test("a deleted note leaves the full window one budget after the first change, however many follow")
    func changesDoNotMoveTheDeadlineOfAnOpenNote() async {
        let rig = SourceStatesRig()
        defer { rig.end() }
        await rig.start()
        let id = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.open(id)
        await rig.model.loadContent(id)
        #expect(rig.model.documents[id]?.content != nil)

        rig.meetings.holdsContent = true
        rig.meetings.remove("m1")
        let reads = rig.meetings.contentReads.count
        rig.change(rig.meetings)
        await rig.meetings.contentReads.wait(atLeast: reads + 1)
        for _ in 0..<3 {
            await rig.changeAndAsk(rig.meetings)
            rig.quiet.advance(by: .milliseconds(40))
        }
        rig.quiet.advance(by: .milliseconds(30))

        await waitForObserved("the old text to leave") { rig.model.documents[id]?.content == nil }
        // The changes did not start a read each: the one that ran, then the one that follows it.
        #expect(rig.meetings.contentReads.count <= reads + 2)
    }
}
