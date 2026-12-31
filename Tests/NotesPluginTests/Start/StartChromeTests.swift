import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// What Start shares with the Notes section: the sidebar's numbers, New Note and what says that it failed.
@MainActor
@Suite("Start: New Note and the sidebar")
struct StartChromeTests {
    /// Notes can be made, and writing one fails (the environment's default).
    private func workspace(_ sources: [any NoteSource]) -> NotesWorkspaceModel {
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox(sources)), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), sourceSetChanges: { AsyncStream { _ in } })
        environment.canCreateNotes = true
        return NotesWorkspaceModel(environment: environment)
    }

    /// A search left in the Notes section is that section's; the numbers in the sidebar still count.
    @Test func theCountsMoveWhileASearchIsLeftInNotes() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 60)])
        let workspace = workspace([meetings])
        workspace.searchText = "something"
        await workspace.runSearch()
        let running = Task { await workspace.runCounts() }
        defer { running.cancel() }
        #expect(await waitForObserved("the first count") { workspace.explorer.counts.all == 1 })
        meetings.items += [StartFixtures.meeting("b", secondsAgo: 30)]
        meetings.signalChange()
        #expect(
            await waitForObserved("the count after a change") {
                workspace.explorer.counts.all == 2
            })
        #expect(workspace.searchText == "something")
    }

    @Test func aNewNoteThatCannotBeWrittenIsSaidOnStart() async {
        let workspace = workspace([])
        #expect(await workspace.newNote() == nil)
        #expect(workspace.startStrips.map(\.text) == ["The note couldn’t be created."])
        #expect(workspace.startStrips.first?.isDismissible == true)
        workspace.dismissStrip(workspace.startStrips.first?.id ?? "")
        #expect(workspace.startStrips.isEmpty)
    }

    @Test func newNoteOnStartOpensItInNotes() async throws {
        let storage = FileManager.default.temporaryDirectory.appending(
            path: "lintel-start-note-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: storage) }
        var opened: [NoteKey] = []
        let plugin = NotesPlugin(
            context: makeStartContext(
                openNote: { key in
                    opened.append(key)
                    return true
                }, keychain: MemoryKeychain(), storage: storage))
        await plugin.newNoteFromStart()
        #expect(opened.map(\.pluginID) == ["notes"])
        await plugin.deactivate()
    }

    @Test func newNoteOnStartThatFailsStaysOnStart() async {
        let storage = FileManager.default.temporaryDirectory.appending(
            path: "lintel-start-note-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: storage) }
        var opened: [NoteKey] = []
        let keychain = MemoryKeychain()
        keychain.failReads(with: .accessDenied)
        let plugin = NotesPlugin(
            context: makeStartContext(
                openNote: { key in
                    opened.append(key)
                    return true
                }, keychain: keychain, storage: storage))
        await plugin.newNoteFromStart()
        #expect(opened.isEmpty)
        #expect(plugin.workspace.startStrips.map(\.text) == ["The note couldn’t be created."])
        await plugin.deactivate()
    }
}
