import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// ⌘P on Start is over every note, not over what the Notes section happens to list.
@MainActor
@Suite("Start: Go to Note")
struct StartPaletteTests {
    private func meetings(_ count: Int) -> ScriptedNoteSource {
        ScriptedNoteSource(
            "meetings",
            items: (1...count).map {
                StartFixtures.meeting("m\($0)", secondsAgo: Double($0) * 60, title: "Talk \($0).")
            })
    }

    private func noteIDs(_ workspace: NotesWorkspaceModel) -> [String] {
        workspace.paletteItems.compactMap {
            if case .note(let id) = $0.target { id.key.id } else { nil }
        }
    }

    @Test func itFindsANoteOutsideTheRememberedCollectionAndSearch() async {
        let dictations = ScriptedNoteSource("dictation", items: [StartFixtures.dictation("d", secondsAgo: 60)])
        let plugin = NotesPlugin(context: makeStartContext(sources: [meetings(1), dictations]))
        let workspace = plugin.workspace
        await workspace.setCollection(.dictations)
        workspace.searchText = "nothing like it"
        await workspace.runSearch()
        let rows = workspace.rows
        let query = workspace.searchQuery

        await plugin.togglePaletteOnStart()
        workspace.setPaletteQuery("Talk 1.")
        #expect(noteIDs(workspace) == ["m1"])
        // The Notes section is as it was left.
        #expect(workspace.collection == .dictations)
        #expect(workspace.searchText == "nothing like it")
        #expect(workspace.searchQuery == query)
        #expect(workspace.rows == rows)
    }

    @Test func itReadsPastTheFirstPage() async {
        let plugin = NotesPlugin(context: makeStartContext(sources: [meetings(230)]))
        await plugin.togglePaletteOnStart()
        plugin.workspace.setPaletteQuery("Talk 230.")
        #expect(noteIDs(plugin.workspace) == ["m230"])
    }

    /// A palette over `source` that stands between its pages: each read of the source waits for `gate`.
    private struct Paging {
        let workspace: NotesWorkspaceModel
        let box: SourceBox
        let library: NoteLibrary
        let gate = Gate()
        let opening: Task<Void, Never>

        @MainActor init(_ source: ScriptedNoteSource, commands: [CommandInfo] = []) async {
            let box = SourceBox([source])
            let library = NoteLibrary(box: box)
            var environment = NotesWorkspaceModel.Environment(
                library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { _ in } })
            environment.availableCommands = { commands }
            let workspace = NotesWorkspaceModel(environment: environment)
            self.box = box
            self.library = library
            self.workspace = workspace
            source.listGate = gate
            gate.hold()
            opening = Task { await workspace.toggleAllNotesPalette() }
            await gate.held.wait()
        }

        /// Lets the read that waits answer and stops at the next one (`read` counts every read held so far).
        func next(_ read: Int) async {
            gate.hold()
            gate.release()
            await gate.held.wait(atLeast: read)
        }

        func finish() async {
            gate.release()
            await opening.value
        }

        @MainActor var selected: String? {
            let items = workspace.paletteItems
            let selection = workspace.palette?.selection ?? -1
            return items.indices.contains(selection) ? items[selection].title : nil
        }
    }

    private final class Ran {
        var commands: [String] = []

        @MainActor func command(_ title: String.LocalizationValue) -> CommandInfo {
            let name = String(localized: title)
            return CommandInfo(title: LocalizedStringResource(title), run: { [self] in commands.append(name) })
        }
    }

    /// An older page can bring a note above the commands: Return still runs the highlighted one, which may not be
    /// the one now at its old place ("Record Meeting / Stop Recording" also stops).
    @Test func theSelectionStaysOnItsLineWhenAPageArrives() async {
        let ran = Ran()
        let source = meetings(150)
        source.items += [StartFixtures.meeting("old", secondsAgo: 1_000_000, title: "Plan the offsite")]
        let paging = await Paging(source, commands: [ran.command("Plan alpha"), ran.command("Plan beta")])
        await paging.next(2)
        paging.workspace.setPaletteQuery("Plan")
        paging.workspace.movePaletteSelection(by: 1)
        #expect(paging.selected == "Plan beta")

        await paging.finish()
        #expect(noteIDs(paging.workspace) == ["old"])
        #expect(paging.selected == "Plan beta")
        paging.workspace.runPalette()
        #expect(ran.commands == ["Plan beta"])
    }

    /// A source may answer a later page with rows it already gave (something new arrived in between).
    @Test func aPageAddsNoRowTwice() async {
        let source = meetings(150)
        let paging = await Paging(source)
        source.items += [StartFixtures.meeting("new", secondsAgo: 1)]
        await paging.finish()
        let ids = paging.workspace.palette?.everyNote?.map(\.id) ?? []
        #expect(ids.count == 150)
        #expect(Set(ids).count == ids.count)
    }

    /// The set of sources changed while older pages were read, so the listing starts over: the shorter list does not
    /// take the place of the longer one, and with it the selection.
    @Test func aListingThatStartsOverKeepsTheSelection() async {
        let paging = await Paging(meetings(350))
        await paging.next(2)
        await paging.next(3)
        paging.workspace.setPaletteQuery("Talk 150")
        #expect(paging.selected == "Talk 150.")

        paging.box.sources += [ScriptedNoteSource("dictation")]
        await paging.library.refreshSources()
        await paging.next(4)
        await paging.next(5)
        #expect(paging.selected == "Talk 150.")
        await paging.finish()
        #expect(paging.selected == "Talk 150.")
        #expect(paging.workspace.palette?.everyNote?.count == 350)
    }

    /// The highlighted note is gone (its plugin was switched off): nothing is highlighted, so Return runs nothing.
    @Test func aSelectedRowThatIsGoneLeavesNothingSelected() async {
        let ran = Ran()
        let paging = await Paging(meetings(350), commands: [ran.command("Stop talk 150")])
        await paging.next(2)
        await paging.next(3)
        paging.workspace.setPaletteQuery("Talk 150")
        #expect(paging.selected == "Talk 150.")

        paging.box.sources = []
        await paging.library.refreshSources()
        await paging.finish()
        #expect(paging.workspace.paletteItems.map(\.title) == ["Stop talk 150"])
        #expect(paging.selected == nil)
        paging.workspace.runPalette()
        #expect(ran.commands.isEmpty)
        #expect(paging.workspace.palette != nil)
        // The arrows start again from the end they point to.
        paging.workspace.movePaletteSelection(by: -1)
        #expect(paging.selected == "Stop talk 150")
    }

    /// A kept copy without its recording opens only from the explorer: a route knows the key alone, and would replace
    /// the copy with "no such note", or with another recording of that key.
    @Test func aCopyOfARemovedRecordingIsNotOffered() async {
        let copy = OverlayRecord(
            docID: 1, key: Fixtures.key("meetings", "gone"), layer: "notes", kind: .meeting,
            sourcePluginID: "meetings", startedAtMs: NoteTime.milliseconds(StartFixtures.now), isKept: true)
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([meetings(1)]), store: FakeOverlayStore(detached: [copy])),
                pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { _ in } }))
        await workspace.toggleAllNotesPalette()
        #expect(noteIDs(workspace) == ["m1"])
    }

    @Test func aSecondPressCloses() async {
        let plugin = NotesPlugin(context: makeStartContext(sources: [meetings(1)]))
        await plugin.togglePaletteOnStart()
        #expect(plugin.workspace.palette != nil)
        await plugin.togglePaletteOnStart()
        #expect(plugin.workspace.palette == nil)
    }

    /// Hidden content, or a second press, while the first page is still being read.
    @Test(arguments: [false, true])
    func whatClosesItDuringTheReadKeepsItClosed(hide: Bool) async {
        let source = meetings(1)
        let gate = Gate()
        gate.hold()
        source.listGate = gate
        let plugin = NotesPlugin(context: makeStartContext(sources: [source]))
        let opening = Task { await plugin.togglePaletteOnStart() }
        await gate.held.wait()
        var second: Task<Void, Never>?
        if hide {
            plugin.workspace.toggleHideContent()
        } else {
            // In its own task: a second press that started a read of its own would wait on the same gate.
            second = Task { await plugin.togglePaletteOnStart() }
            for _ in 0..<50 { await Task.yield() }
        }
        gate.release()
        await opening.value
        await second?.value
        #expect(plugin.workspace.palette == nil)
    }

    /// The palette drawn over Start: choosing a note there brings the Notes section.
    @Test func choosingANoteOnStartAsksTheShellToShowIt() async {
        var opened: [NoteKey] = []
        let library = NoteLibrary(box: SourceBox([meetings(1)]))
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { _ in } }))
        let model = StartFixtures.model([])
        var host = StartHost()
        host.openNote = { key in
            opened.append(key)
            return true
        }
        let view = StartView(
            model: model, workspace: workspace, recording: StartRecording(recorder: { nil }), host: host)
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        defer {
            window.contentView = nil
            window.close()
        }
        window.show()
        #expect(await pollUntil("Start is on screen") { workspace.onPaletteNote != nil })

        await workspace.toggleAllNotesPalette()
        workspace.runPalette()
        #expect(opened == [Fixtures.key("meetings", "m1")])
        #expect(workspace.palette == nil)
    }
}
