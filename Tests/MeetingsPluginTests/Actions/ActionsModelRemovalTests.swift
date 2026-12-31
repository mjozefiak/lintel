import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

private let actionsModel = LLMModelCatalog.actionsModel

/// The actions model on this Mac: what Settings → Models is told about it, and what its removal leaves.
@MainActor
@Suite("Meetings: the actions model in Models", .timeLimit(.minutes(10)))
struct ActionsModelRemovalTests {
    private static func usage(of plugin: MeetingsPlugin) -> ModelUsage? {
        plugin.modelUsage.first { $0.packageID == actionsModel.id }
    }

    private static func plugin(
        _ harness: MeetingsHarness, released: Bool = true, memory: UInt64 = 64 << 30
    ) -> MeetingsPlugin {
        MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: .quiet,
            adjustActionsDependencies: { $0.isReleased = released }, physicalMemory: memory)
    }

    @Test func theModelIsNamedOnlyWithTheActionsReleasedOnAMacThatCanRunIt() throws {
        let harness = try MeetingsHarness()
        let usage = try #require(Self.usage(of: Self.plugin(harness)))
        #expect(String(localized: usage.role) == "Meeting actions")
        #expect(usage.kind == .llm && !usage.isRequired)
        #expect(Self.usage(of: Self.plugin(harness, released: false)) == nil)
        #expect(Self.usage(of: Self.plugin(harness, memory: 32 << 30)) == nil)
    }

    @Test(
        arguments: [
            // Without the choice the model finds nothing, whatever is downloaded.
            ([String: SettingValue](), false),
            (["plugins.meetings.actionsWriter": .string("thisMac")], true),
            (["plugins.meetings.actionsWriter": .string("claude")], false),
            (["plugins.meetings.actionsEnabled": .bool(false)], false),
            (ProviderFixtures.chosen, false),
        ])
    func theModelIsChosenWhileItFindsTheActions(settings: [String: SettingValue], isChosen: Bool) throws {
        let harness = try MeetingsHarness(settings: settings)
        #expect(Self.usage(of: Self.plugin(harness))?.isSelected == isChosen)
    }

    @Test func theModelIsInUseWhileActionsAreBeingFound() async throws {
        let harness = try MeetingsHarness(settings: ["plugins.meetings.actionsWriter": .string("thisMac")])
        let release = LintelTestSupport.Latch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            guard await release.wait() else { throw ActionsDetectionFailure.cancelled }
            return ActionsFixtureSet.detection(for: material)
        }
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: .quiet,
            adjustActionsDependencies: {
                $0.isReleased = true
                $0.detector = detector
                $0.modelFile = { _ in URL(filePath: "/invented/actions.gguf") }
            }, physicalMemory: 64 << 30)
        try await plugin.activate()
        let usage = try #require(Self.usage(of: plugin))
        #expect(await usage.isInUse() == false)

        let store = try #require(plugin.library.store)
        let id = try await ActionsRig.seed(
            store, notes: .ok, provider: nil, startedAt: Date().addingTimeInterval(-60))
        plugin.actions.notesStored(id, origin: .builtIn)
        await detector.started.wait(atLeast: 1)
        #expect(await usage.isInUse())

        release.open()
        await plugin.deactivate()
    }

    /// Removing the chosen model changes no choice: nothing goes to Claude, which writes the notes here and could be
    /// asked, and nothing to another model, whose file is there.
    @Test(
        arguments: [
            (["plugins.meetings.actionsWriter": SettingValue.string("thisMac")], true),
            (["plugins.meetings.actionsWriter": .string("thisMac")], false),
        ])
    func afterTheModelIsRemovedNobodyElseFindsTheActions(
        choice: [String: SettingValue], notesByClaude: Bool
    ) async throws {
        let directory = try TemporaryDirectory()
        let downloader = PausingDownloader(bytes: Data(repeating: 7, count: 4_000))
        downloader.release.open()
        let manager = ModelManager(
            directory: directory.url.appending(path: "llm", directoryHint: .isDirectory), downloader: downloader,
            availableSpace: { _ in Int.max })
        let package = PausingDownloader.package(for: downloader.bytes)
        _ = try await manager.install(package) { _ in }

        let writers = Shared<[ActionsWriter]>([])
        let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
            writers.update { $0.append(authorization.writer) }
            return ActionsFixtureSet.detection(for: material)
        }
        let settings = (notesByClaude ? ProviderFixtures.chosen : [:]).merging(choice) { _, new in new }
        let rig = try ActionsRig(detector, settings: settings) {
            $0.modelFile = { model in
                guard model.id == actionsModel.id else { return URL(filePath: "/invented/other.gguf") }
                return await manager.location(of: package).folder?.appending(path: "weights.gguf")
            }
        }
        func meetingWithNotes() async throws -> Int64 {
            let id = try await rig.meeting(provider: notesByClaude ? "claude-code" : nil)
            if notesByClaude {
                rig.notesStored(id)
            } else {
                rig.service.notesStored(id, origin: .builtIn)
            }
            await rig.settle()
            return id
        }
        await rig.service.start()
        _ = try await meetingWithNotes()
        #expect(writers.get() == [.localModel(actionsModel)])

        #expect(try await manager.delete(package, unless: { false }))
        let after = try await meetingWithNotes()
        await rig.service.writerChanged()
        await rig.settle()

        #expect(writers.get() == [.localModel(actionsModel)])
        #expect(try rig.status(after) == .needsWriter)
        #expect(
            rig.harness.settings.value(forKey: ActionsCardRig.writerKey) == choice[ActionsCardRig.writerKey],
            "the removal stores no choice")
        await rig.service.shutDown()
    }
}
