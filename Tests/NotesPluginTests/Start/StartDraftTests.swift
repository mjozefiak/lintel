import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import NotesPlugin

/// "Open as Draft" on Start (spec `2026-12-23-start-screen`, "The screen", 3): which card has it, what the click hands
/// over, and how long the opened card stays. Every test lists a meeting: without any note Start draws its first day,
/// which has no column of actions.
@MainActor
@Suite("Start: open as draft", .serialized)
struct StartDraftTests {
    private typealias Cards = StartActionFixtures

    private static let buttonName = "Open as Draft"
    private static let sentence = "The draft didn’t open. Nothing was sent. Try again."
    /// The start of the sentence about who has no address, to say that there is none.
    private static let addressWords = "Lintel doesn’t have an address"
    private static let states: [ActionState] = [
        .ready, .needsYou, .holding(until: StartFixtures.now), .running, StartActionFixtures.draftOpened, .dismissed,
        .failed(.offline), .unknownOutcome, .notConnected, .signInExpired,
    ]

    private final class Routes {
        var offered: [WorkspaceRoute] = []
    }

    private final class Today: Sendable {
        private let value = Mutex(StartFixtures.now)
        var date: Date { value.withLock { $0 } }
        func nextDay() { value.withLock { $0 = $0.addingTimeInterval(86_400) } }
    }

    private func meetings(_ ids: [String]) -> ScriptedNoteSource {
        ScriptedNoteSource(
            "meetings",
            items: ids.enumerated().map {
                StartFixtures.meeting($1, secondsAgo: Double($0 + 1) * 3_600, title: "Meeting \($1)")
            })
    }

    private func loaded(_ source: ScriptedStartActions, meetingIDs: [String] = ["a"]) async -> StartModel {
        let model = StartFixtures.model([meetings(meetingIDs)], actions: [source])
        await model.load()
        return model
    }

    private func view(_ model: StartModel, routes: Routes = Routes()) -> (StartView, NotesWorkspaceModel) {
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: model.environment.library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { $0.finish() } }))
        let host = StartHost(openRoute: {
            routes.offered.append($0)
            return true
        })
        let recording = StartRecording(recorder: { nil })
        return (StartView(model: model, workspace: workspace, recording: recording, host: host), workspace)
    }

    /// The click on the listed card `id`, and its answer.
    private func open(_ id: String, _ model: StartModel) async throws {
        let item = try #require(model.listedActions.first { $0.key.id == id })
        let click = try #require(model.openDraft(item))
        await click.value
    }

    private func listed(_ model: StartModel) -> [String] { model.listedActions.map(\.key.id) }

    private func ways(_ model: StartModel) -> [StartActions.Way] {
        model.listedActions.map { model.way(of: $0, hidesContent: false) }
    }

    // MARK: Which card has the button

    @Test func onlyAReadyMailHasIt() {
        let kinds: [ActionKind] = [.mail, .event, .task, .record, .message, .tool]
        for kind in kinds {
            for state in Self.states {
                // Lintel's mail layout for every kind, so the kind alone decides.
                let item = Cards.mail("x", state: state, kind: kind)
                let expected =
                    switch state {
                    case .ready: kind == .mail
                    case .needsYou, .holding, .running, .done, .dismissed, .failed, .unknownOutcome, .notConnected,
                        .signInExpired:
                        false
                    }
                #expect(StartActions.opensDraft(item, hidesContent: false) == expected, "\(kind.rawValue) \(state)")
            }
        }
    }

    @Test func aReadyMailThatCanOnlyBeADraftHasIt() {
        let marek = ActionPerson(name: "Marek", address: "marek@example.com")
        #expect(StartActions.opensDraft(Cards.mail("x"), hidesContent: false))
        #expect(StartActions.opensDraft(Cards.mail("x", to: [Cards.sigrid, marek]), hidesContent: false))
        #expect(StartActions.opensDraft(Cards.mail("x", cc: []), hidesContent: false))
    }

    @Test func anAccountThatCouldSendItTakesTheButtonAway() {
        var item = Cards.mail("x")
        item.accountChoices = [
            ActionAccount(
                id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "me@example.com")
        ]
        #expect(!StartActions.opensDraft(item, hidesContent: false))
    }

    @Test(arguments: [ActionQuestion.Kind.unconfirmedPerson, .missingFile, .unconfirmedSend])
    func aCardThatAsksAnythingHasNone(_ kind: ActionQuestion.Kind) {
        var item = Cards.mail("x")
        item.questions = [ActionQuestion(kind: kind)]
        #expect(!StartActions.opensDraft(item, hidesContent: false))
    }

    /// The mail may be in the Sent folder already, and the warning is on the full card only.
    @Test func aMailThatMayHaveGoneOutBeforeHasNone() {
        var item = Cards.mail("x")
        item.unconfirmedEarlierTry = true
        #expect(!StartActions.opensDraft(item, hidesContent: false))
    }

    /// The card says who by name: a person it could not name is looked at on the full card.
    @Test(arguments: ["", "  "])
    func everybodyInToNeedsAName(_ name: String) {
        let nameless = ActionPerson(name: name, address: "marek@example.com")
        #expect(!StartActions.opensDraft(Cards.mail("x", to: [Cards.sigrid, nameless]), hidesContent: false))
        #expect(!StartActions.opensDraft(Cards.mail("x", to: [nameless]), hidesContent: false))
    }

    @Test func somebodyHasToBeInTo() {
        #expect(!StartActions.opensDraft(Cards.mail("x", to: []), hidesContent: false))
        #expect(!StartActions.opensDraft(Cards.mail("x", to: [], cc: [Cards.sigrid]), hidesContent: false))
        var item = Cards.mail("x")
        item.fields[0].value = .empty
        #expect(!StartActions.opensDraft(item, hidesContent: false))
        item.fields = []
        #expect(!StartActions.opensDraft(item, hidesContent: false))
    }

    @Test func aValueTheDraftWouldNotTakeAsPeopleOrAnAppsOwnFormHasNone() {
        var text = Cards.mail("x", cc: [])
        text.fields[1].value = .text("marek@example.com")
        #expect(!StartActions.opensDraft(text, hidesContent: false))
        var tool = Cards.mail("x")
        tool.layout = .dynamic(toolTitle: "send_email", replacesNative: false)
        #expect(!StartActions.opensDraft(tool, hidesContent: false))
    }

    @Test func hiddenContentLeavesReviewOnly() async {
        #expect(!StartActions.opensDraft(Cards.mail("x"), hidesContent: true))
        let source = ScriptedStartActions([Cards.mail("Email the price list")])
        let model = await loaded(source)
        let (view, workspace) = view(model)
        workspace.toggleHideContent()
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.button(containing: Self.buttonName) == nil)
        #expect(!window.texts.contains("Email the price list"))
    }

    // MARK: Who has no address

    /// What VoiceOver hears of the drawn card of the mail "one".
    private func card(_ window: StartWindow) -> String {
        window.button(containing: "Email, one, ")?.names.joined(separator: "\n") ?? ""
    }

    /// The sentence on the drawn card and, after the title, on its draft button.
    private func expectNote(_ note: String, in window: StartWindow) {
        #expect(card(window).contains(note))
        #expect(window.button(containing: "\(Self.buttonName), one, \(note)") != nil)
    }

    /// A person without an address does not take the button away: the draft is without them, and the card says so
    /// before the press.
    @Test(arguments: [nil, "", "  "] as [String?])
    func aPersonWithoutAnAddressIsNamedBesideTheButton(_ address: String?) async {
        let marek = ActionPerson(name: "Marek", address: address)
        let model = await loaded(ScriptedStartActions([Cards.mail("one", to: [marek])]))
        #expect(ways(model) == [.draft(isEnabled: true)])
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        expectNote(ActionStrings.noAddress("Marek"), in: window)
    }

    @Test(arguments: [("marek@example.com", "Ola"), (nil, "Marek, Ola")] as [(String?, String)])
    func theSentenceNamesEverybodyWithoutAnAddressAndNobodyElse(_ address: String?, _ named: String) async throws {
        let to = [ActionPerson(name: "Marek", address: address), ActionPerson(name: "Ola")]
        let model = await loaded(ScriptedStartActions([Cards.mail("one", to: to)]))
        let item = try #require(model.listedActions.first)
        #expect(model.addressNote(of: item, hidesContent: false) == ActionStrings.noAddress(named))
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        expectNote(ActionStrings.noAddress(named), in: window)
    }

    @Test func withEverybodysAddressThereIsNoSentence() async throws {
        let model = await loaded(ScriptedStartActions([Cards.mail("one")]))
        let item = try #require(model.listedActions.first)
        #expect(model.addressNote(of: item, hidesContent: false) == nil)
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.button(containing: "\(Self.buttonName), one") != nil)
        #expect(!window.texts.contains(Self.addressWords))
    }

    /// Nobody in "To" is left out of the card, however many they are.
    @Test func theCardNamesEverybodyInTo() async {
        let names = (1...12).map { "Person number \($0)" }
        let to = names.map { ActionPerson(name: $0) }
        let model = await loaded(ScriptedStartActions([Cards.mail("one", to: to)]))
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(card(window).contains("To: \(names.joined(separator: ", "))"))
        expectNote(ActionStrings.noAddress(names.joined(separator: ", ")), in: window)
    }

    /// The card shows "To" only: a mail with anybody in "Cc" is checked on the full card, and its card of Start says
    /// nothing of an address.
    @Test(arguments: ["marek@example.com", nil, ""] as [String?])
    func anybodyInCcLeavesReviewOnly(_ address: String?) async {
        let marek = ActionPerson(name: "Marek", address: address)
        #expect(!StartActions.opensDraft(Cards.mail("x", cc: [marek]), hidesContent: false))
        let ola = ActionPerson(name: "Ola")
        let model = await loaded(ScriptedStartActions([Cards.mail("one", to: [ola], cc: [marek])]))
        #expect(ways(model) == [.review])
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(card(window).contains("To: Ola"))
        #expect(window.button(containing: Self.buttonName) == nil)
        #expect(!window.texts.contains(Self.addressWords))
    }

    @Test(arguments: [ScriptedStartActions.Draft.opens, .fails])
    func theSentenceStaysAfterTheClick(_ script: ScriptedStartActions.Draft) async throws {
        let source = ScriptedStartActions([Cards.mail("one", to: [ActionPerson(name: "Marek")])])
        source.allowDrafts(script)
        let model = await loaded(source)
        try await open("one", model)
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(card(window).contains(ActionStrings.noAddress("Marek")))
        #expect(card(window).contains(model.openedDraft == nil ? Self.sentence : "Opened as a draft"))
        #expect(window.button(containing: Self.buttonName) == nil)
    }

    /// Neither a button, nor the sentence, nor the name in anything VoiceOver reads, before a draft and after one.
    @Test(arguments: [false, true])
    func hiddenContentSaysNothingOfTheAddress(opened: Bool) async throws {
        let source = ScriptedStartActions([Cards.mail("one", to: [ActionPerson(name: "Marek")])])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        if opened { try await open("one", model) }
        let (view, workspace) = view(model)
        workspace.toggleHideContent()
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.button(containing: Self.buttonName) == nil)
        #expect(!window.texts.contains(Self.addressWords))
        #expect(!window.texts.contains("Marek"))
    }

    // MARK: The click

    @Test func theButtonIsItsOwnElementAndHandsOverTheDrawnCard() async throws {
        let routes = Routes()
        let source = ScriptedStartActions([Cards.mail("Email the price list", revision: "r7")])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        let (view, _) = view(model, routes: routes)
        let window = StartWindow(view)
        defer { window.close() }

        try #require(window.button(containing: "Open as Draft, Email the price list")).press()
        #expect(await source.draftAsked.wait(atLeast: 1))
        #expect(await waitForObserved("the answer") { model.openedDraft != nil })
        let key = ActionKey(pluginID: "meetings", id: "Email the price list")
        #expect(source.drafts == [ScriptedStartActions.DraftCall(key: key, revision: "r7", account: nil)])
        #expect(source.changed == [])
        #expect(routes.offered.isEmpty)

        // The card stays, says what happened, has no button, and still opens the full card.
        #expect(window.texts.contains("Opened as a draft"))
        #expect(window.button(containing: Self.buttonName) == nil)
        try #require(window.button(containing: "Email the price list")).press()
        #expect(routes.offered == [.showActions(key)])
    }

    @Test func twoQuickClicksAskForOneDraft() async throws {
        let latch = Latch()
        let source = ScriptedStartActions([Cards.mail("one"), Cards.mail("two")])
        source.allowDrafts(.opens, holding: latch)
        let model = await loaded(source)
        let item = try #require(model.listedActions.first)

        let first = try #require(model.openDraft(item))
        #expect(model.openDraft(item) == nil)
        #expect(ways(model) == [.draft(isEnabled: false), .draft(isEnabled: false)])
        #expect(await source.draftAsked.wait(atLeast: 1))
        latch.open()
        await first.value
        // A click that was on its way when the card opened.
        #expect(model.openDraft(item) == nil)
        #expect(source.drafts.count == 1)
        #expect(ways(model) == [.opened, .draft(isEnabled: true)])
    }

    @Test func aCardThatMovedOnOpensNothingAndShowsWhatItIsNow() async throws {
        let source = ScriptedStartActions([Cards.mail("one")])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        let drawn = try #require(model.listedActions.first)

        // Changed between the drawing and the click.
        source.set([Cards.mail("one", revision: "2")])
        let click = try #require(model.openDraft(drawn))
        await click.value
        #expect(source.drafts.map(\.revision) == ["1"])
        #expect(model.openedDraft == nil)
        #expect(model.listedActions.map(\.revision) == ["2"])
        // Another card than the one that was clicked: nothing is said of it, and it can be opened.
        #expect(ways(model) == [.draft(isEnabled: true)])
    }

    @Test(arguments: [ScriptedStartActions.Draft.fails, .answers(.ready), .answers(.failed(.offline))])
    func aDraftThatDidNotOpenSaysSoAndIsNotTriedAgain(_ script: ScriptedStartActions.Draft) async throws {
        let source = ScriptedStartActions([Cards.mail("one")])
        source.allowDrafts(script)
        let model = await loaded(source)
        let item = try #require(model.listedActions.first)
        try await open("one", model)

        #expect(model.openedDraft == nil)
        #expect(listed(model) == ["one"])
        #expect(ways(model) == [.draftFailed])
        #expect(model.openDraft(item) == nil)
        #expect(source.drafts.count == 1)
        #expect(model.heading == "1 actions to review")
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.texts.contains(Self.sentence))
        #expect(window.button(containing: Self.buttonName) == nil)
    }

    @Test func aSourceThatChangedTheStateSaysItOnTheCardItself() async throws {
        let source = ScriptedStartActions([Cards.mail("one", to: [ActionPerson(name: "Marek")])])
        source.allowDrafts(.moves(.failed(.offline)))
        let model = await loaded(source)
        try await open("one", model)
        #expect(model.listedActions.map(\.state) == [.failed(.offline)])
        #expect(ways(model) == [.review])
        // A card with "Review…" looks like every other: the full card says who has no address.
        let item = try #require(model.listedActions.first)
        #expect(model.addressNote(of: item, hidesContent: false) == nil)
    }

    // MARK: How long the opened card stays

    /// The source signals the change before it answers, as Meetings does: the card must not leave and come back.
    @Test func theOpenedCardStaysInItsPlaceAndIsNotCounted() async throws {
        let latch = Latch()
        let source = ScriptedStartActions([Cards.mail("one"), Cards.mail("two")])
        source.allowDrafts(.opens, holding: latch)
        let notes = meetings(["a"])
        let model = StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: SourceBox([notes])), sourceSetChanges: { AsyncStream { _ in } },
                actionSources: { [source] }, now: { StartFixtures.now }, calendar: StartFixtures.calendar,
                locale: Locale(identifier: "en_US"), clock: ManualClock()))
        let running = Task { await model.run() }
        defer { running.cancel() }
        #expect(await waitForObserved("the first read") { model.listedActions.count == 2 })

        let drawn = try #require(model.listedActions.last)
        let click = try #require(model.openDraft(drawn))
        #expect(await waitForObserved("the read after the signal") { model.heading == "1 actions to review" })
        #expect(listed(model) == ["one", "two"])
        latch.open()
        await click.value
        #expect(listed(model) == ["one", "two"])
        #expect(ways(model) == [.draft(isEnabled: true), .opened])
        #expect(model.heading == "1 actions to review")

        model.leave()
        #expect(listed(model) == ["one"])
    }

    @Test func theLastOneReadsAllReviewedAndKeepsItsCard() async throws {
        let source = ScriptedStartActions([Cards.mail("one")])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        try await open("one", model)
        #expect(model.heading == "All reviewed")
        #expect(listed(model) == ["one"])
        let (view, _) = view(model)
        let window = StartWindow(view)
        defer { window.close() }
        #expect(window.texts.contains("Opened as a draft"))
        #expect(!window.texts.contains("Nothing waits here."))
    }

    @Test func theNextOpenedCardTakesTheHoldAndShowAllCountsWaitingCards() async throws {
        let source = ScriptedStartActions(["one", "two", "three", "four"].map { Cards.mail($0) })
        source.allowDrafts(.opens)
        let model = await loaded(source)

        try await open("one", model)
        #expect(listed(model) == ["one", "two", "three"])
        #expect(model.heading == "3 actions to review")
        // Three wait and two of them are listed.
        #expect(model.offersInbox)

        try await open("two", model)
        #expect(listed(model) == ["two", "three", "four"])
        #expect(ways(model) == [.opened, .draft(isEnabled: true), .draft(isEnabled: true)])
        #expect(model.heading == "2 actions to review")
        #expect(!model.offersInbox)
    }

    @Test func aNewDayForgetsTheOpenedCard() async throws {
        let today = Today()
        let source = ScriptedStartActions([Cards.mail("one"), Cards.mail("two")])
        source.allowDrafts(.opens)
        let notes = meetings(["a"])
        let model = StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: SourceBox([notes])), actionSources: { [source] }, now: { today.date },
                calendar: StartFixtures.calendar, locale: Locale(identifier: "en_US"), clock: ManualClock()))
        await model.load()
        try await open("one", model)
        await model.tick()
        #expect(listed(model) == ["one", "two"])
        today.nextDay()
        await model.tick()
        #expect(listed(model) == ["two"])
    }

    @Test func aCardThatWaitsAgainIsAnOrdinaryCard() async throws {
        let source = ScriptedStartActions([Cards.mail("one")])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        try await open("one", model)
        await model.load()
        #expect(ways(model) == [.opened])

        source.set([Cards.mail("one", revision: "2")])
        await model.load()
        #expect(model.openedDraft == nil)
        #expect(ways(model) == [.draft(isEnabled: true)])
    }

    @Test func underAMeetingFilterTheCardStaysThere() async throws {
        let source = ScriptedStartActions([Cards.mail("one", meeting: "a"), Cards.mail("two", meeting: "b")])
        source.allowDrafts(.opens)
        let model = await loaded(source, meetingIDs: ["a", "b"])
        let a = Fixtures.key("meetings", "a")
        #expect(model.filterActions(to: a))
        try await open("one", model)
        #expect(model.filter == a)
        #expect(listed(model) == ["one"])
        #expect(ways(model) == [.opened])

        model.leave()
        #expect(model.filter == nil)
        #expect(listed(model) == ["two"])
    }

    @Test func leftWhileItOpensTheCardIsNotKept() async throws {
        let latch = Latch()
        let source = ScriptedStartActions([Cards.mail("one"), Cards.mail("two")])
        source.allowDrafts(.opens, holding: latch)
        let model = await loaded(source)
        let drawn = try #require(model.listedActions.first)
        let click = try #require(model.openDraft(drawn))
        #expect(await source.draftAsked.wait(atLeast: 1))
        model.leave()
        // Still no second draft before the answer.
        let other = try #require(model.listedActions.last)
        #expect(model.openDraft(other) == nil)
        latch.open()
        await click.value
        #expect(model.openedDraft == nil)
        #expect(listed(model) == ["two"])
        #expect(source.drafts.count == 1)
    }

    // MARK: Leaving Start

    @Observable final class Shell {
        var showsStart = true
    }

    private struct ShellView: View {
        let shell: Shell
        let start: StartView

        var body: some View {
            if shell.showsStart { start } else { Color.clear }
        }
    }

    /// The two ways off the screen: another section, and a window that is closed (which is only ordered out).
    @Test(arguments: [true, false])
    func leavingStartForgetsTheOpenedCard(anotherSection: Bool) async throws {
        let source = ScriptedStartActions([Cards.mail("one"), Cards.mail("two")])
        source.allowDrafts(.opens)
        let model = await loaded(source)
        let (start, _) = view(model)
        let shell = Shell()
        // Off every screen and borderless, so a test run never shows it.
        _ = NSApplication.shared
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShellView(shell: shell, start: start))
        defer {
            window.contentView = nil
            window.close()
        }
        // Start reads the actions only once its window is on screen.
        let read = source.inboxAsked.count
        window.show()
        #expect(await source.inboxAsked.wait(atLeast: read + 1, "Start is on screen"))
        try await open("one", model)
        #expect(model.openedDraft != nil)

        if anotherSection {
            shell.showsStart = false
            window.contentView?.layoutSubtreeIfNeeded()
        } else {
            window.orderOut(nil)
        }
        #expect(await waitForObserved("the opened card is forgotten") { model.openedDraft == nil })
    }
}
