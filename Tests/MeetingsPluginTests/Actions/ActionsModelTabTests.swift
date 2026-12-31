import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// The model on this Mac as a meeting's tab offers it, through the plugin's own wiring. Every name is invented.
@MainActor
@Suite struct ActionsModelTabTests {
    /// A click drawn over a model that is not there chooses nothing, and after "Not now" the model is not offered.
    @Test func theTabChoosesOnlyWhatIsOnTheMac() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let id = try rig.insert(endedAt: Date().addingTimeInterval(1))
        _ = try rig.store.beginNotes(id)
        try rig.store.finishNotes(
            id, markdown: "Notes.", status: .ok, promptVersion: "p", model: "m", droppedCount: 0, generatedAt: Date())
        rig.plugin.actions.notesStored(id, origin: .builtIn)
        await rig.settle()
        let note = try rig.key(id)
        guard case .download? = await rig.source.modelChoice(for: note)?.state else {
            Issue.record("the download is not offered")
            return
        }
        await rig.source.useModel(for: note)
        #expect(!rig.stored("actionsWriter"))

        await rig.source.declineAssistantChoice(for: note)
        #expect(await rig.source.modelChoice(for: note) == nil)
        await rig.stop()
    }

    /// "Use This Mac" clicked on the tab of a meeting too old to go by itself searches that meeting.
    @Test func useThisMacOnAnOlderMeetingsTabSearchesIt() async throws {
        let harness = try MeetingsHarness(
            settings: ["plugins.meetings.notesEnabled": .bool(true)], releasedFeatures: [MeetingsPlugin.actionsFeature])
        let model = LLMModelCatalog.actionsModel
        let folder = harness.context.modelsDirectory.appending(
            path: "llm/\(model.package.id)", directoryHint: .isDirectory)
        let file = try #require(model.fileURL(in: folder))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(model.package.totalBytes))
        try handle.close()

        let starts = Shared(0)
        let nothing = PipelineFixtures.answer([]).text
        let scripted = ScriptedLLM { _, _, _ in
            starts.update { $0 += 1 }
            return GenerationResult(text: nothing, stoppedByTokenLimit: false)
        }
        var system = MeetingsSystem.quiet
        let runner = ProviderFixtures.runner(CountingProviderProcess(), gate: ProviderGate())
        system.makeProviderRunner = { _, _ in runner }
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: system,
            adjustActionsDependencies: { dependencies in
                dependencies.settings = MeetingsSettings(harness.context.settings, physicalMemory: 64 << 30)
                var detector = ActionsDetector.Dependencies(
                    targets: { PipelineFixtures.targets }, runner: runner, modelFile: dependencies.modelFile)
                detector.lease = LLMLease()
                detector.makeRuntime = { scripted }
                dependencies.detector = ActionsDetector(detector)
            }, physicalMemory: 64 << 30)
        try await plugin.activate()
        // Waiting since before this start: inserted after it, and nothing told of it.
        let store = try #require(plugin.library.store)
        let ended = Date().addingTimeInterval(-72 * 3600)
        let id = try store.insertMeeting(uuid: "old", startedAt: ended, speechModelID: "m", status: .ready)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes.", status: .ok, promptVersion: "p", model: "m", droppedCount: 0, generatedAt: ended)
        try store.write { db in
            try db.execute(
                sql: "UPDATE meeting SET actions_status = 'needsWriter', ended_at = ? WHERE id = ?",
                arguments: [ended.timeIntervalSince1970, id])
        }
        let note = NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: "old")
        plugin.actions.libraryChanged()
        #expect(await pollUntil("the meeting seen") { plugin.actions.board.status(of: "old") != .none })
        #expect(await plugin.actionSource.modelChoice(for: note)?.state == .downloaded)
        #expect(starts.get() == 0)

        await plugin.actionSource.useModel(for: note)
        #expect(
            await pollUntil("the meeting searched") {
                !plugin.actions.isBusy && (try? store.actionsStatus(of: id)) == .empty
            })
        #expect(starts.get() == 1)
        await plugin.deactivate()
    }
}
