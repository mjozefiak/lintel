import Foundation
import GRDB
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

private let problems: [ActionAssistantProblem] = [.notInstalled, .notSignedIn, .outdated, .tooNew]

/// A failure of the run, the reason the tab names for it, and what the look at the program found before it.
private let refusals: [(ActionsDetectionFailure, ActionAssistantProblem?, ActionAssistantProblem?)] = [
    (.writerLimitReached, .limitReached, nil), (.writerModelNotAvailable, .modelNotAvailable, nil),
    (.writerLimitReached, .limitReached, .tooNew), (.writerFailed, nil, nil),
]

/// Claude is chosen for the actions only when its program can be used, by the same look as the notes'
/// (`ProviderCheck`). Every road to Claude asks first: the question and the choice on a meeting's tab, the click that
/// looks for a meeting's actions, and the job that starts after a meeting.
@MainActor @Suite struct ActionsAssistantCheckTests {
    /// `asked` has one entry per detection; a detection is the only thing that could send a word of a meeting.
    private struct Rig {
        let rig: ActionsRig
        let asked = Shared<[Int64]>([])
        /// What the look at the program says now.
        let problem = Shared<ActionAssistantProblem?>(nil)
        let looks = Shared<[ProviderLane]>([])

        @MainActor init(
            _ settings: [String: SettingValue] = ProviderFixtures.chosen,
            consent: ClaudeNotesConsent = .notesOnly,
            adjust: (inout ActionsService.Dependencies) -> Void = { _ in }
        ) throws {
            let asked = asked
            let problem = problem
            let looks = looks
            let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
                asked.update { $0.append(material.document.id) }
                return ActionsFixtureSet.detection(for: material)
            }
            rig = try ActionsRig(detector, settings: settings) {
                $0.notesConsent = consent
                $0.assistantProblem = { lane in
                    looks.update { $0.append(lane) }
                    return problem.get()
                }
                adjust(&$0)
            }
        }

        /// A meeting whose notes were just stored, by Claude unless `provider` says otherwise.
        @MainActor func meeting(provider: String? = "claude-code") async throws -> Int64 {
            await rig.service.start()
            let id = try await rig.meeting(provider: provider)
            try rig.store.write {
                try $0.execute(
                    sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [1_800_000_000.0 - 600, id])
            }
            if provider == nil {
                rig.service.notesStored(id, origin: .builtIn)
            } else {
                rig.notesStored(id)
            }
            await rig.settle()
            return id
        }

        @MainActor func board(_ id: Int64) throws -> ActionAssistantProblem? {
            rig.service.board.problem(of: try rig.uuid(id))
        }
    }

    /// The meeting's notes are the Mac's own and no model is here: the meeting waits, and the tab offers Claude.
    private static let noWriter: [String: SettingValue] = [:]

    @Test(arguments: problems)
    func theYesOfTheQuestionStoresNothingWhileClaudeCannotBeUsed(problem: ActionAssistantProblem) async throws {
        let it = try Rig()
        let id = try await it.meeting()
        it.problem.update { $0 = problem }

        await #expect(throws: problem) { _ = try await it.rig.service.allowActions(id, with: .anthropic) }
        await it.rig.settle()

        #expect(it.rig.settings.actionsWriterChoice == .none)
        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(id) == .needsWriter)
        #expect(it.looks.get() == [.followUp], "the click waits for no other work of the program")
        // The question stays, so the next step and another try are on the same screen.
        #expect(await it.rig.service.consentOffer(id) == .anthropic)

        it.problem.update { $0 = nil }
        #expect(try await it.rig.service.allowActions(id, with: .anthropic))
        await it.rig.settle()
        #expect(it.rig.settings.actionsWriterChoice == .claude)
        #expect(it.asked.get() == [id])
    }

    @Test(arguments: problems)
    func theChoiceOnTheTabStoresNothingWhileClaudeCannotBeUsed(problem: ActionAssistantProblem) async throws {
        let it = try Rig(Self.noWriter)
        let id = try await it.meeting(provider: nil)
        #expect(try it.rig.status(id) == .needsWriter)
        #expect(await it.rig.service.choiceOffer(id) == .anthropic)
        it.problem.update { $0 = problem }

        await #expect(throws: problem) { _ = try await it.rig.service.chooseAssistant(id, .anthropic) }
        await it.rig.settle()

        #expect(it.rig.settings.actionsWriterChoice == .none)
        #expect(it.asked.get().isEmpty)
        #expect(await it.rig.service.choiceOffer(id) == .anthropic)

        it.problem.update { $0 = nil }
        #expect(try await it.rig.service.chooseAssistant(id, .anthropic))
        await it.rig.settle()
        #expect(it.rig.settings.actionsWriterChoice == .claude)
        #expect(it.asked.get() == [id])
    }

    @Test(arguments: problems)
    func theClickForOneMeetingSendsNothingWhileClaudeCannotBeUsed(problem: ActionAssistantProblem) async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.actionsWriter"] = .string("claude")
        let it = try Rig(settings, consent: .everyChoiceCoversActions)
        // Ended long ago: it waits for a click.
        await it.rig.service.start()
        let id = try await it.rig.meeting()
        try it.rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = 1, actions_status = ? WHERE id = ?",
                arguments: [ActionsStatus.needsWriter.rawValue, id])
        }
        #expect(await it.rig.service.searchOffer(id) == .anthropic)
        it.problem.update { $0 = problem }

        await #expect(throws: problem) { _ = try await it.rig.service.findActions(id, with: .anthropic) }
        await it.rig.settle()

        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(id) == .needsWriter)
    }

    /// Without the program, or signed out, no process gets the meeting at all, and the tab learns why.
    @Test(arguments: [ActionAssistantProblem.notInstalled, .notSignedIn])
    func afterAMeetingNothingIsSentAndTheTabSaysWhy(problem: ActionAssistantProblem) async throws {
        let it = try Rig(consent: .everyChoiceCoversActions)
        it.problem.update { $0 = problem }

        let id = try await it.meeting()

        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(id) == .failed)
        #expect(try it.board(id) == problem)
        #expect(it.looks.get() == [.background])

        // Try Again after the next step was taken.
        it.problem.update { $0 = nil }
        #expect(await it.rig.service.retry(id))
        await it.rig.settle()
        #expect(it.asked.get() == [id])
        #expect(try it.board(id) == nil)
    }

    /// A version Lintel does not know may still answer: the search runs, and its failure is explained.
    @Test(arguments: [ActionAssistantProblem.outdated, .tooNew])
    func anUnknownVersionIsTriedAndExplainsItsFailure(problem: ActionAssistantProblem) async throws {
        let it = try Rig(consent: .everyChoiceCoversActions)
        it.problem.update { $0 = problem }

        let id = try await it.meeting()

        #expect(it.asked.get() == [id])
        #expect(try it.rig.status(id) == .ok)
        #expect(try it.board(id) == nil, "a search that worked has nothing to explain")
    }

    /// Claude's own answer to a search: the meeting is `failed` as after any failure, the tab learns the reason, and
    /// only the user tries again. The reason of the answer goes before what the look at the program found.
    @Test(arguments: refusals)
    func aRefusedSearchSaysWhyAndWaitsForTheUser(
        failure: ActionsDetectionFailure, reason: ActionAssistantProblem?, found: ActionAssistantProblem?
    ) async throws {
        let fails = Shared(true)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if fails.get() { throw failure }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector, settings: ProviderFixtures.chosen) {
            $0.notesConsent = .everyChoiceCoversActions
            $0.assistantProblem = { _ in found }
        }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()

        #expect(try rig.status(id) == .failed)
        #expect(try rig.service.board.problem(of: rig.uuid(id)) == reason)
        #expect(detector.started.count == 1, "nothing tries again by itself")

        fails.update { $0 = false }
        #expect(await rig.service.retry(id))
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        #expect(try rig.service.board.problem(of: rig.uuid(id)) == nil)
    }

    /// "Your plan doesn't include the model" is no longer true once another one is chosen, and so is the limit of
    /// Claude's plan with the model on this Mac: the tab goes back to "the search failed" at once.
    @Test(arguments: [
        (ActionsDetectionFailure.writerModelNotAvailable, false), (.writerLimitReached, true),
    ])
    func anotherChoiceForgetsTheReasonOfTheEarlierOne(
        failure: ActionsDetectionFailure, choosesThisMac: Bool
    ) async throws {
        let detector = FakeDetector { _, _ throws(ActionsDetectionFailure) in throw failure }
        let changes = Shared(0)
        let rig = try ActionsRig(detector, settings: ProviderFixtures.chosen) {
            $0.notesConsent = .everyChoiceCoversActions
            $0.assistantProblem = { _ in nil }
            $0.boardChanged = { changes.update { $0 += 1 } }
        }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.service.board.problem(of: rig.uuid(id)) != nil)

        let before = changes.get()
        if choosesThisMac {
            rig.settings.setActionsWriterChoice(.thisMac)
            await rig.service.writerChanged()
        } else {
            rig.service.selectionChanged()
        }
        #expect(try rig.service.board.problem(of: rig.uuid(id)) == nil)
        #expect(try rig.status(id) == .failed, "only the user tries again")
        #expect(changes.get() > before, "a tab on the screen is told")
        #expect(detector.started.count == 1)
    }

    /// From Claude's words to the failure of the job, through the real runner over a fake process.
    @Test(arguments: [
        ("You've hit your session limit · resets 3:45pm", ActionsDetectionFailure.writerLimitReached),
        ("Claude Opus is not available with the Claude Pro plan.", .writerModelNotAvailable),
        ("You've hit your team's shared budget", .writerFailed),
        ("API Error: Server is temporarily limiting requests (not your usage limit)", .writerFailed),
    ])
    func theAnswerOfClaudeBecomesTheFailure(text: String, failure: ActionsDetectionFailure) async throws {
        let process = CountingProviderProcess { _, _ in ProviderFixtures.output(answer: text, isError: true) }
        let call = ActionsProviderCall(
            runner: ProviderFixtures.runner(process, gate: ProviderGate()),
            authorization: ActionsAuthorization(
                writer: .provider(ActionsFixtureSet.selection), isOn: { true },
                currentSelection: { ActionsFixtureSet.selection }, isMeetingLive: { true }))

        await #expect(throws: failure) { _ = try await call.run([ChatMessage(role: "user", content: "x")]) }
        #expect(process.contentRuns == 1)
    }

    @Test func theChoiceIsOfferedOnlyWhereNothingElseAsksOrAnswers() async throws {
        // Claude wrote the notes and its yes is missing: that is the question, not the choice.
        let asked = try Rig()
        let withNotes = try await asked.meeting()
        #expect(await asked.rig.service.consentOffer(withNotes) == .anthropic)
        #expect(await asked.rig.service.choiceOffer(withNotes) == nil)

        // "Not now" answers both, and it is stored.
        let declined = try Rig(Self.noWriter)
        let id = try await declined.meeting(provider: nil)
        await declined.rig.service.declineChoice()
        #expect(declined.rig.settings.actionsWriterAsked)
        #expect(declined.rig.settings.actionsWriterChoice == .none)
        #expect(await declined.rig.service.choiceOffer(id) == nil)
        #expect(try await declined.rig.service.chooseAssistant(id, .anthropic) == false)
        #expect(declined.looks.get().isEmpty, "a button that is gone looks at nothing")

        // Switched off.
        var off = Self.noWriter
        off["plugins.meetings.actionsEnabled"] = .bool(false)
        let it = try Rig(off)
        let waiting = try await it.meeting(provider: nil)
        #expect(await it.rig.service.choiceOffer(waiting) == nil)
    }

    /// "Nothing changed" is said only while nothing was stored: a search that cannot be queued after the choice is
    /// stored leaves a meeting that waits, not a refused choice.
    @Test func aStoredChoiceIsNeverReportedAsRefused() async throws {
        let store = Shared<MeetingsStore?>(nil)
        let chosen = Shared<MeetingsSettings?>(nil)
        let it = try Rig {
            $0.boardChanged = {
                guard chosen.get()?.actionsWriterChoice == .claude else { return }
                // The notes are being written again at the moment the choice is made.
                try? store.get()?.write { try $0.execute(sql: "UPDATE meeting SET notes_status = 'stale'") }
            }
        }
        let id = try await it.meeting()
        store.update { $0 = it.rig.store }
        chosen.update { $0 = it.rig.settings }

        #expect(try await it.rig.service.allowActions(id, with: .anthropic))
        await it.rig.settle()

        #expect(it.rig.settings.actionsWriterChoice == .claude)
        #expect(it.asked.get().isEmpty)
    }

    /// Back, or the tab gone, while the program is looked at.
    @Test func aCancelledLookStoresNothing() async throws {
        let looked = CountLatch()
        let release = LintelTestSupport.Latch()
        let it = try Rig {
            $0.assistantProblem = { _ in
                looked.increment()
                _ = await release.wait()
                return nil
            }
        }
        let id = try await it.meeting()
        let click = Task { try await it.rig.service.allowActions(id, with: .anthropic) }
        await looked.wait(atLeast: 1)
        click.cancel()
        release.open()

        await #expect(throws: CancellationError.self) { _ = try await click.value }
        #expect(it.rig.settings.actionsWriterChoice == .none)
        #expect(it.asked.get().isEmpty)
    }

    @Test func theFourStatesOfTheProgramAreFourProblems() {
        #expect(ProviderCheck.problem(of: .notInstalled) == .notInstalled)
        #expect(ProviderCheck.problem(of: .notSignedIn) == .notSignedIn)
        #expect(ProviderCheck.problem(of: .incompatibleVersion) == .outdated)
        #expect(ProviderCheck.problem(of: .newerVersion) == .tooNew)
        #expect(ProviderCheck.problem(of: .ready) == nil)
    }
}
