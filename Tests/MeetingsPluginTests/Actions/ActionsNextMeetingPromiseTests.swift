import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// What a screen may promise of the next meeting (`ActionSource.findsActionsOfNewMeetings`): the answer of the rule
/// the search itself takes, on a Mac with the memory each test states.
@MainActor
@Suite struct ActionsNextMeetingPromiseTests {
    private static let claudeWritesNotes = ProviderFixtures.chosen
    private static let claudeCoversActions = ProviderFixtures.chosen.merging(
        ["plugins.meetings.notesProviderCoversActions": .bool(true)]
    ) { _, new in new }

    private func rig(
        _ settings: [String: SettingValue] = [:], memory: UInt64 = 16 << 30, hasModel: Bool = false,
        released: Bool = true, detects: Bool = true, boards: Shared<Int> = Shared(0)
    ) async throws -> ActionsRig {
        let rig = try ActionsRig(settings: settings, released: released, detects: detects, memory: memory) {
            // The build's own rule for the choice of Claude for the notes.
            $0.notesConsent = .current
            $0.modelFile = { _ in hasModel ? URL(filePath: "/invented/actions.gguf") : nil }
            $0.boardChanged = { boards.update { $0 += 1 } }
        }
        await rig.service.start()
        return rig
    }

    private func promises(_ rig: ActionsRig) async -> Bool { await rig.service.searchesNewMeetings() }

    @Test(arguments: [UInt64(16), 64], [false, true])
    func aFreshInstallPromisesNothing(gibibytes: UInt64, hasModel: Bool) async throws {
        // A model file on the disk enables nothing.
        let rig = try await rig(memory: gibibytes << 30, hasModel: hasModel)
        #expect(await !promises(rig))
    }

    @Test func theModelOnThisMacCountsOnlyWhereThisMacRunsIt() async throws {
        for (memory, hasModel, expected) in [(64, true, true), (64, false, false), (16, true, false)] {
            let rig = try await rig(memory: UInt64(memory) << 30, hasModel: hasModel)
            rig.settings.setActionsWriterChoice(.thisMac)
            #expect(await promises(rig) == expected, "\(memory) GB, model: \(hasModel)")
        }
    }

    @Test func claudeChosenForTheActionsIsPromisedWhileBothSwitchesAreOn() async throws {
        let rig = try await rig()
        rig.settings.setActionsWriterChoice(.claude)
        #expect(await promises(rig))

        rig.harness.context.settings.set(false, for: "actionsEnabled")
        #expect(await !promises(rig), "the actions off")
        rig.harness.context.settings.set(true, for: "actionsEnabled")
        rig.harness.context.settings.set(false, for: "notesEnabled")
        #expect(await !promises(rig), "the notes off")
    }

    @Test func theUsersServerIsPromised() async throws {
        let rig = try await rig()
        rig.harness.context.settings.set("http://127.0.0.1:11434", for: "actionsServerURL")
        rig.settings.setActionsWriterChoice(.server)
        #expect(await promises(rig))
    }

    /// The hold of the search itself: a stored choice of unknown time takes no meeting by itself.
    @Test func aChoiceThatHoldsEveryMeetingBackPromisesNothing() async throws {
        let stored = try await rig(["plugins.meetings.actionsWriter": .string("claude")])
        #expect(await !promises(stored))
    }

    @Test func claudeForTheNotesIsPromisedOnceItsChoiceCoversTheActions() async throws {
        let covered = try await rig(Self.claudeCoversActions)
        #expect(await promises(covered))

        let untold = try await rig(Self.claudeWritesNotes)
        #expect(await !promises(untold), "chosen without words that name the actions")
        await untold.service.searchNoticeWasShown()
        #expect(await promises(untold), "the information was on screen")
    }

    @Test func notNowEndsThePromiseUntilAChoiceIsMadeAgain() async throws {
        let covered = try await rig(Self.claudeCoversActions)
        covered.settings.declineActions()
        #expect(await !promises(covered), "Claude writes the notes")

        let thisMac = try await rig(memory: 64 << 30, hasModel: true)
        thisMac.settings.setActionsWriterChoice(.thisMac)
        thisMac.settings.declineActions()
        #expect(await !promises(thisMac), "the model on this Mac")

        thisMac.settings.setActionsWriterChoice(.claude)
        #expect(await promises(thisMac), "chosen after Not now")
    }

    @Test func withoutTheGateOrADetectorNothingIsPromised() async throws {
        for (released, detects) in [(false, true), (true, false)] {
            let rig = try await rig(released: released, detects: detects)
            rig.settings.setActionsWriterChoice(.claude)
            #expect(await !promises(rig), "released: \(released), detector: \(detects)")
        }
    }

    /// A screen follows the changes of the source, so every change of who looks has to be one.
    @Test func aChangeOfTheChoiceIsAnnounced() async throws {
        let boards = Shared(0)
        let rig = try await rig(boards: boards)
        let before = boards.get()
        rig.service.selectionChanged()
        #expect(boards.get() == before + 1)
        await rig.service.writerChanged()
        #expect(boards.get() > before + 1)
    }

    @Test func thePluginsSourceGivesTheServicesAnswer() async throws {
        let harness = try MeetingsHarness(releasedFeatures: [MeetingsPlugin.actionsFeature])
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: .quiet, physicalMemory: 16 << 30)
        try await plugin.activate()
        let source = try #require(plugin.actionSources.first)
        #expect(source.looksForActions)
        #expect(await !source.findsActionsOfNewMeetings())
        plugin.settings.setActionsWriterChoice(.claude)
        #expect(await source.findsActionsOfNewMeetings())
        await plugin.deactivate()
    }
}
