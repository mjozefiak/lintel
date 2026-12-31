import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The first day says "nothing was ever recorded", so it needs to know that: every plugin with notes running, and
/// every source answering with nothing.
@MainActor
@Suite("Start: plugins that are starting or failed")
struct StartSourcesStateTests {
    private final class Shell {
        var state: NoteSourcesState = .starting
    }

    private func meetings() -> ScriptedNoteSource {
        ScriptedNoteSource("meetings", items: [StartFixtures.meeting("m", secondsAgo: 3_600)])
    }

    @Test func whilePluginsStartAnEmptyLintelIsLoadingNotTheFirstDay() async {
        let model = StartFixtures.model([], state: { .starting })
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent == .loading)
        #expect(model.meetings == .loading)
    }

    @Test func whileAnotherPluginStartsWhatIsThereIsShown() async {
        let model = StartFixtures.model([meetings()], state: { .starting })
        await model.load()
        #expect(model.meetings.titles == ["m"])
        #expect(model.recent.ids == ["m"])
        #expect(!model.recent.isFailed)
        #expect(!model.isFirstDay)
    }

    @Test func aFailedPluginIsAnErrorNotTheFirstDay() async {
        let model = StartFixtures.model([], state: { .failed })
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent == .failed([]))
        // Which plugin failed is not said, so meetings that are off stay off rather than "not read".
        #expect(model.meetings == .ready([]))
    }

    /// `complete` only says the plugins run; a library behind one of them may still not open.
    @Test func aSourceThatThrowsWhileEveryPluginRunsIsNotTheFirstDay() async {
        let broken = ScriptedNoteSource("meetings")
        broken.behavior = .throwsError
        let model = StartFixtures.model([broken])
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent.isFailed)
    }

    /// The set of sources was read while the plugins were starting, and the change came while Start was not
    /// listening (a closed window): the next read takes the sources of now.
    @Test func aReadTakesTheSourcesOfNowNotOfTheFirstRead() async {
        let box = SourceBox([])
        let shell = Shell()
        let model = StartFixtures.model(box, state: { shell.state })
        await model.load()
        box.sources = [meetings()]
        shell.state = .complete
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent.ids == ["m"])
    }

    @Test func theEndOfTheStartTurnsLoadingIntoTheFirstDay() async {
        let box = SourceBox([])
        let shell = Shell()
        let (changes, signal) = AsyncStream.makeStream(of: Void.self)
        let model = StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: box), sourceSetChanges: { changes }, sourcesState: { shell.state },
                now: { StartFixtures.now }, calendar: StartFixtures.calendar, locale: Locale(identifier: "en_US"),
                clock: ManualClock()))
        let running = Task { await model.run() }
        defer { running.cancel() }
        #expect(await waitForObserved("the read during the start") { model.meetings == .loading && !model.isFirstDay })

        box.sources = [ScriptedNoteSource("meetings")]
        shell.state = .complete
        signal.yield()
        #expect(await waitForObserved("the first day") { model.isFirstDay })
    }
}
