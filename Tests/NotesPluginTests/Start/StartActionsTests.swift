import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The waiting actions on Start (spec `2026-12-23-start-screen`, "The screen", 1–4): what is listed, what the heading
/// may say, where a click leads, and that nothing on Start changes an action.
@MainActor
@Suite("Start: waiting actions", .serialized)
struct StartActionsTests {
    private typealias Cards = StartActionFixtures

    private final class Routes {
        var offered: [WorkspaceRoute] = []
        var notes: [NoteKey] = []
    }

    private func meetings(_ ids: [String]) -> ScriptedNoteSource {
        ScriptedNoteSource(
            "meetings",
            items: ids.enumerated().map {
                StartFixtures.meeting($1, secondsAgo: Double($0 + 1) * 3_600, title: "Meeting \($1)")
            })
    }

    private func view(
        _ model: StartModel, routes: Routes = Routes(), handled: Bool = false
    ) -> (StartView, NotesWorkspaceModel) {
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: model.environment.library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { $0.finish() } }))
        let host = StartHost(
            openNote: {
                routes.notes.append($0)
                return true
            },
            openRoute: {
                routes.offered.append($0)
                return handled
            })
        let recording = StartRecording(recorder: { nil })
        return (StartView(model: model, workspace: workspace, recording: recording, host: host), workspace)
    }

    // MARK: What waits

    /// Every state is decided on purpose: a new one does not compile here until it is.
    @Test func everyStateIsDecided() {
        let states: [ActionState] = [
            .ready, .needsYou, .holding(until: StartFixtures.now), .running, Cards.done, .dismissed,
            .failed(.offline), .unknownOutcome, .notConnected, .signInExpired,
        ]
        for state in states {
            let expected =
                switch state {
                case .ready, .needsYou, .failed, .unknownOutcome, .notConnected, .signInExpired: true
                case .holding, .running, .done, .dismissed: false
                }
            #expect(StartActions.waits(Cards.item("x", state: state)) == expected, "\(state)")
        }
        let manual = ActionItem.manual(
            key: ActionKey(pluginID: "meetings", id: "m"), noteKey: Fixtures.key("meetings", "a"), kind: .record,
            connectorID: ConnectorID(rawValue: "crm"), title: "m", fields: [], layout: .native(.record),
            viaLine: "", revision: "1", state: .ready, createdAt: StartFixtures.now)
        #expect(!StartActions.waits(manual))
    }

    @Test func threeAreListedAndTheHeadingCountsAll() async {
        let source = ScriptedStartActions((1...7).map { Cards.item("card \($0)") })
        let model = StartFixtures.model([meetings(["a"])], actions: [source])
        await model.load()
        #expect(model.listedActions.map(\.key.id) == ["card 1", "card 2", "card 3"])
        #expect(model.heading == "7 actions to review")
        #expect(model.subheading == model.date)
        #expect(!model.isAllReviewed)
    }

    /// Cards that all ask (those of a model other than Claude) are to review: Start never calls that all done.
    @Test func cardsThatAllAskAreNeverAllReviewed() async {
        let source = ScriptedStartActions((1...2).map { Cards.item("card \($0)", state: .needsYou) })
        let model = StartFixtures.model([], actions: [source])
        await model.load()
        #expect(model.heading == "2 actions to review")
        #expect(!model.isAllReviewed)
    }

    @Test func pagesOfFinishedCardsAreReadThrough() async {
        let finished = (1...45).map { Cards.item("done \($0)", state: Cards.done) }
        let source = ScriptedStartActions(finished + [Cards.item("late"), Cards.item("later")])
        let model = StartFixtures.model([], actions: [source])
        await model.load()
        #expect(model.listedActions.map(\.key.id) == ["late", "later"])
        #expect(!model.isAllReviewed)
        #expect(source.pages >= 3)

        // With nothing but finished cards the reading ends, and all is reviewed.
        let reviewed = StartFixtures.model([], actions: [ScriptedStartActions(finished)])
        await reviewed.load()
        #expect(reviewed.listedActions.isEmpty)
        #expect(reviewed.isAllReviewed)
        #expect(reviewed.heading == "All reviewed")
        #expect(reviewed.subheading == reviewed.date)
    }

    /// A store that is locked counts 0: only an inbox that answered may say that nothing waits.
    @Test func aLockedStoreNeverReadsAllReviewed() async {
        let source = ScriptedStartActions([Cards.item("a")], fails: true)
        let model = StartFixtures.model([meetings(["a"])], actions: [source])
        await model.load()
        #expect(model.actions.isFailed)
        #expect(!model.isAllReviewed)
        #expect(model.heading == model.date)
        #expect(model.subheading == nil)

        source.set(fails: false)
        await model.retry(.actions)
        #expect(model.heading == "1 actions to review")
        #expect(model.listedActions.map(\.key.id) == ["a"])
    }

    @Test func whenNobodyLooksItNeverSaysAllReviewed() async {
        let quiet = StartFixtures.model([], actions: [ScriptedStartActions(looks: false)])
        await quiet.load()
        #expect(!quiet.isAllReviewed)
        #expect(quiet.heading == quiet.date)

        // One source of two that does not look is enough.
        let mixed = StartFixtures.model(
            [], actions: [ScriptedStartActions(), ScriptedStartActions(looks: false)])
        await mixed.load()
        #expect(!mixed.isAllReviewed)

        // What was found before still waits, and is counted.
        let found = StartFixtures.model([], actions: [ScriptedStartActions([Cards.item("a")], looks: false)])
        await found.load()
        #expect(found.heading == "1 actions to review")
    }

    @Test func withoutASourceStartIsAsBefore() async {
        let model = StartFixtures.model([meetings(["a"])])
        await model.load()
        #expect(model.actions == .ready(nil))
        #expect(model.heading == model.date)
        #expect(!model.isAllReviewed)
        #expect(model.recent.ids == ["a"])
    }

    @Test func aChangeOfTheActionsIsRead() async {
        let source = ScriptedStartActions([Cards.item("a")])
        let notes = meetings(["a"])
        let model = StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: SourceBox([notes])), sourceSetChanges: { AsyncStream { _ in } },
                actionSources: { [source] }, now: { StartFixtures.now }, calendar: StartFixtures.calendar,
                locale: Locale(identifier: "en_US"), clock: ManualClock()))
        let running = Task { await model.run() }
        defer { running.cancel() }
        #expect(await waitForObserved("the first read") { model.listedActions.count == 1 })
        source.set([Cards.item("a", state: Cards.done)])
        source.signalChange()
        #expect(await waitForObserved("the read after a change") { model.isAllReviewed })
        // The meeting is a last note again once nothing of it waits.
        #expect(await waitForObserved("the last notes") { model.recent.ids == ["a"] })
    }

    // MARK: Meetings and notes

    @Test func aMeetingFiltersTheList() async {
        let source = ScriptedStartActions(
            (1...3).map { Cards.item("a\($0)", meeting: "a") } + (1...4).map { Cards.item("b\($0)", meeting: "b") })
        let model = StartFixtures.model([meetings(["a", "b", "c"])], actions: [source])
        await model.load()
        let a = Fixtures.key("meetings", "a")
        let b = Fixtures.key("meetings", "b")
        #expect(model.meetings.value?.map(\.waiting.count) == [0, 4, 3])

        // Without waiting actions the meeting is no filter: its note opens.
        #expect(!model.filterActions(to: Fixtures.key("meetings", "c")))
        #expect(model.filter == nil)

        #expect(model.filterActions(to: b))
        #expect(model.listedActions.map(\.key.id) == ["b1", "b2", "b3", "b4"])
        #expect(model.filtered?.title == "Meeting b")
        model.showAllActions()
        #expect(model.listedActions.map(\.key.id) == ["a1", "a2", "a3"])

        // Reviewed while filtered: the column goes back to what waits.
        #expect(model.filterActions(to: a))
        source.set((1...4).map { Cards.item("b\($0)", meeting: "b") })
        await model.load()
        #expect(model.filter == nil)
        #expect(model.listedActions.map(\.key.id) == ["b1", "b2", "b3"])
    }

    @Test func notesWithWaitingActionsAreLeftOut() async {
        let source = ScriptedStartActions([
            Cards.item("x", meeting: "a"), Cards.item("y", meeting: "c", state: .dismissed),
        ])
        let model = StartFixtures.model([meetings(["a", "b", "c", "d", "e"])], actions: [source])
        await model.load()
        #expect(model.recent.ids == ["b", "c", "d"])
        #expect(model.recentLeftOut)

        // Every note waits: the list is empty without saying that there are no notes, and it is not the first day.
        let all = StartFixtures.model([meetings(["a"])], actions: [source])
        await all.load()
        #expect(all.recent == .ready([]))
        #expect(all.recentLeftOut)
        #expect(!all.isFirstDay)
        let (view, _) = view(all)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(!window.texts.contains("No notes yet."))
        #expect(!window.texts.contains("Last notes"))
    }

    // MARK: Clicks

    @Test func everyClickHasItsRoute() async throws {
        let item = Cards.item("Email the price list", meeting: "a")
        for handled in [false, true] {
            let routes = Routes()
            let model = StartFixtures.model([meetings(["a", "b"])], actions: [ScriptedStartActions([item])])
            await model.load()
            let (view, _) = view(model, routes: routes, handled: handled)
            let window = StartWindow(view)
            defer { window.close() }

            try #require(window.button(containing: "Email the price list")).press()
            #expect(routes.offered == [.showActions(item.key)])
            // Only while no section takes the route does the note of that action open, and only that one.
            #expect(routes.notes == (handled ? [] : [item.noteKey]))
        }
    }

    @Test func aMeetingOnTheLineFiltersByItsPress() async throws {
        let routes = Routes()
        let source = ScriptedStartActions([
            Cards.item("Of the first", meeting: "a"), Cards.item("Of the second", meeting: "b"),
        ])
        let model = StartFixtures.model([meetings(["a", "b", "c"])], actions: [source])
        await model.load()
        let (view, _) = view(model, routes: routes)
        let window = StartWindow(view)
        defer { window.close() }

        try #require(window.button(containing: "Meeting b,")).press()
        #expect(model.filter == Fixtures.key("meetings", "b"))
        #expect(routes.notes.isEmpty)
        #expect(window.texts.contains("From the meeting: Meeting b"))
        #expect(window.button(containing: "Of the first") == nil)

        try #require(window.button(containing: "Show all")).press()
        #expect(model.filter == nil)
        #expect(window.button(containing: "Of the first") != nil)

        // Without waiting actions the meeting opens its note, as before.
        try #require(window.button(containing: "Meeting c,")).press()
        #expect(routes.notes == [Fixtures.key("meetings", "c")])
    }

    // MARK: The way to all actions

    /// "Show all actions" is what VoiceOver calls the way to the inbox; the filter's button is "Show all" alone.
    private static let inboxName = "Show all actions"

    /// Each test here lists a meeting: without any note Start draws its first day, which has no column of actions.
    private func cards(_ count: Int) -> [ActionItem] {
        (1...count).map { Cards.item("card \($0)") }
    }

    @Test(arguments: [(3, false), (4, true)])
    func showAllStandsOnlyWhileMoreWaitThanAreListed(waiting: Int, offered: Bool) async throws {
        let model = StartFixtures.model([meetings(["a"])], actions: [ScriptedStartActions(cards(waiting))])
        await model.load()
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(model.offersInbox == offered)
        #expect((window.button(containing: Self.inboxName) != nil) == offered)
    }

    @Test func showAllOpensTheListOfAllActionsOnce() async throws {
        let routes = Routes()
        let source = ScriptedStartActions(cards(4))
        let model = StartFixtures.model([meetings(["a"])], actions: [source])
        await model.load()
        let (view, _) = view(model, routes: routes, handled: true)
        let window = StartWindow(view)
        defer { window.close() }
        try #require(window.button(containing: Self.inboxName)).press()
        #expect(routes.offered == [.showActions(nil)])
        #expect(routes.notes.isEmpty)
        #expect(source.changed == [])
    }

    /// The route answers `false` while no source looks for actions: a button there would do nothing.
    @Test func withoutASourceThatLooksThereIsNoShowAll() async {
        let quiet = StartFixtures.model([meetings(["a"])], actions: [ScriptedStartActions(cards(4), looks: false)])
        await quiet.load()
        #expect(!quiet.offersInbox)
        let (view, _) = view(quiet)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.button(containing: Self.inboxName) == nil)

        // One source that looks is enough, as for the inbox itself.
        let mixed = StartFixtures.model(
            [meetings(["a"])], actions: [ScriptedStartActions(cards(4), looks: false), ScriptedStartActions()])
        await mixed.load()
        #expect(mixed.offersInbox)
    }

    @Test func underAFilterShowAllOnlyClearsIt() async throws {
        let routes = Routes()
        let source = ScriptedStartActions(
            (1...4).map { Cards.item("a\($0)", meeting: "a") } + (1...4).map { Cards.item("b\($0)", meeting: "b") })
        let model = StartFixtures.model([meetings(["a", "b"])], actions: [source])
        await model.load()
        #expect(model.filterActions(to: Fixtures.key("meetings", "b")))
        #expect(!model.offersInbox)
        let (view, _) = view(model, routes: routes, handled: true)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.button(containing: Self.inboxName) == nil)

        try #require(window.button(containing: "Show all")).press()
        #expect(model.filter == nil)
        #expect(routes.offered.isEmpty)
        #expect(routes.notes.isEmpty)
        #expect(source.changed == [])
        // Without the filter the same place leads to the list.
        #expect(window.button(containing: Self.inboxName) != nil)
    }

    /// Whatever is pressed on cards without "Open as Draft" (`StartDraftTests` covers that one), no method that changes
    /// or hands over an action is called.
    @Test func startNeverChangesAnAction() async {
        let states: [ActionState] = [.ready, .needsYou, .failed(.offline), .unknownOutcome, .notConnected]
        let source = ScriptedStartActions(
            states.enumerated().map { Cards.item("card \($0.offset)", state: $0.element) })
        let model = StartFixtures.model([meetings(["a", "b"])], actions: [source])
        await model.load()
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        var pressed = 0
        // Twice: pressing a meeting filters the column, which draws other buttons.
        for _ in 0..<2 {
            for button in window.buttons {
                button.press()
                pressed += 1
            }
        }
        await model.retry(.actions)
        #expect(pressed > 5)
        #expect(source.changed == [])
    }

    // MARK: Hidden content

    @Test func hiddenContentMasksActionsAndMeetings() async {
        let source = ScriptedStartActions([
            Cards.item("Salary talk", meeting: "a", recipient: "Ingrid"),
            Cards.item("Other card", meeting: "b"),
        ])
        let model = StartFixtures.model([meetings(["a", "b"])], actions: [source])
        await model.load()
        _ = model.filterActions(to: Fixtures.key("meetings", "a"))
        let (view, workspace) = view(model)
        workspace.toggleHideContent()
        let window = StartWindow(view)
        defer { window.close() }
        let drawn = window.texts
        #expect(drawn.contains(NotesWorkspaceModel.maskedTitle))
        for secret in ["Salary talk", "Ingrid", "Meeting a", "Meeting b"] {
            #expect(!drawn.contains(secret), "\(secret) is read out")
        }
    }
}
