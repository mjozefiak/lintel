import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Choosing a model is the consent, so who gets the conversation, and how often, is at the menu row before the click.
@MainActor
@Suite("The provider menu says what the choice sends", .timeLimit(.minutes(5)))
struct ActionsConsentAtTheMenuTests {
    private static let leaves = "Meeting transcripts and speaker names leave this Mac and go to Anthropic"
    private static let again = "The transcript goes there once more to find actions."

    /// A layout of the actions, and whether choosing Claude for the notes sends the transcript once more in it.
    nonisolated struct Layout: CustomTestStringConvertible {
        let testDescription: String
        var settings: [String: SettingValue] = [:]
        let sendsAgain: Bool
    }

    private nonisolated static let layouts = [
        Layout(testDescription: "no choice", sendsAgain: true),
        Layout(
            testDescription: "actions off", settings: ["plugins.meetings.actionsEnabled": .bool(false)],
            sendsAgain: false),
        Layout(
            testDescription: "the model on this Mac",
            settings: ["plugins.meetings.actionsWriter": .string("thisMac")], sendsAgain: false),
        Layout(
            testDescription: "the user's server",
            settings: ["plugins.meetings.actionsWriter": .string("server")], sendsAgain: false),
        Layout(
            testDescription: "Claude chosen for the actions",
            settings: ["plugins.meetings.actionsWriter": .string("claude")], sendsAgain: true),
        Layout(
            testDescription: "Not now", settings: ["plugins.meetings.actionsWriterAsked": .bool(true)],
            sendsAgain: false),
    ]

    private func row(_ provider: ProviderChoiceModel) throws -> String {
        let groups = NotesWrittenByMenus.providerGroups(provider)
        return try #require(groups.flatMap(\.items).first { $0.id == "claude-code" }?.subtitle)
    }

    @Test(arguments: layouts)
    func theRowSaysItBeforeTheClick(layout: Layout) async throws {
        let rig = try await FollowRig(FollowRig.notesOnly.merging(layout.settings) { _, new in new })

        let before = try row(rig.provider)
        #expect(before.contains(Self.leaves), "\(before)")
        #expect(before.contains(Self.again) == layout.sendsAgain, "\(before)")

        rig.provider.choose(.claudeCode)
        await rig.settle()

        // The sentence drawn under the choice says the same, and the row goes on saying it.
        #expect(rig.sentence.contains("to find actions") == layout.sendsAgain, "\(rig.sentence)")
        #expect(try row(rig.provider) == before)
        await rig.stop()
    }

    /// A choice made without words that name the actions covers none until the information was on screen.
    @Test func theRowOfAnEarlierChoiceFollowsTheSentenceUnderIt() async throws {
        let rig = try await FollowRig()
        #expect(!rig.sentence.contains("to find actions"), "\(rig.sentence)")
        #expect(try !row(rig.provider).contains(Self.again))

        await rig.showNotice()

        #expect(rig.sentence.contains("to find actions"), "\(rig.sentence)")
        #expect(try row(rig.provider).contains(Self.again))
        await rig.stop()
    }
}
