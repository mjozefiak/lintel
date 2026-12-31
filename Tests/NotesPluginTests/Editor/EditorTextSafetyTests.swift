import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// What the user typed and what came from outside can always be got back, and an editor never writes old text over a
/// newer one it did not show. The real section view in a window that is never on the screen, the real store in a
/// temporary file: type A, let something happen, press one key, read the store.
@MainActor
@Suite(.serialized, .finishesRigs, .timeLimit(.minutes(5))) struct EditorTextSafetyTests {
    enum Note: String, CaseIterable, Sendable {
        /// A note of Notes' own.
        case manual
        /// The notes of a meeting that were edited before (a row in the store).
        case overlay
        /// The notes of a meeting nobody edited yet.
        case fresh
        /// My notes of a meeting.
        case mine
    }

    enum Event: String, CaseIterable, Sendable {
        case leaveEditingAndBack, leaveEditingAndBackAtOnce, otherNoteAndBack, otherNoteAndBackAtOnce
        case settingsAndBack, windowClosedAndOpened, sleepAndWake, quitAndStart
        case formattedRaw, textSize, layerAndBack
        case failedSaveThenRetry, failedSaveThenOtherNoteAndBack
        case agentLockEndsWithoutChange, agentApplies

        func applies(to note: Note) -> Bool {
            switch self {
            case .leaveEditingAndBack, .leaveEditingAndBackAtOnce, .formattedRaw: note != .mine
            case .agentLockEndsWithoutChange, .agentApplies: note != .mine
            case .layerAndBack: note != .manual
            default: true
            }
        }
    }

    nonisolated static let plain: [(Event, Note)] = Event.allCases.flatMap { event in
        Note.allCases.filter { event.applies(to: $0) }.map { (event, $0) }
    }

    /// The user's own changes, then something that leaves the text alone: A and the key are both in the head.
    @Test(arguments: plain) func whatWasTypedStays(event: Event, note: Note) async throws {
        let w = try await EditorWorld(note)
        try await w.openEditor()
        try w.type("AAA ")
        try await w.happen(event)
        try await w.openEditor()
        let shown = try #require(w.editor).string
        try w.type("K")
        await w.registry.flushAll()
        let result = try w.result(event.rawValue, shown: shown, external: event == .agentApplies)
        #expect(shown.contains("AAA "), "the editor shows what was typed")
        #expect(result.head.contains("AAA ") && result.head.contains("K"), "the store has A and the key")
        if event == .agentApplies { #expect(result.head.contains("XXX"), "the agent's text too") }
        #expect(result.anywhere("AAA "), "A is not gone")
        await w.finish()
    }

    enum Outside: String, CaseIterable, Sendable {
        /// The source has new notes and says so: the list and the open notes are read again.
        case newNotes
        /// Only the reconciliation of the open documents runs.
        case reconcileOnly
        case restore, applyProposal
    }

    nonisolated static let outside: [(Outside, Note, Bool)] = [
        (.newNotes, .overlay, true), (.newNotes, .overlay, false), (.newNotes, .fresh, true),
        (.newNotes, .fresh, false), (.newNotes, .mine, true), (.reconcileOnly, .overlay, true),
        (.reconcileOnly, .overlay, false), (.reconcileOnly, .fresh, true), (.reconcileOnly, .fresh, false),
        (.restore, .manual, true), (.restore, .overlay, true), (.restore, .manual, false),
        (.applyProposal, .overlay, true), (.restore, .fresh, true), (.applyProposal, .fresh, true),
    ]

    /// The text changes from outside under an open editor, with something typed or untouched; then one key.
    @Test(arguments: outside.indices) func aChangeFromOutsideUnderTheEditor(index: Int) async throws {
        let (event, note, typed) = Self.outside[index]
        // An overlay without user writing: only then the source's new text moves the head.
        let w = try await EditorWorld(note, userWriting: typed)
        try await w.openEditor()
        if typed { try w.type("AAA ") }
        try await w.happen(event)
        try await w.openEditor()
        // The editor nothing was typed in shows the new text. Without a row in the store only a new read of the
        // note can bring it: a reconciliation alone has nothing to reconcile.
        if !typed, note == .overlay || (note == .fresh && event == .newNotes) {
            #expect(await w.shows("the new text in the editor") { w.editor?.string.contains("XXX") == true })
        }
        let shown = try #require(w.editor).string
        let before = try w.head()
        try w.type("K")
        await w.registry.flushAll()
        if event == .newNotes || event == .reconcileOnly {
            // What the next event or opening does with a note that was not written before.
            await w.reconcileAgain()
        }
        let result = try w.result(
            "\(event.rawValue)\(typed ? "" : ", untouched")", shown: shown, external: event != .restore, before: before)
        if typed { #expect(result.anywhere("AAA "), "A is not gone") }
        #expect(result.head.contains("K"))
        if note != .mine, event != .restore {
            #expect(result.anywhere("XXX"), "the text from outside is not gone")
            if !typed {
                #expect(
                    result.head.contains("XXX") || result.proposals.contains { $0.contains("XXX") },
                    "the newer text is the head or a proposal, not silently replaced")
            }
        }
        await w.finish()
    }

    enum Way: String, CaseIterable, Sendable {
        case stays, settingsAndBack, leaveEditingAndBack, leaveEditingAndBackAtOnce, otherNoteAndBack, quitAndStart

        /// The editor on screen is still the one that lost the write: its buffer keeps going into the proposal.
        var keepsTheBuffer: Bool { self == .stays || self == .settingsAndBack }
    }

    /// The head moved under the writer (another writer): the typed text is kept as a proposal. What the editor made
    /// again shows, and where the next key goes.
    @Test(arguments: Way.allCases, [Note.overlay, .fresh])
    func aLostWriteKeepsBothTexts(way: Way, note: Note) async throws {
        let w = try await EditorWorld(note)
        try await w.openEditor()
        // The writer knows the head, then another writer moves it.
        try w.type("one ")
        await w.registry.flushAll()
        try await w.moveHeadElsewhere()
        try w.type("AAA ")
        await w.registry.flushAll()
        switch way {
        case .stays: break
        case .settingsAndBack: try await w.happen(EditorTextSafetyTests.Event.settingsAndBack)
        case .leaveEditingAndBack: try await w.happen(EditorTextSafetyTests.Event.leaveEditingAndBack)
        case .leaveEditingAndBackAtOnce: try await w.happen(EditorTextSafetyTests.Event.leaveEditingAndBackAtOnce)
        case .otherNoteAndBack: try await w.happen(EditorTextSafetyTests.Event.otherNoteAndBack)
        case .quitAndStart: try await w.happen(EditorTextSafetyTests.Event.quitAndStart)
        }
        try await w.openEditor()
        let shown = try #require(w.editor).string
        let before = try w.head()
        try w.type("K")
        await w.registry.flushAll()
        let result = try w.result("lost write, \(way.rawValue)", shown: shown, external: true, before: before)
        #expect(result.anywhere("AAA "), "A is not gone")
        #expect(result.anywhere("K"), "the key is not gone")
        #expect(result.anywhere("XXX"), "the other writer's text is not gone")
        #expect(result.proposals.count == 1, "one proposal holds the lost text")
        if way.keepsTheBuffer {
            #expect(result.proposals.first?.contains("K") == true && !result.head.contains("K"))
        } else {
            #expect(shown.contains("XXX"), "the editor shows the head")
            #expect(result.head.contains("XXX") && result.head.contains("K"), "the key is on the head")
            #expect(result.proposals.first?.contains("K") == false, "the kept text is as it was")
        }
        await w.finish()
    }

    /// Keys that arrive while Restore or Apply runs, into the editor that is still on screen.
    @Test(arguments: [Outside.restore, .applyProposal], [Note.overlay, .fresh])
    func keysDuringAHeadMove(event: Outside, note: Note) async throws {
        let w = try await EditorWorld(note)
        try await w.openEditor()
        try w.type("AAA ")
        let run = try await w.prepare(event)
        let old = try #require(w.editor)
        let start = Task { await run() }
        for _ in 0..<12 {
            await Task.yield()
            if old.window != nil { old.insertText("K", replacementRange: NSRange(location: 0, length: 0)) }
        }
        let typed = old.string
        await start.value
        w.r.rig.clock.advance(by: .seconds(1))
        await w.registry.flushAll()
        let result = try w.result("keys during \(event.rawValue)", shown: typed, external: true)
        let keys = typed.prefix { $0 == "K" }
        #expect(result.anywhere("AAA "), "A is not gone")
        #expect(result.anywhere(keys + "AAA "), "all \(keys.count) keys are kept")
        if event == .applyProposal { #expect(result.anywhere("XXX")) }
        await w.finish()
    }

    enum Step: CaseIterable, Sendable {
        case keepTyping, leave, leaveAtOnce, otherNote, otherNoteAtOnce, settings, window, restart, newNotes,
            reconcile, agent, restore, apply, otherWriter, failedSave, voiceNote
    }

    /// Editor, reconciliation, agent, Restore, Apply, a voice note and a writer nobody knows, in a random order with
    /// typing in between: every piece typed is in some revision at the end.
    @Test(arguments: 0..<16) func nothingTypedIsEverLost(seed: Int) async throws {
        var random = SeededRandom(seed: UInt64(seed) &+ 1)
        let note = Note.allCases[seed % Note.allCases.count]
        let w = try await EditorWorld(note, userWriting: seed < Note.allCases.count)
        var typed: [String] = []
        var steps: [Step] = []
        func type() throws {
            guard let editor = w.editor, editor.isEditable, w.model.currentDocument?.isEditing != false || note == .mine
            else { return }
            let token = "t\(seed)x\(typed.count);"
            try w.type(token)
            #expect(editor.string.contains(token))
            typed.append(token)
        }
        for round in 0..<20 {
            try await w.openEditor()
            // Typed and not yet written when the step comes.
            try type()
            let step = try #require(Step.allCases.randomElement(using: &random))
            steps.append(step)
            switch step {
            case .keepTyping: break
            case .leave: if note != .mine { try await w.happen(.leaveEditingAndBack) }
            case .leaveAtOnce: if note != .mine { try await w.happen(.leaveEditingAndBackAtOnce) }
            case .otherNote: try await w.happen(.otherNoteAndBack)
            case .otherNoteAtOnce: try await w.happen(.otherNoteAndBackAtOnce)
            case .settings: try await w.happen(.settingsAndBack)
            case .window: try await w.happen(.windowClosedAndOpened)
            case .restart: try await w.happen(.quitAndStart)
            case .newNotes:
                w.publishNew(round)
                await w.model.refresh()
                w.layOut()
            case .reconcile:
                w.publishNew(round)
                await w.reconciler.reconcileOpenDocuments()
                w.layOut()
            case .agent: if note != .mine { try await w.happen(.agentApplies) }
            case .restore, .apply:
                if let run = try await w.headMove(step == .restore ? .applied : .proposed, random: &random) {
                    let old = w.editor
                    let start = Task { await run() }
                    // Keys while it runs, into the editor still on screen.
                    for _ in 0..<Int.random(in: 0..<4, using: &random) {
                        await Task.yield()
                        if let old, old.window != nil, old.isEditable {
                            let token = "t\(seed)x\(typed.count);"
                            old.insertText(token, replacementRange: NSRange(location: 0, length: 0))
                            if old.string.contains(token) { typed.append(token) }
                        }
                    }
                    await start.value
                    w.layOut()
                }
            case .otherWriter:
                await w.registry.flushAll()
                // Only the user writes My notes.
                if note != .mine, try w.head() != nil { try await w.moveHeadElsewhere() }
            case .failedSave:
                if note != .mine { try await w.happen(.failedSaveThenOtherNoteAndBack) }
            case .voiceNote:
                // A voice note's words are read-only: nothing of them is written to Notes.
                try await w.voiceNoteArrives()
            }
            // Sometimes into whatever is on screen right after the step, without opening it again.
            if Bool.random(using: &random) { try type() }
        }
        await w.registry.flushAll()
        let stored = try w.everyStoredText()
        let lost = typed.filter { token in !stored.contains { $0.contains(token) } }
        #expect(lost.isEmpty, "lost \(lost) in \(note.rawValue) after \(steps)")
        #expect(typed.count >= 10, "the run typed something")
        // A writer let go after a failed write keeps its five-minute idle timer: let it end.
        w.r.rig.clock.advance(by: .seconds(600))
        await w.finish()
    }

    /// Deleting the note while it is edited: nothing comes back.
    @Test(arguments: Note.allCases) func aDeletedNoteStaysDeleted(note: Note) async throws {
        let w = try await EditorWorld(note)
        try await w.openEditor()
        try w.type("AAA ")
        let old = try #require(w.editor)
        await w.model.confirmDelete(
            .init(id: w.item, title: "t", subject: note == .manual ? .manual : .meeting, hasEdits: true))
        // Keys and Undo reach the old editor only while it is still in the window.
        if old.window != nil {
            old.insertText("K", replacementRange: NSRange(location: 0, length: 0))
            _ = old.tryToPerform(Selector(("undo:")), with: nil)
        }
        await w.shows("no editor") { w.editor == nil }
        await w.registry.flushAll()
        #expect(w.editor == nil, "no editor on a deleted note")
        #expect(try w.store.liveDocument(key: w.item.key, layer: w.layer) == nil)
        print("ROW|delete|\(note.rawValue)|editor \(w.editor == nil ? "gone" : "still there")|no row|-")
        await w.finish()
    }
}

/// SplitMix64: the same run for the same seed.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

struct StoredTexts {
    var head: String
    var applied: [String]
    var proposals: [String]
    func anywhere(_ text: String) -> Bool { (applied + proposals).contains { $0.contains(text) } }
}

@MainActor @Observable private final class SizeBox { var size = TextSize.default }

private struct SizedSection: View {
    let model: NotesWorkspaceModel
    let box: SizeBox
    var body: some View { NotesSectionView(model: model).lintelTextSize(box.size) }
}

@MainActor private final class EditorWorld {
    let note: EditorTextSafetyTests.Note
    let r: ReconRig
    var store: NotesStore
    var registry: NoteDocumentRegistry
    var library: NoteLibrary
    var reconciler: SourceReconciler
    var model: NotesWorkspaceModel!
    let window: OffScreenWindow
    let box = SizeBox()
    let item: NoteItemID
    let other: NoteItemID
    let layer: String
    let start = "# Start\n\nFirst line.\n\nLast line."

    init(_ note: EditorTextSafetyTests.Note, userWriting: Bool = true) async throws {
        self.note = note
        r = try ReconRig()
        store = r.store
        registry = r.registry
        library = r.library
        reconciler = r.reconciler
        let layers = [
            r.rig.layer(start, id: "notes", version: "n1"),
            r.rig.layer("Segment one.", id: "transcript", version: "t1", author: .stt),
        ]
        r.publish(layers)
        other = .live(try store.createManualNote(body: "Another note.", now: Date()))
        switch note {
        case .manual:
            item = .live(try store.createManualNote(body: start, now: Date()))
            layer = "body"
        case .overlay:
            if userWriting {
                try await r.editedOverlay(layers[0], text: start + "\n\nMine.")
            } else {
                try r.rig.seededDocument(layers[0])
            }
            item = .live(r.key)
            layer = "notes"
        case .fresh:
            item = .live(r.key)
            layer = "notes"
        case .mine:
            item = .live(r.key)
            layer = "mine"
        }
        window = OffScreenWindow(
            contentRect: NSRect(x: -9000, y: -9000, width: 1200, height: 800), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        model = makeModel()
        show()
        window.show()
        await model.refresh()
        layOut()
    }

    private func makeModel() -> NotesWorkspaceModel {
        let (store, registry, reconciler) = (store, registry, reconciler)
        var environment = NotesWorkspaceModel.Environment(library: library, pasteboard: RecordingPasteboard())
        environment.registry = registry
        environment.overlayHeads = { item in (try? NoteOverlayContent.heads(for: item, in: store)) ?? [] }
        environment.reconcile = { key in await reconciler.reconcile(key) }
        environment.installHistory(store: { store })
        environment.installWriting(
            store: { store }, registry: registry, settings: r.rig.harness.settings, clock: r.rig.clock)
        let library = library
        environment.canDeleteNotes = true
        environment.deleteNote = { item in
            try await NoteDeleter(library: library, store: store, registry: registry).delete(item)
        }
        environment.revise = { call in
            guard case .live(let key) = call.item, let writer = registry.writer(for: .live(key, layer: call.layer))
            else { return .cancelled }
            do {
                let head = try await writer.ensureDocument()
                for phase in [EditLock.Phase.flushing, .waitingForModel, .generating, .validating, .applying] {
                    call.lock.move(to: phase)
                }
                let id = try await writer.appendApplied(
                    author: .agent, body: head.body + "\n\nXXX agent.", expectingHead: head.revisionID)
                call.lock.move(to: .idle)
                return .applied(.init(revisionID: id, blocks: 1, threads: 1, skipped: [], rejected: 0))
            } catch {
                // As the real run: a refused write ends it and unlocks the editor.
                call.lock.move(to: .conflict)
                return .conflict
            }
        }
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        registry.onDiscard = { [weak model] items in model?.documentsDiscarded(items) }
        return model
    }

    func show() { window.contentView = NSHostingView(rootView: SizedSection(model: model, box: box)) }

    /// Draws what the model says now; SwiftUI applies a change of observable state in the layout pass.
    func layOut() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    /// Returns once the screen is as `condition` says.
    @discardableResult
    func shows(_ what: String, _ condition: () -> Bool) async -> Bool {
        await pollUntil(what, guard: .seconds(20)) {
            layOut()
            return condition()
        }
    }

    var editor: NoteEditorTextView? { find(window.contentView) }

    private func find(_ root: NSView?) -> NoteEditorTextView? {
        guard let root else { return nil }
        if let found = root as? NoteEditorTextView { return found }
        for view in root.subviews { if let found = find(view) { return found } }
        return nil
    }

    /// The editor of the note, opened the way a user does when it is not on screen.
    func openEditor() async throws {
        if model.currentID != item {
            model.open(item)
            await model.loadContent(item)
        }
        let document = try #require(model.currentDocument)
        // The view's own read of the note can replace the one awaited above.
        await shows("the note read") { document.phase == .loaded }
        // While an agent run applies, the pen opens no editor.
        await shows("the agent done") { !document.lock.isLocked }
        if note == .mine {
            if !document.showsMine { model.showMyNotes(document) }
        } else if !document.isEditing {
            if document.showsMine || document.layerID != layer { model.showLayer(layer, of: document) }
            await shows("the read view") { editor == nil }
            model.toggleEditing()
        }
        await shows("the editor") { editor != nil }
        _ = try #require(editor, "no editor for \(note)")
    }

    /// One change at the front of the editor on screen, through the text view.
    func type(_ text: String) throws {
        let editor = try #require(editor)
        window.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    }

    func head() throws -> String? {
        guard let doc = try store.liveDocument(key: item.key, layer: layer) else { return nil }
        return try store.headRevision(of: doc.id)?.body
    }

    func reconcileAgain() async {
        await reconciler.reconcile(r.key)
        layOut()
    }

    func result(_ event: String, shown: String, external: Bool, before: String? = nil) throws -> StoredTexts {
        let doc = try #require(try store.liveDocument(key: item.key, layer: layer), "no row")
        let chain = try store.revisions(of: doc.id)
        let head = try #require(try store.headRevision(of: doc.id)).body
        let result = StoredTexts(
            head: head, applied: chain.filter { $0.state == .applied }.map(\.body),
            proposals: chain.filter { $0.state == .proposed }.map(\.body))
        func marks(_ text: String) -> String {
            [("AAA ", "A"), ("XXX", "X"), ("K", "K")].filter { text.contains($0.0) }.map(\.1).joined(separator: "+")
        }
        let history = chain.map { "\($0.state == .applied ? "" : "\($0.state) ")\($0.author):[\(marks($0.body))]" }
        print(
            "ROW|\(event)|\(note.rawValue)|editor [\(marks(shown))]|before key [\(marks(before ?? ""))]|head [\(marks(head))]|\(history.joined(separator: " "))"
        )
        return result
    }

    // MARK: The random run

    func publishNew(_ round: Int) {
        r.publish([
            r.rig.layer("# New \(round)\n\nXXX from the model.", id: "notes", version: "n\(round + 2)"),
            r.rig.layer("Segment one.", id: "transcript", version: "t1", author: .stt),
        ])
    }

    /// Restore of an earlier revision or Apply of a waiting proposal, ready to click; `nil` when there is none.
    fileprivate func headMove(_ state: NoteRevisionState, random: inout SeededRandom) async throws -> (
        @MainActor () async -> Void
    )? {
        guard let document = model.currentDocument, note != .mine else { return nil }
        await registry.flushAll()
        await model.loadHistory(for: item)
        guard case .loaded(let snapshot) = document.history,
            let id = snapshot.revisions.filter({ $0.state == state && $0.id != snapshot.headID })
                .randomElement(using: &random)?.id
        else { return nil }
        let model = model!
        if state == .proposed { return { await model.applyProposal(revisionID: id) } }
        return { await model.restore(revisionID: id) }
    }

    func voiceNoteArrives() async throws {
        let key = NoteKey(pluginID: "meetings", id: "voice")
        r.publish(
            [NoteLayer(id: "words", author: .stt, markdown: "Said aloud.", version: "w1", isEditable: false)],
            key: key)
        await reconciler.reconcile(key)
        await model.refresh()
        layOut()
        #expect(try store.liveDocuments(key: key).isEmpty)
    }

    /// The text of every revision of the note, applied, proposed or set aside.
    func everyStoredText() throws -> [String] {
        try [layer].flatMap { layer -> [String] in
            guard let doc = try store.liveDocument(key: item.key, layer: layer) else { return [] }
            return try store.revisions(of: doc.id).map(\.body)
        }
    }

    // MARK: Events

    private func leaveAndComeBack(waiting: Bool) async throws {
        model.open(other)
        if waiting {
            await model.loadContent(other)
            await shows("the other note") { editor == nil }
        } else {
            // One frame: the view sees the other note, whose text is still being read.
            layOut()
        }
        model.open(item)
        if waiting { await model.loadContent(item) }
        layOut()
    }

    private func setFault(_ on: Bool) throws {
        try store.write { db in
            for verb in ["INSERT", "UPDATE"] {
                try db.execute(sql: "DROP TRIGGER IF EXISTS fault_\(verb)")
                if on {
                    try db.execute(
                        sql:
                            "CREATE TRIGGER fault_\(verb) BEFORE \(verb) ON note_revision BEGIN SELECT RAISE(ABORT, 'injected'); END"
                    )
                }
            }
        }
    }

    func happen(_ event: EditorTextSafetyTests.Event) async throws {
        let document = try #require(model.currentDocument)
        switch event {
        case .leaveEditingAndBack:
            model.toggleEditing()
            await shows("the read view") { editor == nil }
        case .leaveEditingAndBackAtOnce:
            model.toggleEditing()
            model.toggleEditing()
        case .otherNoteAndBack: try await leaveAndComeBack(waiting: true)
        case .otherNoteAndBackAtOnce: try await leaveAndComeBack(waiting: false)
        case .settingsAndBack:
            // `willHide` is awaited, then the section's view goes; the model stays as it was.
            await registry.flushAll()
            window.contentView = NSView()
            layOut()
            show()
            layOut()
        case .windowClosedAndOpened:
            await registry.flushAll()
            window.orderOut(nil)
            layOut()
            window.show()
            layOut()
        case .sleepAndWake:
            let center = NSWorkspace.shared.notificationCenter
            center.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
            r.rig.clock.advance(by: .seconds(3600))
            layOut()
            center.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
            layOut()
        case .quitAndStart: try await quitAndStart()
        case .formattedRaw:
            model.toggleEditorMode()
            layOut()
        case .textSize:
            box.size = .extraLarge
            layOut()
        case .layerAndBack:
            model.showLayer("transcript", of: document)
            await shows("the transcript") { editor == nil }
            if note == .mine {
                model.showLayer("notes", of: document)
            } else {
                model.showMyNotes(document)
            }
            layOut()
        case .failedSaveThenRetry, .failedSaveThenOtherNoteAndBack:
            try setFault(true)
            await registry.flushAll()
            layOut()
            if event == .failedSaveThenOtherNoteAndBack {
                try await leaveAndComeBack(waiting: true)
                // The leave's write may still be on its way. Without the fault it would succeed and let go of a
                // writer whose timer nothing cancels any more: it has to fail, as the save before it did.
                await model.awaitRelease(item)
            }
            try setFault(false)
            r.rig.clock.advance(by: .seconds(120))
            layOut()
        case .agentLockEndsWithoutChange:
            for phase in [EditLock.Phase.flushing, .waitingForModel, .generating] { document.lock.move(to: phase) }
            #expect(
                await shows("read-only while the agent writes") { editor?.isEditable == false })
            document.lock.move(to: .rejected)
            document.lock.reset()
            #expect(await shows("typing works again") { editor?.isEditable == true })
        case .agentApplies:
            let doc = try store.liveDocument(key: item.key, layer: layer)
            let record = CommentRecord(
                id: 1, docID: doc?.id ?? 0, threadID: 1, author: "human", createdAt: Date(), body: "c",
                anchorRevisionID: 1,
                anchor: CommentAnchor(start: 0, end: 1, blockHash: "", quote: "", prefix: "", suffix: ""),
                status: .open, resolvedAt: nil)
            await model.askAgent(CommentThread(threadID: 1, comments: [record]))
            layOut()
        }
    }

    /// A writer the registry does not know writes a new head.
    func moveHeadElsewhere() async throws {
        let doc = try #require(try store.liveDocument(key: item.key, layer: layer))
        // On the store open now: a restart closed the rig's first one.
        let writer = r.rig.adopt(RevisionWriter(store: store, target: .existing(docID: doc.id), clock: r.rig.clock))
        try await writer.appendApplied(author: .agent, body: "# Other\n\nXXX elsewhere.")
    }

    /// Everything before the click, and the click.
    func prepare(_ event: EditorTextSafetyTests.Outside) async throws -> @MainActor () async -> Void {
        let document = try #require(model.currentDocument)
        await registry.flushAll()
        if event == .applyProposal {
            r.publish([r.rig.layer("# New\n\nXXX from the model.", id: "notes", version: "n2")])
            await model.refresh()
        }
        await model.loadHistory(for: item)
        guard case .loaded(let snapshot) = document.history else { throw NotesError.readOnly }
        let model = model!
        if event == .applyProposal {
            let id = try #require(snapshot.revisions.first { $0.state == .proposed }).id
            return { await model.applyProposal(revisionID: id) }
        }
        let id = try #require(snapshot.revisions.filter { $0.state == .applied }.min { $0.seq < $1.seq }).id
        return { await model.restore(revisionID: id) }
    }

    func happen(_ event: EditorTextSafetyTests.Outside) async throws {
        let document = try #require(model.currentDocument)
        func publishNew() {
            r.publish([
                r.rig.layer("# New\n\nXXX from the model.", id: "notes", version: "n2"),
                r.rig.layer("Segment one.", id: "transcript", version: "t1", author: .stt),
            ])
        }
        switch event {
        case .newNotes:
            publishNew()
            await model.refresh()
        case .reconcileOnly:
            publishNew()
            await reconciler.reconcileOpenDocuments()
        case .restore:
            let writer = try #require(document.session?.writer)
            // First what was typed: a text submitted now would replace it in the buffer.
            await registry.flushAll()
            if (try head()) == start {
                // A second revision, so there is an earlier one to go back to.
                writer.submit(start + "\n\nLater.")
            }
            await registry.flushAll()
            await model.loadHistory(for: item)
            guard case .loaded(let snapshot) = document.history,
                let first = snapshot.revisions.filter({ $0.state == .applied }).min(by: { $0.seq < $1.seq })
            else {
                Issue.record("no history")
                return
            }
            await model.restore(revisionID: first.id)
        case .applyProposal:
            await registry.flushAll()
            publishNew()
            await model.refresh()
            await model.loadHistory(for: item)
            guard case .loaded(let snapshot) = document.history,
                let proposal = snapshot.revisions.first(where: { $0.state == .proposed })
            else {
                Issue.record("no proposal")
                return
            }
            await model.applyProposal(revisionID: proposal.id)
        }
        layOut()
    }

    private func quitAndStart() async throws {
        await registry.flushAll()
        window.contentView = NSView()
        layOut()
        registry.discardAll()
        try store.close()
        store = try r.rig.harness.openStore()
        registry = NoteDocumentRegistry(log: r.rig.log)
        let detacher = RegistryOverlayDetacher(store: store, registry: registry)
        let box = r.box
        library = NoteLibrary(
            sources: { box.sources }, overlays: StoreOverlayIndex(store: store), detacher: detacher, clock: r.rig.clock)
        reconciler = SourceReconciler(
            store: store, library: library, detacher: detacher, registry: registry, clock: r.rig.clock, log: r.rig.log)
        model = makeModel()
        show()
        await model.refresh()
        layOut()
    }

    func finish() async {
        window.contentView = nil
        window.close()
        // A wait on a source that nothing reads again ends by itself in the app; the test's clock does not move.
        await library.stop()
        await r.library.stop()
        registry.discardAll()
        r.registry.discardAll()
    }
}
