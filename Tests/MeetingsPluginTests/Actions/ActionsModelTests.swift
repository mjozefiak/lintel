import Foundation
import GRDB
import LintelKit
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// LIN-124: Claude looks for actions on one measured model, whatever model the user chose for the notes, and on no
/// other one.
@MainActor @Suite struct ActionsModelTests {
    private static let modelKey = "plugins.meetings.notesProviderModel"

    /// The exact version, in one place. It passes the runner's check of a model id and is in no menu: the notes are
    /// still offered what they were.
    @Test func theModelOfTheActionsIsOneExactVersionInNoMenu() throws {
        let model = ActionsWriterPolicy.claudeSelection.model
        #expect(ActionsWriterPolicy.claudeSelection == ActionsFixtureSet.actionsSelection)
        #expect(model == "claude-sonnet-5-6")
        #expect(ProviderDescriptor.isValidModelID(model))
        let descriptor = ProviderDescriptor.claudeCode
        #expect(descriptor.models.map(\.id) == ["sonnet", "opus", "fable"])
        #expect(descriptor.defaultModelID == "sonnet")
        let argv = try descriptor.arguments(model: model, systemPrompt: "x")
        #expect(descriptor.isolationProblems(arguments: argv).isEmpty)
        #expect(argv.firstIndex(of: "--model").map { argv[$0 + 1] } == model)
    }

    /// A rig whose detection sends one real request through the runner, so the argv shows the model.
    private struct Sent {
        let rig: ActionsRig
        let process: CountingProviderProcess
        let writers: Shared<[ActionsWriter]>
        let decisions: Shared<[ProviderDecision]>
        let clock = LintelTestSupport.TestClock()

        @MainActor init(
            notesModel: String, process: CountingProviderProcess = CountingProviderProcess(answer: "{}")
        ) throws {
            var settings = ProviderFixtures.chosen
            settings[ActionsModelTests.modelKey] = .string(notesModel)
            let runner = ProviderFixtures.runner(process, gate: ProviderGate())
            let writers = Shared<[ActionsWriter]>([])
            let decisions = Shared<[ProviderDecision]>([])
            let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                let decision = await authorization.decision()
                writers.update { $0.append(authorization.writer) }
                decisions.update { $0.append(decision) }
                _ = try await ActionsProviderCall(runner: runner, authorization: authorization)
                    .run([ChatMessage(role: "user", content: "x")])
                return ActionsFixtureSet.detection(for: material)
            }
            let clock = clock
            rig = try ActionsRig(detector, settings: settings) { $0.sleep = clock.sleeper }
            self.process = process
            self.writers = writers
            self.decisions = decisions
        }

        /// The model of every process with content, in the order they started.
        var models: [String] {
            process.specs.compactMap { spec in
                spec.arguments.firstIndex(of: "--model").map { spec.arguments[$0 + 1] }
            }
        }

        @MainActor func mark(_ id: Int64) throws -> String? {
            try rig.store.read {
                try String.fetchOne($0, sql: "SELECT actions_writer FROM meeting WHERE id = ?", arguments: [id])
            }
        }

        /// A meeting that ended a moment before the service's time.
        @MainActor func meeting(provider: String? = "claude-code") async throws -> Int64 {
            let id = try await rig.meeting(provider: provider)
            try rig.store.write {
                try $0.execute(
                    sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [1_800_000_000.0 - 600, id])
            }
            return id
        }

        /// What the user's choice of a notes model left in the settings: nothing of the actions changes it.
        var notesModel: String? { rig.settings.notesProviderSelection?.model }
    }

    @Test(arguments: ["sonnet", "opus", "fable"], [false, true])
    func claudeLooksForActionsOnTheMeasuredModel(notesModel: String, chosenForActions: Bool) async throws {
        let it = try Sent(notesModel: notesModel)
        if chosenForActions { it.rig.settings.setActionsWriterChoice(.claude) }
        await it.rig.service.start()
        let id = try await it.meeting()

        it.rig.notesStored(id, NotesProviderSelection(provider: .claudeCode, model: notesModel))
        await it.rig.settle()

        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])
        #expect(it.writers.get() == [.provider(ActionsFixtureSet.actionsSelection)])
        // The writer the job was made with is the one the authorization still finds.
        #expect(it.decisions.get() == [.allowed])
        #expect(try it.mark(id) == ActionsFixtureSet.actionsMark)
        #expect(it.notesModel == notesModel)
    }

    /// Notes written on this Mac, Claude chosen for the actions: the model chosen for notes earlier is not taken.
    @Test(arguments: ["sonnet", "opus", "fable", "haiku"])
    func notesOfThisMacWithClaudeForActionsUseTheMeasuredModel(notesModel: String) async throws {
        let it = try Sent(notesModel: notesModel)
        it.rig.settings.setActionsWriterChoice(.claude)
        await it.rig.service.start()
        let id = try await it.meeting(provider: nil)

        it.rig.service.notesStored(id, origin: .builtIn)
        await it.rig.settle()

        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])
        #expect(try it.mark(id) == ActionsFixtureSet.actionsMark)
    }

    /// A stored model the menu does not offer is no provider for the notes, so without a choice for actions it brings
    /// none either: the measured model turns actions on for nobody.
    @Test(arguments: ["haiku", "claude-sonnet-5-6", ""])
    func aNotesModelThatIsNotOfferedStillBringsNoActions(notesModel: String) async throws {
        let it = try Sent(notesModel: notesModel)
        await it.rig.service.start()
        let id = try await it.meeting()

        it.rig.notesStored(id, NotesProviderSelection(provider: .claudeCode, model: notesModel))
        await it.rig.settle()

        #expect(it.models.isEmpty && it.writers.get().isEmpty)
        #expect(try it.rig.status(id) == ActionsStatus.none)
    }

    /// The account or Claude does not have the model: the meeting fails with the sentence for it, and Try Again asks
    /// for the same model. No other one is taken.
    @Test(arguments: [
        "There's an issue with the selected model (claude-sonnet-5-6). It may not exist or you may not have access to it.",
        "Claude Sonnet is not available with the Claude Pro plan.",
    ])
    func aModelThatIsNotThereFailsAndNoOtherOneIsTried(answer: String) async throws {
        let process = CountingProviderProcess { _, _ in ProviderFixtures.output(answer: answer, isError: true) }
        let it = try Sent(notesModel: "opus", process: process)
        await it.rig.service.start()
        let id = try await it.meeting()
        let uuid = try it.rig.uuid(id)

        it.rig.notesStored(id, NotesProviderSelection(provider: .claudeCode, model: "opus"))
        await it.rig.settle()

        #expect(try it.rig.status(id) == .failed)
        #expect(it.rig.service.board.problem(of: uuid) == .modelNotAvailable)
        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])

        #expect(await it.rig.service.retry(id))
        await it.rig.settle()

        #expect(try it.rig.status(id) == .failed)
        #expect(it.models == Array(repeating: ActionsFixtureSet.actionsSelection.model, count: 2))
        #expect(try it.rig.actions(id).isEmpty)
    }

    // MARK: Which model answered

    /// An answer of the CLI that names these models as the ones that worked; `nil` leaves the field out.
    private static func answering(_ models: [String]?) -> CountingProviderProcess {
        CountingProviderProcess { _, _ in
            ProviderFixtures.output(
                answer: "{}",
                modelUsage: models.map { Dictionary(uniqueKeysWithValues: $0.map { ($0, ["inputTokens": 1]) }) })
        }
    }

    /// The meeting of `it` after its notes were stored and the search ended.
    private static func searched(_ it: Sent) async throws -> Int64 {
        await it.rig.service.start()
        let id = try await it.meeting()
        it.rig.notesStored(id, NotesProviderSelection(provider: .claudeCode, model: "opus"))
        await it.rig.settle()
        return id
    }

    /// Among the names, exact or with a date or a window, helpers beside it or not; or no names at all, which is not
    /// held against the answer.
    @Test(
        arguments: [
            ["claude-sonnet-5-6"], ["claude-sonnet-5-6-20261001"], ["claude-sonnet-5-6[1m]"],
            ["claude-haiku-5-5", "claude-sonnet-5-6"], [], nil,
        ] as [[String]?])
    func anAnswerOfTheModelOfTheActionsMakesCards(models: [String]?) async throws {
        let it = try Sent(notesModel: "opus", process: Self.answering(models))

        let id = try await Self.searched(it)

        #expect(try it.rig.status(id) == .ok)
        #expect(try !it.rig.actions(id).isEmpty)
    }

    @Test(arguments: [["claude-sonnet-5-5"], ["claude-opus-5-6", "claude-haiku-5-5"]])
    func anAnswerOfAnotherModelMakesNoCard(models: [String]) async throws {
        let it = try Sent(notesModel: "opus", process: Self.answering(models))

        let id = try await Self.searched(it)

        #expect(try it.rig.status(id) == .failed)
        #expect(it.rig.service.board.problem(of: try it.rig.uuid(id)) == .modelNotAvailable)
        #expect(try it.rig.actions(id).isEmpty)
        #expect(it.process.contentRuns == 1, "no other model is tried")
    }

    /// What Claude Code prints for a model that does not exist: `subtype` still says success, `modelUsage` is empty and
    /// the exit code is 1.
    @Test func aModelThatDoesNotExistFailsWithTheSentenceForIt() async throws {
        let stdout = """
            {"type":"result","subtype":"success","is_error":true,"api_error_type":"not_found_error",\
            "modelUsage":{},"result":"There's an issue with the selected model (claude-sonnet-5-6). It may not exist \
            or you may not have access to it. Run --model to pick a different model."}
            """
        let process = CountingProviderProcess { _, _ in
            ProviderProcessOutput(stdout: Data(stdout.utf8), stderr: Data(), exitCode: 1, ending: .exited)
        }
        let it = try Sent(notesModel: "opus", process: process)

        let id = try await Self.searched(it)

        #expect(try it.rig.status(id) == .failed)
        #expect(it.rig.service.board.problem(of: try it.rig.uuid(id)) == .modelNotAvailable)
        #expect(try it.rig.actions(id).isEmpty)
    }

    // MARK: What an earlier build left behind, with Opus chosen for the notes

    /// A meeting that waited for a writer is taken up again after the start, on the measured model.
    @Test(arguments: [false, true])
    func aWaitingMeetingOfAnEarlierStartRunsOnTheMeasuredModel(chosenForActions: Bool) async throws {
        let it = try Sent(notesModel: "opus")
        if chosenForActions { it.rig.settings.setActionsWriterChoice(.claude) }
        let id = try await it.meeting()
        try it.rig.store.write {
            try $0.execute(sql: "UPDATE meeting SET actions_status = 'needsWriter' WHERE id = ?", arguments: [id])
        }

        await it.rig.service.start()
        await it.clock.waitForSleepers(1)
        it.clock.advance(by: .seconds(15))
        await it.rig.detector.started.wait(atLeast: 1)
        await it.rig.settle()

        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])
        #expect(try it.rig.status(id) == .ok)
    }

    /// A search the earlier build was closed under is not lost: the tab says so, and its click runs the measured model.
    @Test func aSearchTheEarlierBuildLeftRunningIsOfferedAgainAndRunsOnTheMeasuredModel() async throws {
        let it = try Sent(notesModel: "opus")
        let id = try await it.meeting()
        let uuid = try it.rig.uuid(id)
        _ = try it.rig.store.beginDetection(id)
        it.rig.settings.setActionsSearching(uuid, true)
        it.rig.library.close()
        it.rig.library.open()

        await it.rig.service.start()

        #expect(try it.rig.status(id) == ActionsStatus.none)
        #expect(it.rig.service.board.isInterrupted(uuid))
        #expect(it.models.isEmpty, "nothing looks again by itself")

        #expect(await it.rig.service.retry(id))
        await it.rig.settle()

        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])
        #expect(try it.rig.status(id) == .ok)
    }

    /// A search that failed on Opus is tried again on the measured model.
    @Test func aFailedSearchOfTheEarlierBuildIsTriedAgainOnTheMeasuredModel() async throws {
        let it = try Sent(notesModel: "opus")
        let id = try await it.meeting()
        _ = try it.rig.store.beginDetection(id)
        _ = try it.rig.store.settleDetection(id, as: .failed)
        await it.rig.service.start()

        #expect(await it.rig.service.retry(id))
        await it.rig.settle()

        #expect(it.models == [ActionsFixtureSet.actionsSelection.model])
        #expect(try it.rig.status(id) == .ok)
    }
}
