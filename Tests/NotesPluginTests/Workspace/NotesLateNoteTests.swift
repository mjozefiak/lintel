import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

private let mine = "- moje zdanie"

/// An open meeting over the store; the source's answers and the time of the reads of its text are the test's.
@MainActor
final class SlowNote {
    let rig: ReconRig
    let changes = ChangeCounter()
    /// The clock of the reads of the note's text.
    let clock = LintelTestSupport.TestClock()
    let model: NotesWorkspaceModel
    let id: NoteItemID

    /// `padClock` is the clock of My notes' own save after a pause.
    init(
        padClock: any Clock<Duration> = NeverClock(),
        configure: (inout NotesWorkspaceModel.Environment) -> Void = { _ in }
    ) throws {
        rig = try ReconRig()
        rig.publish([rig.rig.layer("- agrest w notatkach", id: "notes", version: "n1")])
        var environment = NotesWorkspaceModel.Environment(library: rig.library, pasteboard: RecordingPasteboard())
        environment.clock = clock
        environment.registry = rig.registry
        environment.changeNumbers = { [changes] in changes.numbers }
        environment.canEditNotes = true
        environment.canDeleteNotes = true
        let store = rig.store
        let registry = rig.registry
        environment.overlayHeads = { item in try? NoteOverlayContent.heads(for: item, in: store) }
        environment.makeEditingSession = { content, layerID, document in
            NoteEditingSession.make(
                content: content, layerID: layerID, store: store, registry: registry, model: document,
                readOnly: false, clock: NeverClock())
        }
        environment.makeMineSession = { content in
            NoteEditingSession.makeMine(
                content: content, store: store, registry: registry, readOnly: false, clock: padClock)
        }
        configure(&environment)
        model = NotesWorkspaceModel(environment: environment)
        id = .live(rig.key)
    }

    var mineDocument: NoteDocumentID { .live(rig.key, layer: NotesStore.mineLayer) }

    func storedMine() throws -> String? {
        NoteOverlayContent.mine(heads: try NoteOverlayContent.heads(for: id, in: rig.store))
    }

    func open() async throws -> NoteDocumentModel {
        model.open(id)
        await model.loadContent(id)
        return try #require(model.documents[id])
    }

    func openWithMyNotes() async throws -> (NoteDocumentModel, MyNotesPad) {
        let document = try await open()
        model.showMyNotes(document)
        let pad = try #require(document.myNotes)
        pad.edit(NoteEditorEdit(text: mine, range: 0..<mine.utf16.count, changeInLength: mine.utf16.count))
        return (document, pad)
    }

    /// The source changes the note's text.
    func publishNew(_ text: String = "- gruszka", version: String = "n2") {
        rig.publish([rig.rig.layer(text, id: "notes", version: version)])
        changes.raise("meetings")
    }

    /// The `call`-th read of the text has reached the source and has its time running.
    func started(_ call: Int) async throws {
        try #require(await clock.waitForSleepCalls(call))
        await rig.source.waitForContentStarts(call)
    }

    func end() {
        clock.finish()
    }
}

enum NoteOnScreen: CaseIterable, Sendable {
    case preview, fullWindow, myNotesJustTyped, myNotesSavedSince, myNotesInPreview, editor
}

enum LateAnswer: CaseIterable, Sendable {
    case once, twice, gone
}

@MainActor
@Suite("Notes: an open note whose text is late", .serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct NotesLateNoteTests {
    @Test(
        "it waits without a word of failure, keeps what is the user's, and takes the text when it comes",
        arguments: NoteOnScreen.allCases, LateAnswer.allCases)
    func lateText(shown: NoteOnScreen, answer: LateAnswer) async throws {
        let note = try SlowNote()
        defer { note.end() }
        let model = note.model
        await model.refresh()
        model.select(row: note.id)
        let document: NoteDocumentModel
        var pad: MyNotesPad?
        var session: NoteEditingSession?
        switch shown {
        case .preview:
            await model.loadPreview(note.id)
            document = try #require(model.previewDocument)
        case .fullWindow:
            document = try await note.open()
        case .myNotesJustTyped, .myNotesSavedSince:
            (document, pad) = try await note.openWithMyNotes()
            // Saved: the second or two after the last character have passed.
            if shown == .myNotesSavedSince { await pad?.flush() }
        case .myNotesInPreview:
            model.selectPreviewTab(.mine)
            await model.loadPreview(note.id)
            document = try #require(model.previewDocument)
            model.prepareMyNotes(document)
            pad = try #require(document.myNotes)
            pad?.edit(NoteEditorEdit(text: mine, range: 0..<mine.utf16.count, changeInLength: mine.utf16.count))
            await pad?.flush()
        case .editor:
            document = try await note.open()
            model.beginEditing(note.id)
            session = try #require(document.session)
            session?.handle(NoteEditorEdit(text: mine, range: 0..<mine.utf16.count, changeInLength: mine.utf16.count))
            await session?.flush()
        }
        try #require(document.phase == .loaded)

        let calls = note.rig.source.contentCalls
        note.rig.source.contentBehavior = .hangs
        note.publishNew()
        let read = Task { await model.loadContent(note.id) }
        try await note.started(calls + 1)
        let gate = Gate()
        if answer != .twice {
            // What the next read finds: it is held until the waiting note was looked at.
            gate.hold()
            note.rig.source.contentGate = gate
            note.rig.source.contentBehavior = .answers
            if answer == .gone { note.rig.source.contents[note.rig.key] = nil }
        }
        note.clock.advance(by: .milliseconds(150))
        await read.value

        if shown == .editor {
            // Typed into: it is not read over.
            #expect(document.session === session)
            #expect(document.phase == .loaded)
            gate.release()
            _ = await session?.flush(closingSession: true)
            return
        }
        try await note.started(calls + 2)
        func expectWaiting() {
            #expect(document.isAwaited)
            #expect(document.layers.isEmpty && document.blocks.isEmpty && document.summary == nil)
            #expect(document.drawnPhase(showingPad: false) == .loading)
            guard let pad else {
                #expect(document.drawnPhase(showingPad: true) == .loading)
                return
            }
            #expect(document.myNotes === pad)
            #expect(pad.text == mine)
            #expect(document.drawnPhase(showingPad: true) == .loaded)
            #expect(note.rig.registry.writer(for: note.mineDocument) != nil)
        }
        expectWaiting()
        if answer == .twice {
            note.rig.source.contentBehavior = .answers
            gate.hold()
            note.rig.source.contentGate = gate
            // The read the note asked for by itself has the list's first limit, not the budget.
            note.clock.advance(by: .milliseconds(150))
            #expect(note.clock.sleeperCount == 1)
            note.clock.advance(by: .milliseconds(450))
            try await note.started(calls + 3)
            expectWaiting()
        }
        gate.release()

        if answer == .gone {
            #expect(await waitForObserved("the note to go") { document.phase == .gone })
            #expect(document.myNotes == nil && document.session == nil)
            await model.awaitRelease(note.id)
            if pad != nil { #expect(try note.storedMine() == mine) }
            return
        }
        #expect(await waitForObserved("the new text") { document.layers.map(\.markdown) == ["- gruszka"] })
        #expect(document.phase == .loaded)
        if let pad {
            #expect(document.myNotes === pad)
            #expect(pad.text == mine)
            await pad.flush()
            #expect(try note.storedMine() == mine)
        }
    }

    enum BeforeThePause: CaseIterable { case nothing, closed, quit }

    @Test(
        "waiting for a late source saves My notes no sooner than a pause in typing does",
        arguments: BeforeThePause.allCases)
    func waitingDoesNotSave(left: BeforeThePause) async throws {
        let padClock = LintelTestSupport.TestClock()
        let note = try SlowNote(padClock: padClock)
        defer {
            padClock.finish()
            note.end()
        }
        let model = note.model
        let (document, pad) = try await note.openWithMyNotes()
        await padClock.waitForSleepers(2)
        let calls = note.rig.source.contentCalls
        note.rig.source.contentBehavior = .hangs
        note.publishNew()
        let read = Task { await model.loadContent(note.id) }
        try await note.started(calls + 1)
        note.clock.advance(by: .milliseconds(150))
        await read.value
        #expect(document.isAwaited && document.myNotes === pad)
        await model.awaitRelease(note.id)
        #expect(try note.storedMine() == nil)

        let sleeps: Int
        switch left {
        case .nothing:
            padClock.advance(by: .milliseconds(999))
            #expect(try note.storedMine() == nil)
            sleeps = padClock.sleepCalls
            padClock.advance(by: .milliseconds(1))
        case .closed:
            sleeps = padClock.sleepCalls
            model.closeFullWindow()
        case .quit:
            sleeps = padClock.sleepCalls
            await note.rig.registry.flushAll()
        }
        // The write is followed by the writer's idle timer.
        if left != .quit { await padClock.waitForSleepCalls(sleeps + 1) }
        #expect(try note.storedMine() == mine)
    }

    @Test(
        "a source that reports progress again and again keeps the field and never calls the note unreadable",
        arguments: [false, true])
    func progress(slowerThanTheReports: Bool) async throws {
        let note = try SlowNote()
        defer { note.end() }
        let model = note.model
        let (document, pad) = try await note.openWithMyNotes()
        await pad.flush()
        var reads: [Task<Void, Never>] = []
        for report in 1...20 {
            let calls = note.rig.source.contentCalls
            note.rig.source.contentBehavior = .hangs
            note.publishNew("- wersja \(report)", version: "n\(report + 1)")
            let read = Task { await model.loadContent(note.id) }
            reads.append(read)
            try await note.started(calls + 1)
            if slowerThanTheReports {
                // The next report comes 400 ms later, before this read has answered.
                note.clock.advance(by: .milliseconds(400))
                if report == 1 {
                    await read.value
                    try await note.started(calls + 2)
                }
            } else {
                note.rig.source.contentBehavior = .answers
                note.clock.advance(by: .milliseconds(150))
                await read.value
                let text = "- wersja \(report)"
                #expect(await waitForObserved("the report's text") { document.layers.map(\.markdown) == [text] })
                note.clock.advance(by: .milliseconds(250))
            }
            #expect(document.myNotes === pad)
            #expect(document.phase != .unavailable)
            if slowerThanTheReports { #expect(document.layers.isEmpty) }
        }
        note.rig.source.contentBehavior = .answers
        note.publishNew("- koniec", version: "n99")
        await model.loadContent(note.id)
        note.clock.advance(by: .seconds(10))
        for read in reads { await read.value }
        #expect(await waitForObserved("the last text") { document.layers.map(\.markdown) == ["- koniec"] })
        #expect(document.myNotes === pad)
        #expect(pad.text == mine)
    }

    @Test("a source that fails for a waiting My notes does not take the field")
    func failedReadKeepsMyNotes() async throws {
        let note = try SlowNote()
        defer { note.end() }
        let (document, pad) = try await note.openWithMyNotes()
        await pad.flush()
        note.rig.source.contentBehavior = .throwsError
        note.publishNew()
        await note.model.loadContent(note.id)
        #expect(document.myNotes === pad)
        #expect(document.isAwaited)
        #expect(document.layers.isEmpty)
    }

    @Test(
        "after the last read of its own a note says it cannot be read, My notes keep waiting",
        arguments: [false, true])
    func lastRead(withMyNotes: Bool) async throws {
        let note = try SlowNote()
        defer { note.end() }
        let document: NoteDocumentModel
        var pad: MyNotesPad?
        if withMyNotes {
            (document, pad) = try await note.openWithMyNotes()
            await pad?.flush()
        } else {
            document = try await note.open()
        }
        let calls = note.rig.source.contentCalls
        note.rig.source.contentBehavior = .hangs
        note.publishNew()
        let last = Task { await note.model.loadContent(note.id, attempt: LateSources.limits.count) }
        try await note.started(calls + 1)
        note.clock.advance(by: .seconds(5))
        await last.value
        #expect(document.phase == (withMyNotes ? .loading : .unavailable))
        #expect(document.myNotes === pad)
        #expect(document.layers.isEmpty)
    }
}

/// Conditions that nothing else would catch.
@MainActor
@Suite("Notes: what a change leaves behind", .finishesRigs, .timeLimit(.minutes(5)))
struct NotesChangeLeftoverTests {
    @Test("a pad that is still being written is not replaced by an older stored text")
    func savingPadStays() async throws {
        let note = try SlowNote()
        defer { note.end() }
        let (document, pad) = try await note.openWithMyNotes()
        try #require(pad.isSaving)
        note.publishNew()
        await note.model.loadContent(note.id)
        #expect(document.myNotes === pad)
        #expect(pad.text == mine)
        await pad.flush()
    }

    @Test("the delete question names the note as it is when it appears")
    func deleteQuestionReadsAfterTheWait() async throws {
        let rig = try ReconRig()
        rig.publish([rig.rig.layer("- agrest w notatkach", id: "notes", version: "n1")])
        let gate = Gate()
        var environment = NotesWorkspaceModel.Environment(library: rig.library, pasteboard: RecordingPasteboard())
        environment.canDeleteNotes = true
        environment.overlayHeads = { _ in
            await gate.pass()
            return []
        }
        let model = NotesWorkspaceModel(environment: environment)
        let id = NoteItemID.live(rig.key)
        await model.refresh()
        gate.hold()
        let asked = Task { await model.requestDelete(id) }
        await gate.held.wait(atLeast: 1)
        let old = try #require(rig.source.items.first)
        rig.source.items = [
            Fixtures.summary(
                old.id.pluginID, old.id.id, secondsAgo: 60, title: "Nowy tytuł", kind: old.kind)
        ]
        await model.refresh()
        gate.release()
        await asked.value
        #expect(model.pendingDelete?.title == "Nowy tytuł")
    }

    @Test("forgetting a note's text forgets its proposals")
    func proposalsGoWithTheText() async throws {
        let rig = try ReconRig()
        rig.publish([rig.rig.layer("- agrest w notatkach", id: "notes", version: "n1")])
        let document = NoteDocumentModel(id: .live(rig.key))
        document.apply(try #require(rig.source.contents[rig.key]), proposals: ["notes": 2])
        try #require(document.proposals == ["notes": 2])
        document.withdraw()
        #expect(document.proposals.isEmpty)
    }

    @Test("a deletion that fails half way still raises the number")
    func partialDeletionRaisesTheNumber() async throws {
        let harness = try NotesHarness()
        _ = try harness.openStore()
        let source = ScriptedNoteSource("meetings")
        source.deleteFails = true
        let plugin = NotesPlugin(
            context: makeContext(
                storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain,
                noteSources: { [source] }, noteSourcesChanged: { AsyncStream { _ in } }, clock: ManualClock()))
        let item = NoteItemID.live(Fixtures.key("meetings", "m1"))
        await #expect(throws: (any Error).self) { try await plugin.workspace.environment.deleteNote(item) }
        #expect(plugin.changeNumbers.of("meetings") == 1)
        await plugin.deactivate()
    }

    @Test("an erase that fails half way still raises the number")
    func failedEraseRaisesTheNumber() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "lintel-notes-erase-\(UUID().uuidString)", directoryHint: .isDirectory)
        let storage = root.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let plugin = NotesPlugin(context: makeContext(storage: storage, keychain: MemoryKeychain()))
        plugin.library.open()
        try #require(plugin.library.store).insertDocument(.manual("a"))
        // The folder cannot be taken out of its parent.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await #expect(throws: (any Error).self) { try await plugin.eraseNotesData() }
        #expect(plugin.changeNumbers.of("meetings") == 1)
    }
}
