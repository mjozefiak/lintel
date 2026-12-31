import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import MeetingsPlugin

extension MeetingsPlugin {
    /// The plugin on a Mac with this much memory, whatever the one that runs the test has.
    static func onAMac(
        gibibytes: UInt64, _ context: PluginContext, authorizer: (any MicrophoneAuthorizer)? = nil
    ) -> MeetingsPlugin {
        MeetingsPlugin(context: context, authorizer: authorizer, physicalMemory: gibibytes << 30)
    }

    /// The declared usage of a kind that is not the actions model's. By kind, never by place: from 48 GB the actions
    /// model stands first.
    func usage(_ kind: ModelKind) throws -> ModelUsage {
        try #require(modelUsage.first { $0.kind == kind && $0.packageID != LLMModelCatalog.actionsModel.id })
    }

    /// The kinds declared on a Mac with this much memory, in order: the actions model first where the Mac runs it.
    static func declaredKinds(gibibytes: UInt64) -> [ModelKind] {
        (gibibytes >= 48 ? [.llm] : []) + [.speech, .diarization, .llm]
    }
}

/// Spec `2026-11-04-lintel-main-window`, step 3.2: the models Meetings declares for the shell's Models pane.
@MainActor
@Suite struct MeetingsModelUsageTests {
    @Test(arguments: [UInt64(16), 64])
    func declaresSpeechDiarizationAndTheNotesModel(gibibytes: UInt64) throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        let usages = plugin.modelUsage
        #expect(usages.map(\.kind) == MeetingsPlugin.declaredKinds(gibibytes: gibibytes))
        #expect(usages.contains { $0.packageID == LLMModelCatalog.actionsModel.id } == (gibibytes >= 48))
        let speech = try plugin.usage(.speech)
        #expect(speech.packageID == ModelCatalog.parakeetUltra.id)
        #expect(speech.isRequired && speech.isSelected)
        #expect(speech.chooseFolder != nil)
        let diarization = try plugin.usage(.diarization)
        #expect(diarization.packageID == ModelCatalog.diarizationCommunity1.id)
        #expect(!diarization.isRequired)
        // `diarization` is on by default.
        #expect(diarization.isSelected)
        #expect(diarization.chooseFolder != nil)
        let notes = try plugin.usage(.llm)
        #expect(notes.packageID == LLMModelCatalog.defaultModel.id || LLMModelCatalog.model(id: notes.packageID) != nil)
        #expect(!notes.isRequired)
        // Notes are on by default (#252); the model is still only offered, never required.
        #expect(notes.isSelected)
        #expect(notes.chooseFolder == nil)
    }

    @Test(arguments: [UInt64(16), 64])
    func selectionFollowsTheSettings(gibibytes: UInt64) throws {
        let harness = try MeetingsHarness(settings: [
            "plugins.meetings.diarization": .bool(false), "plugins.meetings.notesEnabled": .bool(false),
            "plugins.meetings.speechModel": .string(ModelCatalog.whisperLargeV3Turbo.id),
        ])
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        #expect(try plugin.usage(.speech).packageID == ModelCatalog.whisperLargeV3Turbo.id)
        #expect(try !plugin.usage(.diarization).isSelected)
        #expect(try !plugin.usage(.llm).isSelected)
    }

    @Test(arguments: [UInt64(16), 64])
    func chooseFolderWritesThePluginsOwnFolderKeys(gibibytes: UInt64) throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        let folder = harness.directory.url.appending(path: "hand", directoryHint: .isDirectory)
        try plugin.usage(.speech).chooseFolder?(folder)
        try plugin.usage(.diarization).chooseFolder?(folder)
        #expect(plugin.settings.speechModelFolder?.path == folder.path)
        #expect(plugin.settings.diarizationModelFolder?.path == folder.path)
        // Owner decision 6.6c: the chosen folders are reported, so the Models pane shows their state.
        #expect(try plugin.usage(.speech).customFolder?.path == folder.path)
        #expect(try plugin.usage(.diarization).customFolder?.path == folder.path)
        #expect(try plugin.usage(.llm).customFolder == nil)
    }

    @Test(arguments: [UInt64(16), 64])
    func aChosenSpeechFolderIsNotRequired(gibibytes: UInt64) throws {
        let harness = try MeetingsHarness(settings: [
            "plugins.meetings.speechModelFolder": .string(FileManager.default.temporaryDirectory.path)
        ])
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        // The plugin loads the folder, so the downloaded copy is not needed; the pane shows the folder's state.
        #expect(try !plugin.usage(.speech).isRequired)
        #expect(try plugin.usage(.speech).isSelected)
    }

    @Test(arguments: [UInt64(16), 64])
    func anActiveMeetingHoldsTheSpeechAndTheDiarizationModel(gibibytes: UInt64) async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        plugin.activity.begin()
        defer { plugin.activity.end() }
        #expect(try await plugin.usage(.speech).isInUse())
        #expect(try await plugin.usage(.diarization).isInUse())
    }

    @Test(arguments: [UInt64(16), 64])
    func theNotesModelIsFreeWhileNoNotesRun(gibibytes: UInt64) async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        // Not installed and no job queued: nothing holds it.
        #expect(try await plugin.usage(.llm).isInUse() == false)
    }

    @Test(arguments: [UInt64(16), 64])
    func aRemovalReservationBlocksStartingARecording(gibibytes: UInt64) async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin.onAMac(gibibytes: gibibytes, harness.context)
        let hud = RecordingHUD()
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.hud = hud
            dependencies.speechModel = { .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model")) }
            dependencies.makeSession = { _ in ScriptedSession(ScriptedSession.Behaviour()) }
        }
        try await plugin.activate()
        let controller = try #require(plugin.controller)
        // The Models pane holds every speech usage's reservation while it removes a model.
        let release = try plugin.usage(.speech).reserveRemoval()
        #expect(plugin.activity.isRemovingModel)
        controller.start()
        #expect(hud.last == .problem(.modelBeingRemoved))
        #expect(controller.phase == .idle)
        release()
        #expect(!plugin.activity.isRemovingModel)
        await plugin.deactivate()
    }
}
