import Foundation
import LintelKit
import Synchronization
import Testing

@testable import NotesPlugin

/// What the shell hands the Notes plugin: the active plugins' action sources and a signal when that set changes.
private final class Shell: Sendable {
    private let state: Mutex<(sources: [any ActionSource], watchers: [AsyncStream<Void>.Continuation])>

    init(_ sources: [any ActionSource]) { state = Mutex((sources, [])) }

    var sources: [any ActionSource] { state.withLock { $0.sources } }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        state.withLock { $0.watchers.append(continuation) }
        return stream
    }

    /// A plugin is switched on or off.
    func use(_ sources: [any ActionSource]) {
        let watchers = state.withLock {
            $0.sources = sources
            return $0.watchers
        }
        for watcher in watchers { watcher.yield() }
    }
}

/// The sidebar's Actions row (LIN-59): there while actions are on, with the number that waits.
@MainActor
@Suite("Notes: the sidebar's Actions row", .timeLimit(.minutes(1)))
struct ActionsSidebarTests {
    private func model(_ shell: Shell) -> NotesWorkspaceModel {
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([])), pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
            now: { Fixtures.epoch })
        environment.actionSources = { shell.sources }
        environment.sourceSetChanges = { shell.changes() }
        return NotesWorkspaceModel(environment: environment)
    }

    private func source(waiting: Int) -> ScriptedActionSource {
        let source = ScriptedActionSource()
        source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        source.waiting = waiting
        return source
    }

    @Test("the row shows what the source says waits, follows its changes, and reads nothing as seen")
    func countsAndFollows() async {
        let source = source(waiting: 1)
        let model = model(Shell([source]))
        model.actions.isOnScreen = true
        let follow = Task { await model.actions.followSidebar() }
        defer { follow.cancel() }
        await waitUntil { model.actionsSidebarRow?.waiting == 1 }
        #expect(model.actionsSidebarRow?.isSelected == false)

        source.waiting = 3
        source.announce()
        await waitUntil { model.actionsSidebarRow?.waiting == 3 }
        await Task { @MainActor in }.value
        #expect(source.seen.isEmpty)

        model.showInbox()
        #expect(model.actionsSidebarRow?.isSelected == true)
    }

    @Test("hidden content leaves the row without its number")
    func hiddenContent() async {
        let model = model(Shell([source(waiting: 2)]))
        await model.actions.readSidebar()
        model.hidesContent = true
        #expect(model.actionsSidebarRow != nil)
        #expect(model.actionsSidebarRow?.waiting == nil)
    }

    @Test("without a source, as while the release gate is closed, there is no row and no inbox")
    func gateClosed() async {
        let model = model(Shell([]))
        model.showInbox()
        await model.actions.readSidebar()
        #expect(model.actionsSidebarRow == nil)
        #expect(!model.explorer.showsInbox)
    }

    @Test("with actions switched off there is no row and no inbox, whatever still waits")
    func switchedOff() async {
        let source = source(waiting: 2)
        source.looks = false
        let model = model(Shell([source]))
        model.showInbox()
        await model.actions.readSidebar()
        #expect(model.actionsSidebarRow == nil)
        #expect(!model.explorer.showsInbox)
    }

    @Test("Meetings switched off takes the row and the inbox away, and switched on brings the row back")
    func pluginSwitched() async {
        let source = source(waiting: 2)
        let shell = Shell([source])
        let model = model(shell)
        let follow = Task { await model.actions.followSidebar() }
        defer { follow.cancel() }
        await waitUntil { model.actionsSidebarRow != nil }
        model.showInbox()

        shell.use([])
        await waitUntil { model.actionsSidebarRow == nil }
        #expect(!model.explorer.showsInbox)

        shell.use([source])
        await waitUntil { model.actionsSidebarRow?.waiting == 2 }
        #expect(!model.explorer.showsInbox)
    }
}
