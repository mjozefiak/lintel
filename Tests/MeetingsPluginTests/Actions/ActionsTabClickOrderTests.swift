import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// A click on a meeting's tab takes its number before the meeting is read from the database, so a newer click made
/// while that read waits is newer.
@MainActor
@Suite("The tab takes its click before it reads", .timeLimit(.minutes(5)))
struct ActionsTabClickOrderTests {
    nonisolated enum Button: CaseIterable { case choose, allow, download, use }

    @Test(arguments: Button.allCases)
    func theNumberIsTakenFirst(button: Button) async throws {
        let rig = try ActionsRig()
        let store = try #require(rig.library.store)
        let id = try await ActionsRig.seed(store, notes: .ok, provider: nil)
        let note = NoteKey(
            pluginID: MeetingLibraryPresentation.pluginID, id: try #require(try store.meetingUUID(id: id)))
        let clicks = Shared(0)
        let entered = LintelTestSupport.Latch()
        let release = LintelTestSupport.Latch()
        let hub = NoteChangeHub()
        let source = MeetingActionSource(
            library: rig.library, settings: rig.settings, connectors: NoConnectors(), board: rig.service.board,
            hub: hub, retry: { _ in false },
            choice: ActionsChoiceHooks(click: {
                clicks.update { $0 += 1 }
                return clicks.get()
            }),
            changed: {}, pasteboard: InertPasteboard(),
            runs: ActionRuns(
                library: rig.library, connectors: NoConnectors(), clock: LintelTestSupport.TestClock(),
                changed: {}, logger: rig.harness.context.logger),
            beforeMeetingRead: {
                entered.open()
                _ = await release.wait()
            })
        let task = Task {
            switch button {
            case .choose: try? await source.chooseAssistant(.anthropic, for: note)
            case .allow: try? await source.allowActions(for: note, with: .anthropic)
            case .download: await source.downloadModel(for: note)
            case .use: await source.useModel(for: note)
            }
        }
        #expect(await entered.wait())
        #expect(clicks.get() == 1)
        release.open()
        await task.value
        await rig.service.shutDown()
    }
}
