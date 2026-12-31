import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

/// "Ready · N actions" after a meeting (spec `2026-12-09-post-meeting-actions`, step 2.8, Stage 1): the plugin over a
/// real (temporary) library, a scripted detection, a HUD that records and a clock the test moves. Every meeting is
/// invented.
@MainActor
@Suite struct ReadyPillTests {
    @Test func thePillShowsOnceTheNotesAndTheActionsAreThere() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()

        await rig.finishNotes(id)

        #expect(rig.hud.states == [.ready(actions: 1)])
        #expect(rig.hud.hides == 0)
    }

    /// The other order: the actions are stored while the notes are being written again. The pill waits for them, and
    /// notes written later still do not bring an announced pill back.
    @Test func actionsStoredBeforeTheNotesWaitForThem() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        try setNotes(.running, of: id, in: rig.store)
        let shown = Shared<[[Int64]]>([])
        let store = rig.store
        let announcer = ReadyActionsAnnouncer(
            store: { store }, show: { meeting, count in shown.update { $0.append([meeting, Int64(count)]) } })

        // Notes with no actions stored by this run say nothing.
        await announcer.notesStored(id).value
        await announcer.actionsStored(id).value
        #expect(shown.get().isEmpty)

        try setNotes(.ok, of: id, in: rig.store)
        await announcer.notesStored(id).value
        #expect(shown.get() == [[id, 1]])
        await announcer.notesStored(id).value
        #expect(shown.get() == [[id, 1]])
    }

    enum NothingToShow: CaseIterable {
        case noneFound, detectionFailed, noWriter, switchedOff
    }

    @Test(arguments: NothingToShow.allCases)
    func withNothingToShowThePillBehavesAsBefore(_ reason: NothingToShow) async throws {
        var settings = ProviderFixtures.chosen
        let detector: FakeDetector
        switch reason {
        case .noneFound: detector = PillRig.detector(actions: 0)
        case .detectionFailed:
            detector = FakeDetector { _, _ throws(ActionsDetectionFailure) in throw .writerFailed }
        case .noWriter:
            settings = [:]
            detector = FakeDetector()
        case .switchedOff:
            settings["plugins.meetings.actionsEnabled"] = .bool(false)
            detector = FakeDetector()
        }
        let rig = try await PillRig(detector: detector, settings: settings)
        let id = try await rig.meeting(provider: reason == .noWriter ? nil : "claude-code")

        await rig.finishNotes(id, byClaude: reason != .noWriter)

        #expect(rig.hud.states.isEmpty)
    }

    @Test func withTheGateOffNothingChanges() async throws {
        let detector = FakeDetector()
        let rig = try await PillRig(released: false, detector: detector)
        let id = try await rig.meeting()

        await rig.finishNotes(id)

        #expect(detector.meetings.isEmpty)
        #expect(rig.hud.states.isEmpty)
        #expect(rig.hud.hides == 0)
    }

    /// N is what this meeting has waiting for the user, by the definition `waitingCount()` counts with: the states
    /// that wait, never a card the user made.
    @Test func theNumberIsTheMeetingsWaitingCards() async throws {
        let rig = try await PillRig(detector: PillRig.detector(actions: 4))
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        await rig.finishNotes(first)
        await rig.finishNotes(second)
        #expect(rig.hud.states == [.ready(actions: 4), .ready(actions: 4)])

        let store = try #require(rig.plugin.library.store)
        _ = try store.insertManualAction(
            first,
            content: NewActionContent(
                kind: .task, connector: ConnectorID(rawValue: "google"), title: "Made by hand",
                fields: [
                    StoredActionField(id: ActionFieldID(rawValue: "subject"), type: .text, value: .text("Offer"))
                ]),
            at: Date())
        let note = try rig.note(first)
        let cards = try await rig.plugin.actionSource.actions(for: note)
        try await rig.plugin.actionSource.dismiss(try #require(cards.first).key)
        await rig.announce(first)

        // The states that wait, as `ActionSource.waitingCount()` and the Start screen have them.
        let waiting = try await rig.plugin.actionSource.actions(for: note).filter { card in
            switch card.state {
            case .ready, .needsYou, .failed, .unknownOutcome, .notConnected, .signInExpired: card.origin != .manual
            case .holding, .running, .done, .dismissed: false
            }
        }
        #expect(waiting.count == 3)
        #expect(rig.hud.states.last == .ready(actions: 3))
        #expect(await rig.plugin.actionSource.waitingCount() == 3 + 4)
    }

    /// Cards of another model than Claude all ask, and the pill says what it says over any card that asks: "Ready" means
    /// the meeting is worked through (its notes and actions are there), not that a card is ready to approve (spec
    /// `2026-12-09-post-meeting-actions`, Q10, step 2.8). The number is the meeting's waiting cards.
    @Test func thePillCountsCardsThatAllAsk() async throws {
        let rig = try await PillRig(detector: PillRig.detector(actions: 2))
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        let store = try #require(rig.plugin.library.store)
        try store.write {
            try $0.execute(sql: "UPDATE meeting_action SET flags_json = json_set(flags_json, '$.writtenBy', 'thisMac')")
        }
        await rig.announce(id)
        #expect(try await rig.cards(id).map(\.state) == [.needsYou, .needsYou])
        #expect(rig.hud.states.last == .ready(actions: 2))
    }

    @Test func thePillGoesAfterEightSecondsAndDoesNothing() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        let before = try await rig.cards(id)
        await rig.waitForPillTimer()

        rig.clock.advance(by: .seconds(7))
        #expect(rig.clock.sleepers(for: .seconds(1)) == 1)
        #expect(rig.hud.hides == 0)
        rig.clock.advance(by: .seconds(1))
        await eventually("the pill to go") { rig.hud.hides == 1 }

        #expect(rig.opened.get().isEmpty)
        #expect(try await rig.cards(id) == before)
    }

    @Test func closingEndsItEarly() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.waitForPillTimer()

        rig.plugin.controller?.perform(.close)

        #expect(rig.hud.hides == 1)
        await eventually("the timer to be gone") { rig.clock.sleepers == 0 }
        #expect(rig.opened.get().isEmpty)
    }

    /// Open leads to the first card that waits, on the meeting's Actions tab, and does nothing else: the cards
    /// stay, and the plugin marks none as seen.
    @Test func openLeadsToTheFirstWaitingCardAndChangesNothing() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        let before = try await rig.cards(id)

        rig.plugin.controller?.perform(.openMeeting)

        #expect(rig.routes.get() == [.showActions(try #require(before.first).key)])
        #expect(rig.opened.get().isEmpty)
        #expect(rig.hud.hides == 1)
        #expect(try await rig.cards(id) == before)
        #expect(try rig.plugin.library.store?.actionsSeenAt(of: id) == nil)
        // The pill is gone: a second press finds nothing.
        rig.plugin.controller?.perform(.openMeeting)
        #expect(rig.routes.get().count == 1)
    }

    /// A card dealt with while the pill is up is passed over, and with none left the meeting opens as it always did.
    @Test func openPassesOverCardsThatNoLongerWait() async throws {
        let rig = try await PillRig(detector: PillRig.detector(actions: 2))
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        let cards = try await rig.cards(id)
        try #require(cards.count == 2)
        try await rig.plugin.actionSource.dismiss(cards[0].key)

        rig.plugin.controller?.perform(.openMeeting)
        #expect(rig.routes.get() == [.showActions(cards[1].key)])
        #expect(rig.opened.get().isEmpty)

        let other = try await rig.meeting()
        await rig.finishNotes(other)
        for card in try await rig.cards(other) { try await rig.plugin.actionSource.dismiss(card.key) }
        rig.plugin.controller?.perform(.openMeeting)
        #expect(rig.routes.get().count == 1)
        #expect(rig.opened.get() == [try rig.note(other)])
    }

    @Test func openOfAMeetingInRecentlyDeletedTakesNoRoute() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        _ = try rig.plugin.library.store?.trash(uuid: try rig.note(id).id, at: .now)

        rig.plugin.controller?.perform(.openMeeting)

        #expect(rig.routes.get().isEmpty)
    }

    @Test func openFallsBackToTheMeetingWhenNoSectionTakesTheRoute() async throws {
        let rig = try await PillRig()
        rig.takesRoutes.update { $0 = false }
        let id = try await rig.meeting()
        await rig.finishNotes(id)

        rig.plugin.controller?.perform(.openMeeting)

        #expect(rig.routes.get().count == 1)
        #expect(rig.opened.get() == [try rig.note(id)])
    }

    @Test func theLaterOfTwoMeetingsTakesThePillWithItsOwnEightSeconds() async throws {
        let rig = try await PillRig()
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        await rig.finishNotes(first)
        await rig.waitForPillTimer()
        rig.clock.advance(by: .seconds(5))

        await rig.finishNotes(second)
        await rig.waitForPillTimer()
        // The first one was taken off the screen, so the panel times the second from its start and reads it.
        #expect(rig.hud.states == [.ready(actions: 1), .ready(actions: 1)])
        #expect(rig.hud.hides == 1)
        rig.clock.advance(by: .seconds(5))
        #expect(rig.clock.sleepers(for: .seconds(3)) == 1)
        #expect(rig.hud.hides == 1)

        rig.plugin.controller?.perform(.openMeeting)
        #expect(rig.routes.get() == [.showActions(try #require(try await rig.cards(second).first).key)])
    }

    @Test func aNewRecordingTakesThePillOver() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.waitForPillTimer()

        rig.plugin.controller?.toggle()
        await eventually("recording") { rig.plugin.controller?.phase == .recording }
        let hides = rig.hud.hides
        // The one timer of 8 s left is the recording's consent line: the pill's went with the pill.
        await eventually("the consent timer") { rig.clock.sleepers(for: .seconds(8)) == 1 }
        rig.clock.advance(by: .seconds(8))
        await eventually("the consent line to go") { rig.hud.lastRecording?.showsConsent == false }

        #expect(rig.hud.last?.isRecording == true)
        #expect(rig.hud.hides == hides)
        rig.plugin.controller?.perform(.openMeeting)
        #expect(rig.opened.get().isEmpty)
        #expect(rig.routes.get().isEmpty)
    }

    enum Busy: CaseIterable {
        case meeting, voiceNote, dictation
    }

    @Test(arguments: Busy.allCases)
    func nothingIsShownWhileSomethingRecords(_ busy: Busy) async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        var token: RecordingClaim.Token?
        switch busy {
        case .meeting:
            rig.plugin.controller?.toggle()
            await eventually("recording") { rig.plugin.controller?.phase == .recording }
        case .voiceNote: token = try rig.claim.take(.voiceNote)
        case .dictation: token = try rig.claim.take(.dictation)
        }

        await rig.finishNotes(id)

        #expect(!rig.hud.states.contains(.ready(actions: 1)))
        #expect(try await rig.cards(id).count == 1)
        withExtendedLifetime(token) {}
    }

    @Test(arguments: [RecordingClaim.Holder.dictation, .voiceNote])
    func somethingThatStartsToRecordPutsThePillAway(_ holder: RecordingClaim.Holder) async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)

        let token = try rig.claim.take(holder)

        await eventually("the pill to go") { rig.hud.hides == 1 }
        token.release()
    }

    /// A message of the meeting pill that no recording comes with (here: the speech model is being removed) takes the
    /// pill over for good: the ready pill's time ends with it, so it does not put the message away later.
    @Test func anotherMessageOfThePillEndsTheReadyPillsTime() async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.waitForPillTimer()

        rig.plugin.activity.beginModelRemoval()
        rig.plugin.controller?.toggle()

        #expect(rig.hud.states.count == 2)
        #expect(rig.clock.sleepers(for: .seconds(8)) == 0)
    }

    enum Ending: CaseIterable {
        case quit, switchedOff
    }

    @Test(arguments: Ending.allCases)
    func quittingOrSwitchingOffPutsThePillAwayAndDoesNothing(_ ending: Ending) async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        let before = try await rig.cards(id)
        let controller = try #require(rig.plugin.controller)

        switch ending {
        case .quit: await rig.plugin.stopCapture()
        case .switchedOff: await rig.plugin.deactivate()
        }

        #expect(rig.hud.hides == 1)
        #expect(rig.opened.get().isEmpty)
        // A run that ends late shows nothing any more.
        controller.showReadyActions(1, meetingID: id)
        #expect(rig.hud.states == [.ready(actions: 1)])
        if ending == .quit { #expect(try await rig.cards(id) == before) }
    }

    private func setNotes(_ status: NotesStatus, of id: Int64, in store: MeetingsStore) throws {
        try store.write {
            try $0.execute(sql: "UPDATE meeting SET notes_status = ? WHERE id = ?", arguments: [status.rawValue, id])
        }
    }
}

/// `MeetingsPlugin` with actions released, over fakes for the screen, the sessions, the writer and time.
@MainActor
final class PillRig {
    let harness: MeetingsHarness
    let plugin: MeetingsPlugin
    let hud = RecordingHUD()
    let clock = ManualClock()
    let claim = RecordingClaim()
    let opened: Shared<[NoteKey]>
    let routes = Shared<[WorkspaceRoute]>([])
    /// Whether a section of the main window takes a route.
    let takesRoutes = Shared(true)
    /// What the plugin asked of the menu bar, in order.
    let attention = Shared<[MenuBarAttention]>([])
    var dot: MenuBarAttention { attention.get().last ?? .none }
    private let bell = ChangeBell()
    private let notesStored: (Int64, StoredNotesOrigin) -> Void

    static func detector(actions count: Int) -> FakeDetector {
        FakeDetector { material, _ in
            let one = ActionsFixtureSet.detection(for: material)
            return ActionsDetection(
                actions: Array(repeating: one.actions[0], count: count), promptVersion: one.promptVersion)
        }
    }

    init(
        released: Bool = true, detector: FakeDetector = FakeDetector(),
        settings: [String: SettingValue] = ProviderFixtures.chosen
    ) async throws {
        let opened = Shared<[NoteKey]>([])
        self.opened = opened
        let (asked, rung) = (attention, bell)
        let (routes, takesRoutes) = (routes, takesRoutes)
        // The seeded meetings are old: the sweep by age runs on its own after the library opens, and under load it
        // came after the seed and deleted them.
        let kept = settings.merging(["plugins.meetings.retentionDays": .integer(0)]) { given, _ in given }
        harness = try MeetingsHarness(
            settings: kept, releasedFeatures: released ? ["meetingactions"] : [],
            openNote: { key in
                opened.update { $0.append(key) }
                return true
            },
            setMenuBarAttention: { value in
                asked.update { $0.append(value) }
                rung.ring()
            },
            openRoute: { route in
                routes.update { $0.append(route) }
                return takesRoutes.get()
            })
        var system = MeetingsSystem.standard
        let hud = hud
        system.makeHUD = { _ in hud }
        let bell = bell
        var captured: ((Int64, StoredNotesOrigin) -> Void)?
        plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: system,
            adjustActionsDependencies: { dependencies in
                // `released: false` shuts the gate here: the build's own is open.
                dependencies.isReleased = released
                dependencies.detector = detector
                dependencies.notesConsent = .everyChoiceCoversActions
                let changed = dependencies.changed
                dependencies.changed = {
                    changed()
                    bell.ring()
                }
            },
            adjustNotesDependencies: { captured = $0.notesStored })
        notesStored = try #require(captured)
        let (clock, claim) = (clock, claim)
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.clock = clock
            dependencies.claim = claim
            dependencies.speechModel = {
                .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-test-model"))
            }
            dependencies.makeSession = { _ in ScriptedSession() }
        }
        try await plugin.activate()
    }

    /// A `ready` meeting whose notes are `ok`.
    func meeting(provider: String? = "claude-code") async throws -> Int64 {
        try await ActionsRig.seed(try #require(plugin.library.store), notes: .ok, provider: provider)
    }

    /// The notes of the meeting are stored, and whatever that starts has ended.
    func finishNotes(_ id: Int64, byClaude: Bool = true) async {
        notesStored(id, byClaude ? .provider(ActionsFixtureSet.selection) : .builtIn)
        await bell.wait("the actions jobs to finish") { !self.plugin.actions.isBusy }
        await plugin.readyActions.settle()
    }

    /// Says again that a run stored actions for the meeting.
    func announce(_ id: Int64) async {
        await plugin.readyActions.actionsStored(id).value
    }

    func waitForDot(_ value: MenuBarAttention) async {
        await bell.wait("the menu bar dot: \(value)") { self.dot == value }
    }

    /// Whatever was said so far has reached the dot and the dot has read the library.
    func settleDot() async {
        await Task { @MainActor in }.value
        await plugin.actionsDot.settle()
    }

    func waitForPillTimer() async {
        await eventually("the pill's timer") { clock.sleepers(for: .seconds(8)) == 1 }
    }

    func note(_ id: Int64) throws -> NoteKey {
        NoteKey(pluginID: "meetings", id: try #require(try plugin.library.store?.meetingUUID(id: id)))
    }

    func cards(_ id: Int64) async throws -> [ActionItem] {
        try await plugin.actionSource.actions(for: try note(id))
    }
}
