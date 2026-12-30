import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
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
