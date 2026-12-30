import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

/// A workspace over scripted sources, with the ports the states need.
@MainActor
private struct StatesRig {
    let meetings: ScriptedNoteSource
    let dictation: ScriptedNoteSource
    let store: FakeOverlayStore
    let box: SourceBox
    let model: NotesWorkspaceModel
    let saver = ScriptedSaver()
    let modelsOpened = Box()

    final class Box { var count = 0 }

    static let key = Fixtures.key("meetings", "m1")

    init(state: NoteState = .ready, items: Int = 1, recordingPlugins: Bool = true) {
        let now = Fixtures.epoch
        let summaries = (0..<items).map { index in
            NoteSummary(
                id: index == 0 ? Self.key : Fixtures.key("meetings", "m\(index + 1)"), kind: .meeting,
                title: index == 0 ? "Budget review" : "Planning \(index)",
                startedAt: now.addingTimeInterval(-Double(3600 + index * 60)), state: index == 0 ? state : .ready)
        }
        meetings = ScriptedNoteSource("meetings", items: summaries)
        dictation = ScriptedNoteSource("dictation", items: [])
        meetings.contents[Self.key] = NoteContent(
            summary: summaries.first ?? NoteSummary(id: Self.key, kind: .meeting, startedAt: now),
            layers: [NoteLayer(id: "transcript", author: .stt, markdown: "Agreed.", version: "1")], speakers: [],
            details: [])
        store = FakeOverlayStore()
        box = SourceBox(recordingPlugins ? [meetings, dictation] : [])
        let opened = modelsOpened
        model = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: box, store: store), pasteboard: RecordingPasteboard(), saver: saver,
                openModels: { opened.count += 1 }, now: { now }, calendar: utc, locale: Locale(identifier: "en_US"),
                pageSize: 2))
    }

    func openFirst() async {
        await model.refresh()
        let id = NoteItemID.live(Self.key)
        model.open(id)
        await model.loadContent(id)
    }
}

@MainActor
@Suite("Notes states: whole section")
struct NotesScreenTests {
    @Test("a change of the sources reads again only a list that was read and is off screen")
    func sourceSetChanged() async {
        let source = ScriptedNoteSource(
            "meetings",
            items: [NoteSummary(id: StatesRig.key, kind: .meeting, startedAt: Fixtures.epoch)])
        let box = SourceBox([source])
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        defer { continuation.finish() }
        let model = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: box, store: FakeOverlayStore()), pasteboard: RecordingPasteboard(),
                sourceSetChanges: { changes }))
        await model.sourceSetChanged()
        #expect(source.listCalls == 0 && model.screen == .loading, "a list never read stays unread")

        let shown = CountLatch()
        model.firstReadShown = { shown.increment() }
        let run = Task { await model.run() }
        await shown.wait()
        let onScreen = source.listCalls
        await model.sourceSetChanged()
        #expect(source.listCalls == onScreen, "on screen run() reads by itself")
        run.cancel()
        await run.value

        box.sources = []
        await model.sourceSetChanged()
        #expect(model.rows.isEmpty)
    }

    @Test("before the first read the section is loading, with a status line and no count")
    func loading() {
        let rig = StatesRig()
        #expect(rig.model.screen == .loading)
        #expect(rig.model.statusLine?.kind == .busy(progress: nil))
        #expect(rig.model.statusLine?.text == "Opening notes…")
        #expect(rig.model.statusRight.isEmpty)
        #expect(!rig.model.showsEncryptionNote)
    }

    @Test("no notes and a recording plugin on is the empty library, ready")
    func empty() async {
        let rig = StatesRig(items: 0)
        await rig.model.refresh()
        #expect(rig.model.screen == .empty(recordingOff: false))
        #expect(rig.model.statusLine == .init(kind: .ok, text: "Ready"))
        #expect(rig.model.statusRight == "0 notes")
    }

    @Test("no recording plugin on is its own state, notes stay available")
    func recordingOff() async {
        let rig = StatesRig(items: 0, recordingPlugins: false)
        await rig.model.refresh()
        #expect(rig.model.screen == .empty(recordingOff: true))
        #expect(rig.model.recordingOff)
        #expect(rig.model.statusLine == .init(kind: .muted, text: "Recording off"))
        #expect(rig.model.showsEncryptionNote)
        // Switching a recording plugin on leaves the state.
        rig.box.sources = [rig.meetings]
        await rig.model.environment.library.refreshSources()
        await rig.model.refresh()
        #expect(rig.model.screen == .empty(recordingOff: false))
    }

    @Test("a store that cannot be read: locked when nothing is listed, a strip when the sources are")
    func locked() async {
        let rig = StatesRig(items: 0)
        rig.store.failReads = true
        await rig.model.refresh()
        #expect(rig.model.screen == .locked)
        #expect(rig.model.statusLine == .init(kind: .error, text: "Key unavailable"))
        #expect(rig.model.statusRight.isEmpty)
        #expect(rig.model.strips.isEmpty)

        let listed = StatesRig()
        listed.store.failReads = true
        await listed.model.refresh()
        #expect(listed.model.screen == .list)
        #expect(listed.model.rows.count == 1)
        let strip = listed.model.strips.first
        #expect(strip?.id == "locked")
        #expect(strip?.tone == .error)
        #expect(strip?.text == "Your own notes and edits can’t be opened right now. Nothing was deleted.")
        #expect(strip?.actions.map(\.title) == ["Try again"])
        #expect(listed.model.statusLine?.text == "Key unavailable")

        // Try again reads again; once the key is back the strip is gone.
        listed.store.failReads = false
        await listed.model.perform("locked.retry")
        #expect(listed.model.strips.isEmpty)
        #expect(listed.model.statusLine == nil)
    }

    @Test("with no tab open the explorer shows the strips: locked rows with Try again, Hide content with its way back")
    func explorerStrips() async {
        let rig = StatesRig()
        rig.store.failReads = true
        await rig.model.refresh()
        #expect(rig.model.explorerStrips.map(\.id) == ["locked"])
        #expect(rig.model.explorerStrips.first?.actions.map(\.id) == ["locked.retry"])

        rig.model.hidesContent = true
        #expect(rig.model.explorerStrips.map(\.id) == ["hidden", "locked"])
        #expect(rig.model.explorerStrips.first?.text == "Content hidden. Press ⌘⇧H to show it again.")
        #expect(rig.model.explorerStrips.first?.actions.map(\.id) == ["hidden.show"])

        // A tab is open: the path bar shows the same strips, so the explorer shows none.
        rig.model.open(.live(StatesRig.key))
        #expect(rig.model.explorerStrips.isEmpty)
        #expect(rig.model.strips.map(\.id).starts(with: ["hidden", "locked"]))
    }

    @Test("the full window's own strip does not follow it into the explorer; the explorer's own failure does")
    func explorerStripsOnlyTheirOwn() async {
        let rig = StatesRig()
        await rig.model.refresh()
        rig.model.open(.live(StatesRig.key))
        rig.model.show(.saveFailed)
        #expect(rig.model.strips.map(\.id) == ["save"])
        #expect(rig.model.explorerStrips.isEmpty)
        // Its Try again and "Choose another place…" act on the open note: back in the list they could do nothing,
        // so the explorer does not show them.
        rig.model.closeFullWindow()
        #expect(!rig.model.isFullWindow)
        #expect(rig.model.explorerStrips.isEmpty)
        rig.model.show(.restoreFailed)
        #expect(rig.model.explorerStrips.isEmpty)
        // A failed delete from the explorer is said there.
        rig.model.show(.deleteFailed)
        #expect(rig.model.explorerStrips.map(\.id) == ["feedback"])
        #expect(rig.model.explorerStrips.first?.isDismissible == true)
    }

    @Test("Hide content leaves the sidebar's numbers and the status bar's count out")
    func sidebarCounts() async {
        let rig = StatesRig(items: 2)
        await rig.model.refresh()
        #expect(rig.model.sidebarCount(of: .all) == 2)
        #expect(rig.model.sidebarCount(of: .meetings) == 2)
        #expect(!rig.model.statusRight.isEmpty)
        rig.model.hidesContent = true
        #expect(NoteCollection.allCases.allSatisfy { rig.model.sidebarCount(of: $0) == nil })
        #expect(rig.model.statusRight.isEmpty)
        rig.model.hidesContent = false
        #expect(rig.model.sidebarCount(of: .all) == 2)
        #expect(!rig.model.statusRight.isEmpty)
    }

    @Test("a search with no answer says what was asked, and the list comes back with an empty field")
    func noResults() async {
        let rig = StatesRig()
        await rig.model.refresh()
        rig.model.searchText = "invoice 2019"
        await rig.model.runSearch()
        #expect(rig.model.screen == .noResults("invoice 2019"))
        #expect(rig.model.rows.isEmpty)
        await rig.model.clearSearch()
        #expect(rig.model.screen == .list)
        #expect(rig.model.rows.count == 1)
    }

    @Test("a source that did not answer is not shown as an empty library")
    func slowSource() async {
        let rig = StatesRig()
        rig.meetings.behavior = .throwsError
        await rig.model.refresh()
        #expect(rig.model.screen == .list)
    }
}

@MainActor
@Suite("Notes states: strips and status of the open note")
struct NoteStripTests {
    @Test("an interrupted meeting says so and offers what its source offers")
    func interrupted() async {
        let rig = StatesRig(state: .interrupted)
        let performed = Flag()
        rig.meetings.setActions([
            NoteSourceAction(
                id: "meetings.finish", title: LocalizedStringResource("Finish"), symbolName: "checkmark",
                perform: { performed.set() })
        ])
        await rig.openFirst()
        let strip = rig.model.strips.first
        #expect(strip?.id == "interrupted")
        #expect(strip?.tone == .attention)
        #expect(strip?.text == "This meeting was interrupted. Lintel can transcribe the part it recorded.")
        #expect(strip?.actions.map(\.id) == ["doc.meetings.finish"])
        await rig.model.perform("doc.meetings.finish")
        #expect(performed.value)
        #expect(rig.model.currentDocument?.actionFailed == false)
    }

    @Test("a ready note lists the owner's actions in the inspector and runs one through the same path as a strip")
    func inspectorActionsOnReadyNote() async throws {
        let rig = StatesRig()
        let performed = Flag()
        rig.meetings.setActions([
            NoteSourceAction(
                id: "meetings.regenerate", title: LocalizedStringResource("Regenerate Notes"),
                symbolName: "arrow.triangle.2.circlepath", perform: { performed.set() })
        ])
        await rig.openFirst()
        let document = try #require(rig.model.currentDocument)
        #expect(rig.model.inspectorSourceActions(for: document).map(\.id) == ["meetings.regenerate"])
        await rig.model.perform("doc.meetings.regenerate")
        #expect(performed.value)
        #expect(document.actionFailed == false)
    }

    @Test("a note without owner actions lists none, and an interrupted or writing one leaves them to its strip")
    func inspectorActionsHiddenWhereStripsShowThem() async throws {
        let none = StatesRig()
        await none.openFirst()
        let readyDocument = try #require(none.model.currentDocument)
        #expect(none.model.inspectorSourceActions(for: readyDocument).isEmpty)
        for state in [NoteState.interrupted, .writing(done: 1, of: 3)] {
            let rig = StatesRig(state: state)
            rig.meetings.setActions([
                NoteSourceAction(id: "meetings.finish", title: LocalizedStringResource("Finish"), symbolName: "x") {}
            ])
            await rig.openFirst()
            let document = try #require(rig.model.currentDocument)
            #expect(rig.model.inspectorSourceActions(for: document).isEmpty)
            #expect(rig.model.strips.first?.actions.map(\.id) == ["doc.meetings.finish"])
        }
    }

    @Test("an action that throws leaves a strip that can be dismissed, and changes nothing else")
    func actionFails() async throws {
        let rig = StatesRig(state: .interrupted)
        rig.meetings.setActions([
            NoteSourceAction(
                id: "meetings.finish", title: LocalizedStringResource("Finish"), symbolName: "checkmark",
                perform: { throw ScriptedError() })
        ])
        await rig.openFirst()
        await rig.model.perform("doc.meetings.finish")
        let failed = try #require(rig.model.strips.first { $0.id == "actionFailed" })
        #expect(failed.tone == .error)
        #expect(failed.isDismissible)
        rig.model.dismissStrip("actionFailed")
        #expect(rig.model.strips.contains { $0.id == "actionFailed" } == false)
    }

    @Test("a missing notes model: the strip opens Models and the status line says it is not installed")
    func needsModel() async {
        let rig = StatesRig(state: .needsModel)
        await rig.openFirst()
        let strip = rig.model.strips.first
        #expect(strip?.id == "needsModel")
        #expect(strip?.text == "Notes need a model. It downloads once and runs on this Mac.")
        #expect(strip?.actions.map(\.title) == ["Open Models"])
        #expect(rig.model.statusLine == .init(kind: .attention, text: "Notes model not installed"))
        await rig.model.perform("models.open")
        #expect(rig.modelsOpened.count == 1)
    }

    @Test("notes being written: read-only strip with the part, a status line with progress")
    func writing() async {
        let rig = StatesRig(state: .writing(done: 2, of: 5))
        await rig.openFirst()
        let strip = rig.model.strips.first
        #expect(strip?.id == "writing")
        #expect(strip?.tone == .accent)
        #expect(strip?.text == "Agent is writing notes · 2 of 5 · read-only until it finishes")
        #expect(rig.model.statusLine == .init(kind: .busy(progress: 0.4), text: "Writing notes 2/5"))
        #expect(rig.model.statusSummary == "1 notes · 1 writing")
    }

    @Test("a finished note has no strip and no status line")
    func ready() async {
        let rig = StatesRig()
        await rig.openFirst()
        #expect(rig.model.strips.isEmpty)
        #expect(rig.model.statusLine == nil)
    }

    @Test("a failed save: Try again writes to the same place, Choose another place asks, close dismisses")
    func saveError() async throws {
        let rig = StatesRig()
        await rig.openFirst()
        rig.saver.answer = .fails
        await rig.model.saveMarkdown()
        let strip = try #require(rig.model.strips.first)
        #expect(strip.id == "save")
        #expect(strip.tone == .error)
        #expect(strip.isDismissible)
        #expect(strip.actions.map(\.id) == ["save.retry", "save.other"])
        #expect(strip.actions.map(\.title) == ["Try again", "Choose another place…"])

        await rig.model.perform("save.retry")
        #expect(rig.saver.retries == 1)
        #expect(rig.model.feedback == .saveFailed)
        rig.saver.answer = .saved
        await rig.model.perform("save.other")
        #expect(rig.saver.retries == 1)
        #expect(rig.saver.saved.count == 3)
        #expect(rig.model.strips.isEmpty)

        rig.saver.answer = .fails
        await rig.model.saveMarkdown()
        rig.model.dismissStrip("save")
        #expect(rig.model.strips.isEmpty)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
