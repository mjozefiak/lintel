import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A meeting nobody searched (`actions_status = 'none'`, the column's default): nothing looks by itself, and its tab
/// offers one click. Every case counts what was sent.
@MainActor
@Suite struct ActionsFirstSearchTests {
    private static let claude = ActionFirstSearch(assistant: .anthropic)

    @Test func aMeetingFromBeforeTheReleaseIsOfferedAndOnlyTheClickSends() async throws {
        let rig = try await FollowRig()
        await rig.showNotice()
        let id = try rig.neverSearched()
        let key = try rig.key(id)
        #expect(try rig.store.actionsStatus(of: id) == ActionsStatus.none)
        let before = try ActionsRig.dump(rig.store)
        let probes = rig.process.probeRuns

        // Everything the tab reads when the meeting is opened.
        #expect(rig.source.detectionStatus(for: key) == .none)
        #expect(await rig.source.firstSearch(for: key) == Self.claude)
        #expect(await rig.source.searchWait(for: key) == .olderThanAutomaticSearch)
        #expect(try await rig.source.actions(for: key).isEmpty)
        #expect(await rig.source.searchOffer(for: key) == nil)
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.process.probeRuns == probes && rig.looks.get() == 0, "Claude's program was not started")

        try await rig.restart()
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.process.contentRuns == 0)
        #expect(rig.looks.get() == 0, "nothing looked at the program for the actions")
        #expect(await rig.source.firstSearch(for: key) == Self.claude)

        try await rig.source.findFirstActions(for: key, with: .anthropic)
        await rig.settle()
        #expect(rig.actionRuns == 1)
        #expect(try rig.store.actionsStatus(of: id) == .empty)
        #expect(await rig.source.firstSearch(for: key) == nil)
        await rig.stop()
    }

    @Test func aMeetingOlderThanTheChoiceOfTheModelSaysSo() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let key = try rig.key(try rig.neverSearched())
        #expect(await rig.source.firstSearch(for: key) == Self.claude)
        #expect(await rig.source.searchWait(for: key) == .olderThanChoice)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    /// Claude named by an earlier choice for the notes may not look before the information was on screen.
    @Test func beforeTheInformationNothingIsOffered() async throws {
        let rig = try await FollowRig()
        let key = try rig.key(try rig.neverSearched())
        #expect(await rig.source.firstSearch(for: key) == nil)
        await #expect(throws: (any Error).self) {
            try await rig.source.findFirstActions(for: key, with: .anthropic)
        }
        await rig.showNotice()
        #expect(await rig.source.firstSearch(for: key) == Self.claude)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test func withTheSwitchOffThereIsNoTabAndNoClick() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let card = await rig.card()
        await card.perform(.setFindsActions(false))?.value
        let id = try await rig.meeting()
        let key = try rig.key(id)

        #expect(await rig.source.firstSearch(for: key) == nil)
        await #expect(throws: (any Error).self) {
            try await rig.source.findFirstActions(for: key, with: .anthropic)
        }
        try await rig.restart()
        #expect(rig.actionRuns == 0 && rig.looks.get() == 0)

        // On again: the meeting of that time waits for the click, with no reason that would not be true.
        await (await rig.card()).perform(.setFindsActions(true))?.value
        await rig.settle()
        #expect(rig.actionRuns == 0)
        #expect(await rig.source.firstSearch(for: key) == Self.claude)
        #expect(await rig.source.searchWait(for: key) == nil)
        await rig.stop()
    }

    @Test func aSearchTheSwitchStoppedIsOfferedOnceItIsOnAgain() async throws {
        let answer = LintelTestSupport.Latch()
        let rig = try await FollowRig(FollowRig.notesOnly, holdsActions: answer)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let id = try rig.record()
        let key = try rig.key(id)
        #expect(await waitFor("the search to reach Claude") { rig.actionRuns == 1 })

        await (await rig.card()).perform(.setFindsActions(false))?.value
        #expect(await rig.interrupted.wait())
        await rig.settle()
        #expect(await rig.source.firstSearch(for: key) == nil)

        answer.open()
        await (await rig.card()).perform(.setFindsActions(true))?.value
        await rig.settle()
        #expect(rig.actionRuns == 1, "nothing looks again by itself")
        #expect(rig.source.detectionStatus(for: key) == .none)
        #expect(await rig.source.firstSearch(for: key) == Self.claude)
        #expect(await rig.source.searchWait(for: key) == nil)

        try await rig.source.findFirstActions(for: key, with: .anthropic)
        await rig.settle()
        #expect(rig.actionRuns == 2)
        await rig.stop()
    }

    /// A change of the switch or of the model reaches an open meeting through `changes()`.
    @Test func theSwitchAndTheChoiceOfTheModelAreSignalled() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let key = try rig.key(try rig.neverSearched())
        let heard = CountLatch()
        let stream = rig.source.changes()
        let listening = Task { for await _ in stream { heard.increment() } }
        defer { listening.cancel() }
        #expect(await rig.source.firstSearch(for: key) == nil, "nobody is chosen")

        rig.provider.choose(.claudeCode)
        #expect(await heard.wait(atLeast: 1))
        await rig.settle()
        #expect(await rig.source.firstSearch(for: key) == Self.claude)

        var seen = heard.count
        await (await rig.card()).perform(.setFindsActions(false))?.value
        #expect(await heard.wait(atLeast: seen + 1))
        #expect(await rig.source.firstSearch(for: key) == nil)

        seen = heard.count
        await (await rig.card()).perform(.setFindsActions(true))?.value
        #expect(await heard.wait(atLeast: seen + 1))
        #expect(await rig.source.firstSearch(for: key) == Self.claude)

        seen = heard.count
        rig.provider.useLocal()
        #expect(await heard.wait(atLeast: seen + 1))
        await rig.settle()
        #expect(await rig.source.firstSearch(for: key) == nil)
        await rig.stop()
    }

    @Test func theOfferCountsNowhereAsSomethingToDo() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let id = try rig.neverSearched()
        rig.plugin.changed()
        await rig.settle()
        #expect(await rig.source.firstSearch(for: try rig.key(id)) != nil)
        #expect(await rig.source.waitingCount() == 0)
        #expect(try await rig.source.inbox(after: nil, limit: 10).isEmpty)
        #expect(try !rig.store.hasUnseenWaitingActions())
        await rig.stop()
    }

    // MARK: - No tab

    enum Without: String, CaseIterable, Sendable {
        case switchOff, gateClosed, staleNotes, notesBeingWritten, recentlyDeleted, notesFromTheUsersServer
        case nobodyChosen, noTranscript
    }

    @Test(arguments: Without.allCases)
    func nothingIsOfferedAndNothingGoes(_ without: Without) async throws {
        let rig = try ActionsRig(
            settings: without == .nobodyChosen ? [:] : ProviderFixtures.chosen, released: without != .gateClosed)
        await rig.service.start()
        let notes: NotesStatus =
            switch without {
            case .staleNotes: .stale
            case .notesBeingWritten: .running
            default: .ok
            }
        let id = try await rig.meeting(
            notes: notes, provider: without == .notesFromTheUsersServer ? "my-server" : "claude-code")
        switch without {
        case .switchOff: rig.settings.setActionsEnabled(false)
        case .recentlyDeleted: _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
        case .noTranscript:
            try rig.store.write {
                try $0.execute(sql: "DELETE FROM meeting_segment WHERE meeting_id = ?", arguments: [id])
            }
        default: break
        }

        #expect(await rig.service.firstSearch(id) == nil)
        #expect(try await !rig.service.findFirstActions(id, with: .anthropic))
        #expect(rig.detector.meetings.isEmpty)
        await rig.service.shutDown()
    }

    // MARK: - No blink

    @Test func nothingIsOfferedWhileASearchWaitsOrRuns() async throws {
        let answer = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: answer))
        await rig.service.start()
        let running = try await rig.meeting()
        let queued = try await rig.meeting()
        rig.notesStored(running)
        rig.notesStored(queued)
        #expect(await rig.service.firstSearch(running) == nil)
        #expect(await rig.service.firstSearch(queued) == nil)
        await rig.detector.started.wait(atLeast: 1)
        #expect(await rig.service.firstSearch(running) == nil)
        #expect(await rig.service.firstSearch(queued) == nil)
        answer.open()
        await rig.settle()
        #expect(rig.detector.meetings == [running, queued])
    }

    /// The job was taken from the queue and has not claimed the meeting: the row still says `none`.
    @Test func nothingIsOfferedBetweenTheNotesAndTheStartOfTheSearch() async throws {
        let held = LintelTestSupport.Latch()
        let asked = CountLatch()
        let rig = try ActionsRig { dependencies in
            dependencies.modelFile = { _ in
                if asked.increment() == 1 { await held.wait() }
                return nil
            }
        }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await asked.wait(atLeast: 1)
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(await rig.service.firstSearch(id) == nil)
        #expect(try await !rig.service.findFirstActions(id, with: .anthropic))
        held.open()
        await rig.settle()
        #expect(rig.detector.meetings == [id])
    }

    /// The user's own search behind another one keeps the tab, without the button, and is not queued twice.
    @Test func aClickWaitsForItsTurnAndLooksOnce() async throws {
        let answer = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: answer))
        await rig.service.start()
        let running = try await rig.meeting()
        let clicked = try await rig.meeting()
        rig.notesStored(running)
        await rig.detector.started.wait(atLeast: 1)

        async let first = rig.service.findFirstActions(clicked, with: .anthropic)
        async let second = rig.service.findFirstActions(clicked, with: .anthropic)
        let answers = try await [first, second]
        #expect(answers.filter { $0 }.count == 1)
        #expect(
            await rig.service.firstSearch(clicked) == ActionFirstSearch(assistant: .anthropic, isUnderWay: true))
        answer.open()
        await rig.settle()
        #expect(rig.detector.meetings == [running, clicked])
        #expect(await rig.service.firstSearch(clicked) == nil)
    }

    @Test func aClickForAnotherAssistantOrWithNoProgramStoresNothing() async throws {
        let rig = try ActionsRig { $0.assistantProblem = { _ in .notInstalled } }
        await rig.service.start()
        let id = try await rig.meeting()
        let before = try ActionsRig.dump(rig.store)
        #expect(try await !rig.service.findFirstActions(id, with: .server))
        #expect(try await !rig.service.findFirstActions(id, with: nil))
        await #expect(throws: ActionAssistantProblem.notInstalled) {
            _ = try await rig.service.findFirstActions(id, with: .anthropic)
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.detector.meetings.isEmpty)
    }

    // MARK: - The other writers

    @Test func theUsersServerAndTheModelOnThisMacAreOfferedToo() async throws {
        let server = try ActionsRig(
            settings: [
                "plugins.meetings.actionsWriter": .string("server"),
                "plugins.meetings.actionsServerURL": .string("http://127.0.0.1:11434"),
            ])
        await server.service.start()
        let onServer = try await server.meeting()
        #expect(await server.service.firstSearch(onServer) == ActionFirstSearch(assistant: .server))
        #expect(try await server.service.findFirstActions(onServer, with: .server))
        await server.settle()
        #expect(server.detector.meetings == [onServer])

        let local = try ActionsRig(settings: ["plugins.meetings.actionsWriter": .string("thisMac")]) {
            $0.modelFile = { _ in URL(filePath: "/tmp/model.gguf") }
        }
        await local.service.start()
        let onThisMac = try await local.meeting(provider: nil)
        await local.service.writerChanged()
        await local.settle()
        #expect(local.detector.meetings.isEmpty, "a meeting nobody searched does not go by itself")
        #expect(await local.service.firstSearch(onThisMac) == ActionFirstSearch())
        #expect(try await local.service.findFirstActions(onThisMac, with: nil))
        await local.settle()
        #expect(local.detector.meetings == [onThisMac])
    }
}
