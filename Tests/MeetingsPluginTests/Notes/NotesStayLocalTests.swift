import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// "Write on This Mac" is a decision about the meeting: nothing that follows from that job sends the meeting to the
/// provider. Fake process and scripted model, nothing real starts.
@MainActor
@Suite struct NotesStayLocalTests {
    private typealias W = NamesWiring

    /// Holds whoever comes to it until the test opens it; a cancelled one ends there.
    private struct Gate: Sendable {
        let reached = Flag()
        let opened = Flag()

        func hold() async throws {
            reached.set()
            while !opened.isSet { try await Task.sleep(for: .milliseconds(2)) }
        }
    }

    /// The first provider process waits at the gate.
    private func provider(_ gate: Gate) -> CountingProviderProcess {
        CountingProviderProcess { call, _ in
            if call == 1 { try await gate.hold() }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
    }

    /// The first request of the built-in model waits at the gate.
    private static func held(_ gate: Gate) -> ScriptedLLM.Handler {
        { call, messages, maxTokens in
            if call == 1 { try await gate.hold() }
            return try await NotesFake.standard(call, messages, maxTokens)
        }
    }

    private func rig(
        _ process: CountingProviderProcess, settings: [String: SettingValue] = ProviderFixtures.chosen,
        handler: @escaping ScriptedLLM.Handler = NotesFake.standard,
        adjust: (inout NotesService.Dependencies, MeetingsLibrary) -> Void = { _, _ in }
    ) async throws -> NotesServiceRig {
        let rig = try NotesServiceRig(
            settings: settings, handler: handler, providerRunner: ProviderFixtures.runner(process), adjust: adjust)
        await rig.start()
        return rig
    }

    private func rename(_ rig: NotesServiceRig, _ id: Int64) async throws {
        let speaker = try #require(try rig.document(id).speakers.first).id
        try await rig.perform { try $0.renameSpeaker(speaker, label: "Zofia") }
    }

    private func expectLocal(_ rig: NotesServiceRig, _ id: Int64, sourceLocation: SourceLocation = #_sourceLocation)
        throws
    {
        let record = try rig.record(id)
        #expect(record.provider == nil, "written on this Mac", sourceLocation: sourceLocation)
        #expect(record.status == .ok, sourceLocation: sourceLocation)
    }

    @Test func theRewriteAfterARenameStaysOnThisMac() async throws {
        let gate = Gate()
        let process = CountingProviderProcess()
        let rig = try await rig(process, handler: Self.held(gate))
        let id = try await rig.addMeeting()
        rig.service.writeOnThisMac(id)
        #expect(await gate.reached.wait())
        try await rename(rig, id)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 0)
        try expectLocal(rig, id)
    }

    @Test func regenerateWhileThisMacWritesStaysOnThisMac() async throws {
        let gate = Gate()
        let process = CountingProviderProcess()
        let rig = try await rig(process, handler: Self.held(gate))
        let id = try await rig.addMeeting()
        rig.service.writeOnThisMac(id)
        #expect(await gate.reached.wait())
        rig.service.regenerate(id)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 0)
        try expectLocal(rig, id)
    }

    @Test func theClickStopsAProviderJobThatIsReadingTheNames() async throws {
        let gate = Gate()
        let process = provider(gate)
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.selfName"] = .string(W.owner)
        let rig = try await rig(process, settings: settings, handler: W.answering())
        let id = try await W.addMeeting(rig)
        rig.service.regenerate(id)
        #expect(await gate.reached.wait())
        rig.service.writeOnThisMac(id)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1, "only the process that ran when the button was clicked")
        try expectLocal(rig, id)
    }

    @Test func aQueuedProviderJobBecomesLocalAndKeepsItsPlace() async throws {
        let gate = Gate()
        let model = Shared<ScriptedLLM?>(nil)
        let builtInHadRun = Shared(false)
        let process = CountingProviderProcess { call, _ in
            if call == 1 { try await gate.hold() }
            if call == 2 {
                let ran = model.get()?.calls.isEmpty == false
                builtInHadRun.update { $0 = ran }
            }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let rig = try await rig(process)
        model.update { $0 = rig.llm }
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        let third = try await rig.addMeeting()
        rig.service.regenerate(first)
        #expect(await gate.reached.wait())
        rig.service.regenerate(second)
        rig.service.regenerate(third)
        rig.service.writeOnThisMac(second)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 2, "the first and the third meeting")
        #expect(builtInHadRun.get(), "the second meeting was written before the third")
        try expectLocal(rig, second)
        #expect(try rig.record(first).provider == "claude-code")
        #expect(try rig.record(third).provider == "claude-code")
    }

    /// The model arrives while the local job looks for it, and the provider is chosen before the job ends.
    @Test func theRewriteAfterTheModelArrivedStaysOnThisMac() async throws {
        let gate = Gate()
        let holdNextLookup = Shared(false)
        let process = CountingProviderProcess()
        let rig = try await rig(
            process, settings: ["plugins.meetings.notesEnabled": .bool(true)],
            adjust: { dependencies, _ in
                let file = dependencies.modelFile
                dependencies.modelFile = { model in
                    var hold = false
                    holdNextLookup.update {
                        hold = $0
                        $0 = false
                    }
                    if hold { try? await gate.hold() }
                    return await file(model)
                }
            })
        rig.file.update { $0 = nil }
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await rig.settle())
        holdNextLookup.update { $0 = true }
        rig.service.writeOnThisMac(id)
        #expect(await gate.reached.wait())
        rig.file.update { $0 = URL(filePath: "/models/llm/notes-test.gguf") }
        await rig.service.refreshAvailability()
        rig.settings.setNotesProvider(NotesProviderSelection(provider: .claudeCode, model: "sonnet"))
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 0)
        try expectLocal(rig, id)
    }

    @Test func anotherChoiceAfterTheClickLeavesTheMeetingOnThisMac() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.regenerate(id)
        #expect(await gate.reached.wait())
        rig.service.writeOnThisMac(id)
        rig.settings.setNotesProvider(NotesProviderSelection(provider: .claudeCode, model: "opus"))
        rig.service.selectionChanged()
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        try expectLocal(rig, id)
    }

    @Test func withoutAModelTheClickAsksForItAndSendsNothingMore() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        rig.file.update { $0 = nil }
        let id = try await rig.addMeeting()
        rig.service.regenerate(id)
        #expect(await gate.reached.wait())
        rig.service.writeOnThisMac(id)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        #expect(rig.modelsOpened.get().count == 1)
    }

    /// The decision is for that job: a later "Try Again" or ⌘R uses the chosen provider again.
    @Test func aLaterRegenerateUsesTheProviderAgain() async throws {
        let process = CountingProviderProcess()
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.writeOnThisMac(id)
        #expect(await rig.settle())
        #expect(process.contentRuns == 0)
        rig.service.regenerate(id)
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        #expect(try rig.record(id).provider == "claude-code")
    }
}
