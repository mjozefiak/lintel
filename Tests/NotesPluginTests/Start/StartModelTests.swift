import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

@MainActor
@Suite("Start: the model")
struct StartModelTests {
    @Test func aFailingSourceLeavesTheOthers() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("m", secondsAgo: 3_600)])
        let voice = ScriptedNoteSource("voicenotes")
        voice.behavior = .throwsError
        let model = StartFixtures.model([meetings, voice])
        await model.load()
        #expect(model.meetings.titles == ["m"])
        #expect(!model.meetings.isFailed)
        #expect(model.recent.ids == ["m"])
        #expect(model.recent.isFailed)
    }

    @Test func tryAgainReadsOnlyThatBlock() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("m", secondsAgo: 3_600)])
        let dictations = ScriptedNoteSource("dictation")
        meetings.behavior = .throwsError
        let model = StartFixtures.model([meetings, dictations])
        await model.load()
        #expect(model.meetings.isFailed)
        #expect(model.recent.isFailed)

        meetings.behavior = .answers
        let others = dictations.listCalls
        await model.retry(.meetings)
        #expect(model.meetings.titles == ["m"])
        #expect(!model.meetings.isFailed)
        // The meetings block asks only the meetings source, and the other block keeps what it had.
        #expect(dictations.listCalls == others)
        #expect(model.recent.isFailed)
    }

    @Test func theSidebarCountsLoadWhileStartIsShown() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 60)])
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([meetings])), pasteboard: RecordingPasteboard(),
                saver: ScriptedSaver(), sourceSetChanges: { AsyncStream { _ in } }))
        let running = Task { await workspace.runCounts() }
        defer { running.cancel() }
        #expect(await waitForObserved("the first count") { workspace.explorer.counts.all == 1 })
        #expect(workspace.sidebarRows.map(\.collection).contains(.meetings))

        meetings.items += [StartFixtures.meeting("b", secondsAgo: 30)]
        meetings.signalChange()
        #expect(await waitForObserved("the count after a change") { workspace.explorer.counts.all == 2 })
        // Only the numbers: the list of the Notes section is left to the section.
        #expect(workspace.rows.isEmpty)
    }
}
