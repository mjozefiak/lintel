import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelUI
import Observation
import Testing

@testable import MeetingsPlugin

/// Settings → Meetings says nothing about what stays on the Mac that the post-meeting actions make untrue (LIN-59).
@MainActor
struct ActionsPrivacyLineTests {
    private static let nothingSent = "Notes are written on this Mac. Nothing is sent anywhere."
    private static let claudeFinds =
        "Notes are written on this Mac. Claude finds actions: the meeting’s text goes to Anthropic."
    private static let notesOnly = "Notes are written on this Mac."

    private static let claude: [String: SettingValue] = [ActionsCardRig.writerKey: .string("claude")]

    /// An active plugin with the speech model and the microphone, so the banner says where the notes are written.
    private func plugin(
        _ settings: [String: SettingValue], released: Bool = true
    ) async throws -> (MeetingsHarness, MeetingsPlugin) {
        let harness = try MeetingsHarness(
            settings: settings, releasedFeatures: released ? [MeetingsPlugin.actionsFeature] : [])
        try installSparseSpeechModel(ModelCatalog.parakeetUltra, in: harness.context.modelsDirectory)
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted),
            adjustActionsDependencies: released ? nil : { $0.isReleased = false })
        try await plugin.activate()
        return (harness, plugin)
    }

    private func line(_ settings: [String: SettingValue], released: Bool = true) async throws -> String? {
        let (_, plugin) = try await plugin(settings, released: released)
        let detail = plugin.settingsStatus?.detail?.key
        await plugin.deactivate()
        return detail
    }

    @Test("without actions nothing is sent, as before")
    func withoutActions() async throws {
        #expect(try await line(Self.claude, released: false) == Self.nothingSent)
        var off = Self.claude
        off[ActionsCardRig.enabledKey] = .bool(false)
        #expect(try await line(off) == Self.nothingSent)
    }

    @Test("Claude chosen for the actions is named, with where the text goes")
    func claudeFindsTheActions() async throws {
        #expect(try await line(Self.claude) == Self.claudeFinds)
    }

    @Test("any other writer, or none, says only where the notes are written")
    func otherWriters() async throws {
        #expect(try await line([:]) == Self.notesOnly)
        #expect(try await line([ActionsCardRig.writerKey: .string("thisMac")]) == Self.notesOnly)
        let server: [String: SettingValue] = [
            ActionsCardRig.writerKey: .string("server"),
            "plugins.meetings.actionsServerURL": .string("http://127.0.0.1:11434"),
        ]
        #expect(try await line(server) == Self.notesOnly)
    }

    @Test("a change of the choice on the card tells the shell and the pane at once")
    func aChangeRefreshesTheBanner() async throws {
        // "Use Claude" looks at the program first; the DEBUG state answers for it, with no process.
        let (harness, plugin) = try await plugin(["plugins.meetings.qaProviderStatus": .string("ready")])
        let card = try #require(plugin.actionsSettings)
        let provider = plugin.ui.model.provider

        func change(_ intent: MeetingActionsSettingsIntent) async -> (told: Bool, redrawn: Bool) {
            let told = harness.changes.get()
            let redrawn = Shared(false)
            withObservationTracking {
                _ = provider.actionsReach
            } onChange: {
                redrawn.update { $0 = true }
            }
            await card.perform(intent)?.value
            return (harness.changes.get() > told, redrawn.get())
        }

        card.perform(.showClaudeConsent)
        var changed = await change(.useClaude)
        #expect(changed.told && changed.redrawn)
        #expect(plugin.settingsStatus?.detail?.key == Self.claudeFinds)
        changed = await change(.stopUsingClaude)
        #expect(changed.told && changed.redrawn)
        #expect(plugin.settingsStatus?.detail?.key == Self.notesOnly)
        changed = await change(.setFindsActions(false))
        #expect(changed.told && changed.redrawn)
        #expect(plugin.settingsStatus?.detail?.key == Self.nothingSent)
        await plugin.deactivate()
    }

    @Test("a failed job promises that nothing more is sent only while the actions would not send")
    func theOfferAfterAFailure() throws {
        let offers: [(ProviderJobFailure.Reason, String)] = [
            (.timedOut, "Claude didn’t answer in time. Write them on this Mac instead?"),
            (.network, "Claude couldn’t be reached. Write them on this Mac instead?"),
            (.rateLimited, "Your Claude plan’s limit is reached. Write them on this Mac instead?"),
            (.other, "Claude couldn’t write them. Write them on this Mac instead?"),
        ]
        for (reason, offer) in offers {
            for (writer, expected) in [("claude", offer), ("thisMac", offer + " Nothing more is sent.")] {
                var settings = ProviderFixtures.chosen
                settings[ActionsCardRig.writerKey] = .string(writer)
                let harness = try MeetingsHarness(
                    settings: settings, releasedFeatures: [MeetingsPlugin.actionsFeature])
                let plugin = MeetingsPlugin(context: harness.context, authorizer: FakeAuthorizer(.granted))
                plugin.notes.board.update {
                    $0.providerFailure = ProviderJobFailure(
                        reason: reason, meetingID: 1, title: nil, startedAt: Date(timeIntervalSince1970: 0))
                }
                plugin.ui.model.provider.boardChanged()
                #expect(plugin.settingsStatus?.detail?.key == expected, "\(reason) with \(writer)")
            }
        }
    }

    @Test("with actions on the section and its Details draw other sentences than without")
    func theSectionWithActionsOn() async throws {
        MeetingsSystem.installQuiet()
        // A render has a backstop in seconds, and the first tests of a run keep the main actor for longer than that: the
        // renders begin once it and the pool have come round (`HangGuard`).
        try await HangGuard.expire(after: .zero)
        let light = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
        for (with, without) in [("local-claude", "local"), ("details-claude", "details-expanded")] {
            let on = try #require(NotesProviderGallery.actionsScene.states.first { $0.id == with })
            let off = try #require(NotesProviderGallery.states.first { $0.id == without })
            let changed = try GalleryRenderer.pngData(await GalleryRenderer.render(on, light))
            let plain = try GalleryRenderer.pngData(await GalleryRenderer.render(off, light))
            #expect(changed != plain, "\(with) draws the same picture as \(without)")
        }
    }

    @Test("the provider menu promises that nothing leaves the Mac only without actions")
    func theLocalRowOfTheProviderMenu() throws {
        func subtitle(_ reach: ActionsReach) -> String? {
            let provider = NotesProviderGalleryRig(NotesProviderGalleryCase(actions: reach)).provider
            return NotesWrittenByMenus.providerGroups(provider).first?.items.first?.subtitle
        }
        #expect(subtitle(.off) == "Built-in models. Nothing leaves this Mac.")
        for reach in [ActionsReach.noWriterOutside, .claude, .server] {
            #expect(subtitle(reach) == "Built-in models.")
        }
    }
}
