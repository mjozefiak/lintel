import Foundation
import GRDB
import LintelKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// LIN-124: the model of the actions needs Claude Code 2.1.354 or later. An older one is asked to be updated and gets
/// nothing of a meeting; the notes go on with it; a version nobody can read is treated as before.
@MainActor @Suite struct ActionsProgramVersionTests {
    /// Claude Code as its two probes show it: `version` for `--version`, signed in.
    private final class Program: ProviderProcessRunning, @unchecked Sendable {
        private let state: Mutex<(version: String, contentRuns: Int)>

        init(_ version: String) { state = Mutex((version, 0)) }

        var contentRuns: Int { state.withLock { $0.contentRuns } }
        func update(to version: String) { state.withLock { $0.version = version } }

        func runContent(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
            state.withLock { $0.contentRuns += 1 }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }

        func runProbe(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
            let version = state.withLock { $0.version }
            let text = spec.arguments == ["--version"] ? version : #"{"loggedIn":true}"#
            return ProviderProcessOutput(stdout: Data(text.utf8), stderr: Data(), exitCode: 0, ending: .exited)
        }
    }

    private struct Rig {
        let rig: ActionsRig
        let runner: ProviderRunner
        let asked = Shared<[Int64]>([])

        @MainActor init(
            _ program: Program, settings: [String: SettingValue] = ProviderFixtures.chosen,
            consent: ClaudeNotesConsent = .everyChoiceCoversActions
        ) throws {
            let asked = asked
            let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
                asked.update { $0.append(material.document.id) }
                return ActionsFixtureSet.detection(for: material)
            }
            let runner = ProviderRunner(
                system: ProviderSystem(locator: QuietProviderLocator(), process: program),
                descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)],
                cachesDirectory: try TestDirectory.make("actions-version"), gate: ProviderGate(),
                temporaryDirectory: try TestDirectory.make("actions-version-work"))
            self.runner = runner
            rig = try ActionsRig(detector, settings: settings) {
                $0.notesConsent = consent
                $0.looksAtProgram { await runner.report(of: .claudeCode, lane: $0) }
            }
        }

        @MainActor func meeting() async throws -> Int64 {
            await rig.service.start()
            let id = try await rig.meeting()
            try rig.store.write {
                try $0.execute(
                    sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [1_800_000_000.0 - 600, id])
            }
            rig.notesStored(id)
            await rig.settle()
            return id
        }

        @MainActor func board(_ id: Int64) throws -> ActionAssistantProblem? {
            rig.service.board.problem(of: try rig.uuid(id))
        }
    }

    @Test(arguments: ["2.1.353 (Claude Code)", "2.1.328 (Claude Code)", "2.0.14 (Claude Code)"])
    func anOlderProgramIsToUpdateAndGetsNothing(version: String) async throws {
        let program = Program(version)
        let it = try Rig(program)

        let id = try await it.meeting()

        #expect(try it.rig.status(id) == .failed)
        #expect(try it.board(id) == .outdated)
        #expect(it.asked.get().isEmpty)
        #expect(program.contentRuns == 0)
        #expect(try it.rig.actions(id).isEmpty)

        program.update(to: "2.1.354 (Claude Code)")
        #expect(await it.rig.service.retry(id))
        await it.rig.settle()

        #expect(try it.rig.status(id) == .ok)
        #expect(it.asked.get() == [id])
        #expect(try it.board(id) == nil)
    }

    @Test(arguments: ["2.1.354 (Claude Code)", "2.1.358 (Claude Code)"])
    func theMinimumAndLaterOnesLook(version: String) async throws {
        let it = try Rig(Program(version))

        let id = try await it.meeting()

        #expect(try it.rig.status(id) == .ok)
        #expect(it.asked.get() == [id])
    }

    /// As before: the search runs, and only a failed one says that the program is too old.
    @Test func aVersionNobodyCanReadStopsNoSearch() async throws {
        let it = try Rig(Program("a build of my own"))

        let id = try await it.meeting()

        #expect(try it.rig.status(id) == .ok)
        #expect(it.asked.get() == [id])
    }

    @Test func choosingClaudeWithAnOlderProgramStoresNothing() async throws {
        // The notes' choice of Claude is not the consent: the meeting waits for the yes.
        let it = try Rig(Program("2.1.353 (Claude Code)"), consent: .notesOnly)
        let id = try await it.meeting()
        #expect(try it.rig.status(id) == .needsWriter)

        await #expect(throws: ActionAssistantProblem.outdated) {
            _ = try await it.rig.service.allowActions(id, with: .anthropic)
        }

        #expect(it.rig.settings.actionsWriterChoice == .none)
    }

    /// The notes ask for no model version: the same program is ready for them.
    @Test func theNotesKeepAnOlderProgram() async throws {
        let program = Program("2.1.328 (Claude Code)")
        let it = try Rig(program)
        let report = await it.runner.report(of: .claudeCode)
        #expect(report.status == .ready)
        #expect(ProviderCheck.problem(of: report.status) == nil)

        let notes = try NotesServiceRig(settings: ProviderFixtures.chosen, providerRunner: it.runner)
        await notes.start()
        let id = try await notes.addMeeting()
        notes.library.meetingReady(id)
        #expect(await notes.settle())

        #expect(try notes.record(id).status == .ok)
        #expect(program.contentRuns == 1)
    }

    /// Only a version that was read can be too old; the DEBUG state "ready" is not one.
    @Test func onlyAReadVersionIsTooOld() async throws {
        func report(_ version: String?) -> ProviderStatusReport {
            ProviderStatusReport(status: .ready, version: version)
        }
        #expect(ProviderCheck.isTooOldForActions(report("2.1.353")))
        #expect(!ProviderCheck.isTooOldForActions(report("2.1.354")))
        #expect(!ProviderCheck.isTooOldForActions(report("2.2.0")))
        #expect(!ProviderCheck.isTooOldForActions(report(nil)))
        #expect(
            ProviderCheck.actionsProblem(of: ProviderStatusReport(status: .notSignedIn, version: "2.1.353"))
                == .outdated)

        var values = ProviderFixtures.chosen
        values["plugins.meetings.qaProviderStatus"] = .string("ready")
        let it = try Rig(Program("2.1.300"), settings: values)
        let forced = await ProviderCheck.report(of: .claudeCode, runner: nil, settings: it.rig.settings)
        #expect(ProviderCheck.actionsProblem(of: forced) == nil)
    }
}
