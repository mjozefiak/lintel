import LintelKit
import Testing

@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Start's first day finds the meetings plugin's record command by the key of its title, because a `CommandInfo` has
/// no id and plugins never import each other. This pins the two together.
@MainActor
@Suite struct StartMeetingCommandTests {
    @Test func startNamesTheRecordCommandOfMeetings() throws {
        QuietMeetings.install()
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost(PluginRegistry.all)
        let meetings = try #require(host.entries.first { $0.manifest.id == "meetings" })
        let record = try #require(meetings.plugin.commands.first { $0.id == MeetingsUI.recordCommandID })
        #expect(record.title.key == StartContent.meetingCommandTitleKey)
    }
}
