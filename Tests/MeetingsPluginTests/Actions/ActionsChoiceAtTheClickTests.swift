import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// "Try Again" and "Find Actions" send only where they would have at the click, whatever is chosen while the meeting
/// is read.
@MainActor
@Suite("A click on a meeting's tab keeps the choice it was made under", .timeLimit(.minutes(5)))
struct ActionsChoiceAtTheClickTests {
    nonisolated enum Button: CaseIterable {
        case tryAgain, findActions, findFirst

        var status: ActionsStatus {
            switch self {
            case .tryAgain: .failed
            case .findActions: .needsWriter
            case .findFirst: .none
            }
        }
    }

    /// What is chosen that makes Claude the writer of the meeting.
    nonisolated enum Choosing: CaseIterable {
        case claudeForTheActions, claudeForTheNotes

        var notesOfTheMeeting: String? { self == .claudeForTheNotes ? "claude-code" : nil }

        @MainActor func choose(_ settings: MeetingsSettings) {
            switch self {
            case .claudeForTheActions:
                settings.setActionsWriterChoice(.claude)
            case .claudeForTheNotes:
                settings.recordNotesProviderChoice(coversActions: true, actionsReleased: true)
                settings.setNotesProvider(ActionsFixtureSet.selection)
            }
        }
    }

    private struct Tab {
        let rig: ActionsRig
        let source: MeetingActionSource
        let id: Int64
        let note: NoteKey
        let reading = LintelTestSupport.Latch()
        let release = LintelTestSupport.Latch()

        @MainActor init(_ button: Button, _ choosing: Choosing) async throws {
            let rig = try ActionsRig(settings: [:]) { $0.notesConsent = .newChoicesCoverActions }
            self.rig = rig
            await rig.service.start()
            let id = try await rig.meeting(provider: choosing.notesOfTheMeeting)
            self.id = id
            try rig.store.write {
                try $0.execute(
                    sql: "UPDATE meeting SET actions_status = ? WHERE id = ?",
                    arguments: [button.status.rawValue, id])
            }
            note = NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: try rig.uuid(id))
            let service = rig.service
            let reading = reading
            let release = release
            source = MeetingActionSource(
                library: rig.library, settings: rig.settings, connectors: NoConnectors(), board: service.board,
                hub: NoteChangeHub(), retry: { await service.retry($0) },
                offer: { await service.searchOffer($0) },
                ask: { try await service.findActions($0, with: $1) },
                first: ActionsFirstSearchHooks(
                    offer: { await service.firstSearch($0) },
                    ask: { try await service.findFirstActions($0, with: $1) }),
                changed: {}, pasteboard: InertPasteboard(),
                runs: ActionRuns(
                    library: rig.library, connectors: NoConnectors(), clock: LintelTestSupport.TestClock(),
                    changed: {}, logger: rig.harness.context.logger),
                beforeMeetingRead: {
                    reading.open()
                    _ = await release.wait()
                })
        }

        /// The click; `meanwhile` is done while the meeting is being read. `false` when the tab is told that nothing
        /// happened.
        @MainActor func press(_ button: Button, meanwhile: () -> Void = {}) async throws -> Bool {
            let source = source
            let note = note
            let task = Task {
                switch button {
                case .tryAgain: try await source.retryDetection(for: note)
                case .findActions: try await source.findActions(for: note, with: .anthropic)
                case .findFirst: try await source.findFirstActions(for: note, with: .anthropic)
                }
            }
            #expect(await reading.wait())
            meanwhile()
            release.open()
            let answer = await task.result
            await rig.settle()
            switch answer {
            case .success: return true
            case .failure(let error):
                #expect(error as? MeetingActionSourceError == .unavailable)
                return false
            }
        }
    }

    @Test(arguments: Button.allCases, Choosing.allCases)
    func aChoiceMadeWhileTheMeetingIsReadSendsNothing(button: Button, choosing: Choosing) async throws {
        let tab = try await Tab(button, choosing)

        let taken = try await tab.press(button) { choosing.choose(tab.rig.settings) }

        #expect(!taken)
        #expect(tab.rig.detector.meetings.isEmpty)
        #expect(try tab.rig.status(tab.id) == button.status)
        await tab.rig.service.shutDown()
    }

    @Test(arguments: Button.allCases, Choosing.allCases)
    func aClickAfterTheChoiceGoes(button: Button, choosing: Choosing) async throws {
        let tab = try await Tab(button, choosing)
        choosing.choose(tab.rig.settings)

        let taken = try await tab.press(button)

        #expect(taken)
        #expect(tab.rig.detector.meetings == [tab.id])
        await tab.rig.service.shutDown()
    }
}
