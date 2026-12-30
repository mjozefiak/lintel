import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// The plugin's change numbers, in the test's hands.
@MainActor
final class ChangeCounter {
    private(set) var numbers = ChangeNumbers()
    /// `nil`: the number all sources share.
    func raise(_ source: PluginID? = nil) { numbers.raise(source.map { [$0] }) }
}

/// What `notes.sqlite` answers, and how often its readers asked.
@MainActor
private final class StoredAnswers {
    var heads: [OverlayLayerHead]?
    var gate: Gate?
    var reads = 0

    func pass() async {
        reads += 1
        await gate?.pass()
    }

    static func head(_ markdown: String) -> OverlayLayerHead {
        OverlayLayerHead(layerID: "notes", markdown: markdown, provenance: [], seedSpeakers: [])
    }
}

/// Meetings with one distinct word each, over a library and a change number only the test moves.
@MainActor
private final class ChangeRig {
    let changes = ChangeCounter()
    let meetings: ScriptedNoteSource
    /// The clock of the moment an emptied list says nothing.
    let quiet = LintelTestSupport.TestClock()
    let model: NotesWorkspaceModel

    static let words = ["kumkwat", "morela", "agrest", "pigwa"]

    static func key(_ word: String) -> NoteKey { Fixtures.key("meetings", word) }
    static func id(_ word: String) -> NoteItemID { .live(key(word)) }

    init(configure: (inout NotesWorkspaceModel.Environment) -> Void = { _ in }) {
        let summaries = Self.words.enumerated().map { index, word in
            Fixtures.summary("meetings", word, secondsAgo: Double(index * 120 + 60), title: "Spotkanie \(word)")
        }
        meetings = ScriptedNoteSource("meetings", items: summaries)
        for summary in summaries {
            meetings.contents[summary.id] = NoteContent(
                summary: summary,
                layers: [
                    NoteLayer(id: "transcript", author: .stt, markdown: "Ustalenia \(summary.id.id).", version: "1")
                ],
                speakers: [], details: [])
        }
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([meetings]), clock: NeverClock()), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), now: { Fixtures.epoch }, locale: Locale(identifier: "en_US"))
        environment.clock = quiet
        // The set of sources never changes, and `run()` goes on until it is cancelled.
        environment.sourceSetChanges = { AsyncStream { _ in } }
        environment.changeNumbers = { [changes] in changes.numbers }
        configure(&environment)
        model = NotesWorkspaceModel(environment: environment)
    }

    /// The meeting is deleted at its source and the number goes up; the section is not told yet.
    func delete(_ word: String) {
        meetings.items = meetings.items.filter { $0.id != Self.key(word) }
        meetings.contents[Self.key(word)] = nil
        changes.raise()
    }

    /// The words of `deleted` that the model still holds.
    func held(of deleted: Set<String>) -> [String] {
        var texts = model.rows.map { $0.summary.title ?? "" }
        texts += model.groups.flatMap(\.rows).map { $0.summary.title ?? "" }
        for document in model.documents.values {
            texts.append(document.summary?.title ?? "")
            texts += document.layers.map(\.markdown)
            texts += document.blocks.map(\.source)
            texts.append(document.markdown ?? "")
        }
        return deleted.filter { word in texts.contains { $0.contains(word) } }.sorted()
    }

    func run() async -> Task<Void, Never> {
        let shown = Latch()
        model.firstReadShown = { shown.open() }
        let run = Task { await model.run() }
        await shown.wait()
        model.firstReadShown = nil
        return run
    }
}

@MainActor
@Suite("Notes: text read before a change is not shown", .timeLimit(.minutes(1)))
struct NotesChangeNumberTests {
    @Test("a list read that ends after a deletion is read again, not shown")
    func heldListRead() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold()
        rig.meetings.listGate = gate
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        gate.release()
        await refresh.value
        #expect(rig.model.rows.map(\.id.key.id) == ["morela", "agrest", "pigwa"])
    }

    @Test("a note read that ends after a deletion is read again, not shown")
    func heldContentRead() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold()
        rig.meetings.contentGate = gate
        rig.model.select(row: ChangeRig.id("kumkwat"))
        let preview = Task { await rig.model.loadPreview(ChangeRig.id("kumkwat")) }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        gate.release()
        await preview.value
        let document = try #require(rig.model.previewDocument)
        #expect(document.phase == .gone)
        #expect(document.layers.isEmpty && document.blocks.isEmpty)
    }

    @Test("off screen the list and the notes are emptied as the section is told, before anything is read")
    func offScreenDropIsAtOnce() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        rig.model.open(ChangeRig.id("morela"))
        await rig.model.loadContent(ChangeRig.id("morela"))
        rig.delete("kumkwat")
        rig.model.somethingChanged()
        // Nothing was awaited since.
        #expect(rig.model.rows.isEmpty)
        #expect(rig.model.total == 0)
        #expect(rig.model.currentDocument?.content == nil)
        #expect(rig.model.screen == .blank)
        #expect(rig.model.statusLine == nil)
        #expect(rig.model.statusRight == "")
        #expect(rig.model.showsEncryptionNote)
        #expect(rig.model.currentID == ChangeRig.id("morela"))
        #expect(rig.model.explorer.selection == ChangeRig.id("morela"))
        #expect(
            await waitForObserved("the list and the note") {
                rig.model.rows.count == 3 && rig.model.currentDocument?.phase == .loaded
            })
        #expect(rig.model.screen == .list)
        #expect(rig.model.explorer.selection == ChangeRig.id("morela"))
    }

    @Test("an emptied list says nothing for 150 ms, then that it is being read")
    func quietThenOpening() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold(next: 2)
        rig.meetings.listGate = gate
        rig.delete("kumkwat")
        rig.model.somethingChanged()
        await gate.held.wait(atLeast: 1)
        let run = Task { await rig.model.run() }
        await rig.quiet.waitForSleepers(1)
        #expect(rig.model.screen == .blank)
        rig.quiet.advance(by: .milliseconds(149))
        #expect(rig.quiet.sleeperCount == 1)
        #expect(rig.model.screen == .blank)
        rig.quiet.advance(by: .milliseconds(1))
        #expect(await waitForObserved("the sentence") { rig.model.screen == .loading })
        #expect(rig.model.statusLine?.text == "Opening notes…")
        gate.release()
        #expect(await waitForObserved("the list") { rig.model.screen == .list })
        run.cancel()
        await run.value
    }

    @Test("a list never read says at once that it is being read, and stays unread")
    func neverReadStaysUnread() async {
        let rig = ChangeRig()
        rig.changes.raise()
        await rig.model.sourceSetChanged()
        #expect(rig.model.screen == .loading)
        #expect(rig.meetings.listCalls == 0)
    }

    @Test("on screen nothing is emptied: the section reads again by itself")
    func onScreenNothingIsEmptied() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let reads = rig.meetings.listCalls
        rig.changes.raise()
        rig.model.somethingChanged()
        #expect(rig.model.rows.count == 4)
        #expect(rig.meetings.listCalls == reads)
        run.cancel()
        await run.value
    }

    @Test("leaving the section drops what a change left behind, while the last read still runs")
    func leftDuringARead() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let gate = Gate()
        gate.hold(next: 8)
        rig.meetings.listGate = gate
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        run.cancel()
        #expect(await waitForObserved("the rows to go") { rig.model.rows.isEmpty })
        gate.hold(next: 0)
        gate.release()
        await refresh.value
        await run.value
        #expect(rig.held(of: ["kumkwat"]) == [])
    }

    @Test("leaving the section with nothing changed keeps what is shown")
    func leftWithNothingChanged() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let reads = rig.meetings.listCalls
        run.cancel()
        await run.value
        // What the leaving asked for has run once the main actor has come round.
        await Task { @MainActor in }.value
        #expect(rig.model.rows.count == 4)
        #expect(rig.meetings.listCalls == reads)
    }

    @Test("after a change the next page is not added to the old rows: the list is read again")
    func nextPageAfterAChange() async {
        let rig = ChangeRig { $0.pageSize = 2 }
        await rig.model.refresh()
        rig.delete("kumkwat")
        await rig.model.loadMore()
        #expect(rig.model.rows.map(\.id.key.id) == ["morela", "agrest"])
    }

    @Test("a page read across a change is not added")
    func nextPageAcrossAChange() async {
        let rig = ChangeRig { $0.pageSize = 2 }
        await rig.model.refresh()
        let gate = Gate()
        gate.hold()
        rig.meetings.listGate = gate
        let page = Task { await rig.model.loadMore() }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        gate.release()
        await page.value
        #expect(rig.model.rows.map(\.id.key.id) == ["morela", "agrest"])
    }

    @Test(
        "a source that stops answering keeps the note on screen only while nothing changed", arguments: [false, true])
    func failingSourceAfterAChange(changed: Bool) async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let id = ChangeRig.id("kumkwat")
        rig.model.open(id)
        await rig.model.loadContent(id)
        let document = try #require(rig.model.documents[id])
        try #require(document.phase == .loaded)
        if changed { rig.changes.raise() }
        rig.meetings.contentBehavior = .throwsError
        await rig.model.loadContent(id)
        #expect(document.phase == (changed ? .unavailable : .loaded))
        #expect(document.layers.isEmpty == changed)
        #expect(document.blocks.isEmpty == changed)
    }

    private func copyRig(_ stored: StoredAnswers) -> (ChangeRig, NoteItemID) {
        let rig = ChangeRig { environment in
            environment.overlayHeads = { _ in
                let heads = await stored.heads
                await stored.pass()
                return heads
            }
        }
        let id = NoteItemID.detached(ChangeRig.key("kept"), startedAtMs: 1)
        rig.model.open(id)
        return (rig, id)
    }

    @Test("a copy read before a change is read again")
    func heldCopyRead() async throws {
        let stored = StoredAnswers()
        let (rig, id) = copyRig(stored)
        stored.heads = [StoredAnswers.head("porzeczka")]
        let gate = Gate()
        gate.hold()
        stored.gate = gate
        let read = Task { await rig.model.loadContent(id) }
        await gate.held.wait(atLeast: 1)
        stored.heads = []
        rig.changes.raise()
        gate.release()
        await read.value
        let document = try #require(rig.model.documents[id])
        #expect(document.phase == .gone)
        #expect(document.layers.isEmpty)
    }

    @Test("a store that cannot be read is not a note without text")
    func unreadableIsNotGone() async throws {
        let stored = StoredAnswers()
        let (rig, id) = copyRig(stored)
        let document = try #require(rig.model.documents[id])
        await rig.model.loadContent(id)
        #expect(document.phase == .unavailable)
        stored.heads = [StoredAnswers.head("porzeczka")]
        await rig.model.loadContent(id)
        #expect(document.phase == .loaded)
        stored.heads = nil
        await rig.model.loadContent(id)
        #expect(document.phase == .loaded)
        #expect(!document.layers.isEmpty)
        stored.heads = []
        await rig.model.loadContent(id)
        #expect(document.phase == .gone)
        #expect(document.layers.isEmpty)
    }

    @Test("history and comments read before a change are read again", arguments: [false, true])
    func heldPaneRead(history: Bool) async throws {
        let stored = StoredAnswers()
        let rig = ChangeRig { environment in
            environment.loadHistory = { _, _ in
                await stored.pass()
                return .none
            }
            environment.loadComments = { _, _ in
                await stored.pass()
                return .none
            }
        }
        await rig.model.refresh()
        let id = ChangeRig.id("kumkwat")
        rig.model.open(id)
        await rig.model.loadContent(id)
        let gate = Gate()
        gate.hold()
        stored.gate = gate
        stored.reads = 0
        let read = Task {
            if history { await rig.model.loadHistory(for: id) } else { await rig.model.refreshComments(id) }
        }
        await gate.held.wait(atLeast: 1)
        rig.changes.raise()
        gate.release()
        await read.value
        #expect(stored.reads == 2)
    }

    @Test("\"Make note\" takes the dictation's text from its source once something changed")
    func makeNoteAfterAChange() async throws {
        let dictation = ScriptedNoteSource("dictation")
        let summary = Fixtures.summary("dictation", "1", secondsAgo: 60, title: "Dyktowanie")
        func content(_ word: String) -> NoteContent {
            NoteContent(
                summary: summary, layers: [NoteLayer(id: "original", author: .stt, markdown: word, version: word)],
                speakers: [], details: [])
        }
        dictation.items = [summary]
        dictation.contents[summary.id] = content("kumkwat")
        let changes = ChangeCounter()
        let taken = Mutex<[String]>([])
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([dictation]), clock: NeverClock()),
            pasteboard: RecordingPasteboard())
        environment.changeNumbers = { changes.numbers }
        environment.canCreateNotes = true
        environment.canEditNotes = true
        environment.createNote = { text in
            taken.withLock { $0.append(text) }
            return nil
        }
        let model = NotesWorkspaceModel(environment: environment)
        let id = NoteItemID.live(summary.id)
        await model.refresh()
        model.open(id)
        await model.loadContent(id)
        dictation.contents[summary.id] = content("morela")
        await model.makeNote(from: id)
        changes.raise()
        await model.makeNote(from: id)
        #expect(taken.withLock { $0 } == ["kumkwat", "morela"])
    }

    @Test("leaving drops an open note that was not read again yet")
    func leftBeforeTheNoteWasReadAgain() async throws {
        let rig = ChangeRig()
        let run = await rig.run()
        let id = ChangeRig.id("morela")
        rig.model.open(id)
        await rig.model.loadContent(id)
        let gate = Gate()
        gate.hold(next: 4)
        rig.meetings.contentGate = gate
        rig.changes.raise()
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        run.cancel()
        #expect(
            await waitForObserved("the note to be emptied", guard: .seconds(5)) {
                rig.model.currentDocument?.content == nil
            })
        gate.hold(next: 0)
        gate.release()
        await refresh.value
        await run.value
    }

    @Test("off screen the delete question, which holds a title, closes at once")
    func deleteQuestionCloses() async throws {
        let rig = ChangeRig { $0.canDeleteNotes = true }
        await rig.model.refresh()
        await rig.model.requestDelete(ChangeRig.id("kumkwat"))
        try #require(rig.model.pendingDelete != nil)
        rig.changes.raise()
        rig.model.somethingChanged()
        #expect(rig.model.pendingDelete == nil)
    }

    @Test("My notes that are no longer stored leave the open note")
    func erasedMyNotesLeave() async throws {
        let stored = StoredAnswers()
        let rig = ChangeRig { environment in
            environment.overlayHeads = { _ in await stored.heads }
        }
        stored.heads = [
            OverlayLayerHead(layerID: NotesStore.mineLayer, markdown: "porzeczka", provenance: [], seedSpeakers: [])
        ]
        await rig.model.refresh()
        let id = ChangeRig.id("kumkwat")
        rig.model.open(id)
        await rig.model.loadContent(id)
        let document = try #require(rig.model.documents[id])
        rig.model.showMyNotes(document)
        try #require(document.myNotes?.text == "porzeczka")
        stored.heads = []
        rig.changes.raise()
        await rig.model.loadContent(id)
        #expect(document.myNotes?.text == "")
    }
}

@MainActor
@Suite("Notes: changes and reads in any order", .serialized, .timeLimit(.minutes(5)))
struct NotesChangeNumberInterleavingTests {
    /// Deletions, visits and reads in any order, the telling early or late: whenever the section was told while off
    /// screen, and in the end, nothing deleted is held.
    @Test("random interleavings", arguments: 0..<60 as Range<UInt64>)
    func randomInterleavings(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let rig = ChangeRig()
        var present = ChangeRig.words
        var deleted: Set<String> = []
        var run: Task<Void, Never>?
        var reads: [Task<Void, Never>] = []
        let listGate = Gate()
        let contentGate = Gate()
        rig.meetings.listGate = listGate
        rig.meetings.contentGate = contentGate
        var untold = false
        await rig.model.refresh()

        for _ in 0..<40 {
            switch random.next(9) {
            case 0:
                if let running = run {
                    running.cancel()
                    run = nil
                } else {
                    run = Task { await rig.model.run() }
                }
            case 1:
                if let word = present.randomElement(using: &random) {
                    rig.model.select(row: ChangeRig.id(word))
                    reads.append(Task { await rig.model.loadPreview(ChangeRig.id(word)) })
                }
            case 2:
                if let word = present.randomElement(using: &random) {
                    rig.model.open(ChangeRig.id(word))
                    reads.append(Task { await rig.model.loadContent(ChangeRig.id(word)) })
                } else {
                    rig.model.closeFullWindow()
                }
            case 3: reads.append(Task { await rig.model.refresh() })
            case 4:
                if present.count > 1, let word = present.randomElement(using: &random) {
                    present.removeAll { $0 == word }
                    deleted.insert(word)
                    rig.delete(word)
                    untold = true
                }
            case 5:
                if untold {
                    untold = false
                    rig.model.somethingChanged()
                }
            case 6: listGate.hold(next: Int(random.next(3)))
            case 7: contentGate.hold(next: Int(random.next(3)))
            default:
                listGate.release()
                contentGate.release()
            }
            for _ in 0..<random.next(4) { await Task.yield() }
        }

        listGate.hold(next: 0)
        contentGate.hold(next: 0)
        listGate.release()
        contentGate.release()
        for read in reads { await read.value }
        run?.cancel()
        await run?.value
        // The last telling, as the plugin would do it.
        rig.changes.raise()
        rig.model.somethingChanged()
        #expect(rig.held(of: deleted) == [], "seed \(seed), off screen")
        let last = await rig.run()
        #expect(await waitForObserved("the list") { rig.model.rows.count == present.count })
        #expect(rig.held(of: deleted) == [], "seed \(seed), at the return")
        last.cancel()
        await last.value
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return seed ^ (seed >> 29)
    }

    mutating func next(_ limit: UInt64) -> UInt64 { (next() >> 17) % limit }
}

@MainActor
@Suite("Notes: an editor with the user's words through a change", .finishesRigs, .timeLimit(.minutes(1)))
struct NotesChangeNumberEditorTests {
    @Test("a source that fails after a change does not take the editor that was typed into")
    func typedEditorStays() async throws {
        let rig = try ReconRig()
        rig.publish([rig.rig.layer("- agrest w notatkach", id: "notes", version: "n1")])
        let changes = ChangeCounter()
        var environment = NotesWorkspaceModel.Environment(library: rig.library, pasteboard: RecordingPasteboard())
        environment.registry = rig.registry
        environment.changeNumbers = { changes.numbers }
        environment.canEditNotes = true
        let store = rig.store
        environment.overlayHeads = { item in try? NoteOverlayContent.heads(for: item, in: store) }
        environment.makeEditingSession = { content, layerID, document in
            NoteEditingSession.make(
                content: content, layerID: layerID, store: store, registry: rig.registry, model: document,
                readOnly: false)
        }
        let model = NotesWorkspaceModel(environment: environment)
        let id = NoteItemID.live(rig.key)
        model.open(id)
        await model.loadContent(id)
        model.beginEditing(id)
        let document = try #require(model.documents[id])
        let session = try #require(document.session)
        let typed = "- dopisane"
        session.handle(NoteEditorEdit(text: typed, range: 0..<typed.utf16.count, changeInLength: typed.utf16.count))
        changes.raise()
        rig.source.contentBehavior = .throwsError
        await model.loadContent(id)
        #expect(document.session === session)
        #expect(document.content != nil)
        _ = await session.flush(closingSession: true)
    }
}

extension NotesChangeNumberEditorTests {
    /// An open meeting that can be edited, over the store.
    private func edited() async throws -> (ReconRig, ChangeCounter, NotesWorkspaceModel, NoteDocumentModel) {
        let rig = try ReconRig()
        rig.publish([rig.rig.layer("- agrest w notatkach", id: "notes", version: "n1")])
        let changes = ChangeCounter()
        var environment = NotesWorkspaceModel.Environment(library: rig.library, pasteboard: RecordingPasteboard())
        environment.registry = rig.registry
        environment.changeNumbers = { changes.numbers }
        environment.canEditNotes = true
        environment.canDeleteNotes = true
        let store = rig.store
        environment.overlayHeads = { item in try? NoteOverlayContent.heads(for: item, in: store) }
        environment.makeEditingSession = { content, layerID, document in
            NoteEditingSession.make(
                content: content, layerID: layerID, store: store, registry: rig.registry, model: document,
                readOnly: false)
        }
        let model = NotesWorkspaceModel(environment: environment)
        let id = NoteItemID.live(rig.key)
        model.open(id)
        await model.loadContent(id)
        let document = try #require(model.documents[id])
        return (rig, changes, model, document)
    }

    @Test("a note that is gone closes its editor and the delete question")
    func goneNoteIsLetGo() async throws {
        let (rig, changes, model, document) = try await edited()
        model.beginEditing(document.id)
        try #require(document.session != nil)
        await model.requestDelete(document.id)
        try #require(model.pendingDelete != nil)
        rig.source.contents[rig.key] = nil
        changes.raise()
        await model.loadContent(document.id)
        #expect(document.phase == .gone)
        #expect(document.session == nil)
        #expect(model.pendingDelete == nil)
    }

    @Test("each way the user's words are in a note keeps it from being replaced")
    func holdsTyping() async throws {
        let (_, _, model, document) = try await edited()
        #expect(!document.holdsTyping)
        document.lock.move(to: .flushing)
        #expect(document.holdsTyping)
        document.lock.move(to: .idle)
        model.beginEditing(document.id)
        let session = try #require(document.session)
        #expect(!document.holdsTyping)
        document.freezeLayer("notes")
        #expect(document.holdsTyping)
        document.unfreezeAll()
        session.writer.submit("- porzeczka")
        #expect(document.holdsTyping)
        _ = await session.flush()
        #expect(!document.holdsTyping)
        let pad = MyNotesPad(text: "", session: session, readOnlyReason: nil)
        document.myNotes = pad
        document.leaveEditing(notifying: false)
        document.unfreezeAll()
        #expect(!document.holdsTyping)
        pad.edit(NoteEditorEdit(text: "a", range: 0..<1, changeInLength: 1))
        #expect(document.holdsTyping)
        await pad.flush()
    }
}

@MainActor
@Suite("Notes: what raises the change number", .timeLimit(.minutes(1)))
struct NotesChangeNumberPluginTests {
    private struct Rig {
        let harness: NotesHarness
        let store: NotesStore
        let source = ScriptedNoteSource("meetings")
        let clock = ManualClock()
        let passes = CountLatch()
        let plugin: NotesPlugin

        @MainActor init() throws {
            harness = try NotesHarness()
            store = try harness.openStore()
            let source = source
            plugin = NotesPlugin(
                context: makeContext(
                    storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain,
                    noteSources: { [source] }, noteSourcesChanged: { AsyncStream { _ in } }, clock: clock))
            plugin.trashSweepPassFinished = { [passes] in passes.increment() }
        }

        @MainActor func finish() async {
            await plugin.deactivate()
            clock.finish()
        }
    }

    @Test("a note of the user's deleted for good")
    func manualNoteDeletedNow() async throws {
        let rig = try Rig()
        let key = try rig.store.createManualNote(body: "porzeczka", now: Fixtures.epoch)
        _ = try rig.store.trashManualNotes([key], at: Fixtures.epoch)
        #expect(rig.plugin.changeNumbers.of("notes") == 0)
        try await rig.plugin.manualTrash.deleteNow([key.rawValue])
        #expect(rig.plugin.changeNumbers.of("notes") == 1)
        #expect(rig.plugin.changeNumbers.of("meetings") == 0)
        await rig.finish()
    }

    @Test("a note deleted in the section")
    func deletedInTheSection() async throws {
        let rig = try Rig()
        let key = try rig.store.createManualNote(body: "porzeczka", now: Fixtures.epoch)
        try await rig.plugin.workspace.environment.deleteNote(.live(key))
        #expect(rig.plugin.changeNumbers.of("notes") == 1)
        #expect(rig.plugin.changeNumbers.of("meetings") == 0)
        await rig.finish()
    }

    @Test("a source that says its notes changed, with the section off screen")
    func aSourceChanged() async throws {
        let rig = try Rig()
        rig.source.items = [Fixtures.summary("meetings", "kumkwat", secondsAgo: 60, title: "kumkwat")]
        try await rig.plugin.activate()
        await rig.passes.wait(atLeast: 1)
        let model = rig.plugin.workspace
        await model.refresh()
        try #require(model.rows.count == 1)
        // The sweeps and the change number each hold a stream of the source.
        await rig.source.waitForChangeStream(2)
        let before = rig.plugin.changeNumbers
        rig.source.items = []
        rig.source.signalChange()
        #expect(await waitForObserved("the row to go") { model.rows.isEmpty })
        #expect(rig.plugin.changeNumbers.of("meetings") > before.of("meetings"))
        #expect(rig.plugin.changeNumbers.of("dictation") == before.of("dictation"))
        await rig.finish()
    }

    @Test("a source that joins the set is followed too")
    func aSourceThatJoins() async throws {
        let harness = try NotesHarness()
        let meetings = ScriptedNoteSource(
            "meetings", items: [Fixtures.summary("meetings", "kumkwat", secondsAgo: 60, title: "kumkwat")])
        let dictation = ScriptedNoteSource(
            "dictation", items: [Fixtures.summary("dictation", "morela", secondsAgo: 120, title: "morela")])
        let box = SourceBox([meetings])
        let told = Mutex<[AsyncStream<Void>.Continuation]>([])
        let plugin = NotesPlugin(
            context: makeContext(
                storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain,
                noteSources: { box.sources },
                noteSourcesChanged: {
                    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                    told.withLock { $0.append(continuation) }
                    return stream
                },
                clock: ManualClock()))
        try await plugin.activate()
        let model = plugin.workspace
        await model.refresh()
        try #require(model.rows.count == 1)

        box.sources = [meetings, dictation]
        for continuation in told.withLock({ $0 }) { continuation.yield() }
        #expect(await waitForObserved("the joined source's row") { model.rows.count == 2 })
        dictation.items = []
        dictation.signalChange()
        #expect(await waitForObserved("its row to go") { model.rows.map(\.id.key.id) == ["kumkwat"] })
        await plugin.deactivate()
    }

    @Test("a sweep that detaches a copy")
    func aSweep() async throws {
        let rig = try Rig()
        try rig.store.insertDocument(.overlay("m1", body: "porzeczka", author: "human"))
        rig.source.existing = []
        try await rig.plugin.activate()
        await rig.passes.wait(atLeast: 1)
        #expect(rig.plugin.changeNumbers.of("meetings") == 1)
        #expect(rig.plugin.changeNumbers.of("dictation") == 0)
        await rig.finish()
    }

    @Test("a read of the store that fails answers with no heads, not with none")
    func failedRead() async throws {
        let rig = try Rig()
        try rig.store.insertDocument(.overlay("m1", body: "porzeczka", author: "human"))
        let item = NoteItemID.live(Fixtures.key("meetings", "m1"))
        let model = rig.plugin.workspace
        #expect(await model.environment.overlayHeads(item)?.count == 1)
        try rig.plugin.library.store?.close()
        #expect(await model.environment.overlayHeads(item) == nil)
        await rig.finish()
    }

    @Test("a library that cannot be read answers with no heads, not with none")
    func unreadableLibrary() async throws {
        let rig = try Rig()
        try rig.store.insertDocument(.overlay("m1", body: "porzeczka", author: "human"))
        let item = NoteItemID.live(Fixtures.key("meetings", "m1"))
        #expect(await rig.plugin.workspace.environment.overlayHeads(item)?.count == 1)
        let locked = MemoryKeychain()
        locked.failReads(with: .interactionNotAllowed)
        let other = NotesPlugin(
            context: makeContext(
                storage: rig.harness.directory, settings: rig.harness.settingsStore, keychain: locked))
        #expect(await other.workspace.environment.overlayHeads(item) == nil)
        await other.deactivate()
        await rig.finish()
    }
}
