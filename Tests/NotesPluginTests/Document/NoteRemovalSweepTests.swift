import Foundation
import GRDB
import LintelKit
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that records removals, over the scripted source.
final class RemovalSource: NoteSourceRemovals, Sendable {
    private struct State {
        var removed: Set<NoteKey> = []
        var fails = false
        /// Answered on top of what was asked, whatever it is.
        var extra: Set<NoteKey> = []
        var asked: [[NoteKey]] = []
    }

    let base = ScriptedNoteSource("voicenotes")
    private let state = Mutex(State())

    var pluginID: PluginID { base.pluginID }
    var asked: [[NoteKey]] { state.withLock { $0.asked } }
    var removed: Set<NoteKey> {
        get { state.withLock { $0.removed } }
        set { state.withLock { $0.removed = newValue } }
    }
    var fails: Bool {
        get { state.withLock { $0.fails } }
        set { state.withLock { $0.fails = newValue } }
    }
    var extra: Set<NoteKey> {
        get { state.withLock { $0.extra } }
        set { state.withLock { $0.extra = newValue } }
    }

    func removedKeys(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        let answer: Set<NoteKey>? = state.withLock { state in
            state.asked.append(keys)
            return state.fails ? nil : state.removed.intersection(keys).union(state.extra)
        }
        guard let answer else { throw ScriptedError() }
        return answer
    }

    func list(matching query: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        try await base.list(matching: query, after: after, limit: limit)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await base.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? { try await base.content(for: key) }
    func delete(_ key: NoteKey) async throws { try await base.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { base.actions(for: key) }
    func makeChanges() -> AsyncStream<Void> { base.makeChanges() }
}

/// Notes with a meetings source and a voice notes source.
@MainActor
private final class RemovalRig {
    let rig: DocRig
    let meetings = ScriptedNoteSource("meetings")
    let voice = RemovalSource()
    let box: SourceBox
    let registry: NoteDocumentRegistry
    let library: NoteLibrary
    let reconciler: SourceReconciler
    let detacher: RegistryOverlayDetacher

    var store: NotesStore { rig.store }
    let key = NoteKey(pluginID: "voicenotes", id: "v1")
    let other = NoteKey(pluginID: "voicenotes", id: "v2")

    init() throws {
        rig = try DocRig()
        box = SourceBox([meetings, voice])
        registry = NoteDocumentRegistry(log: rig.log)
        detacher = RegistryOverlayDetacher(store: rig.store, registry: registry)
        library = NoteLibrary(
            sources: { [box] in box.sources }, overlays: StoreOverlayIndex(store: rig.store), detacher: detacher,
            clock: rig.clock)
        reconciler = SourceReconciler(
            store: rig.store, library: library, detacher: detacher, registry: registry, clock: rig.clock, log: rig.log)
        let store = rig.store
        registry.cleanup = { open in _ = try? store.deleteUnkeptDetached(excluding: open) }
        rig.onFinish { [registry] in registry.discardAll() }
    }

    func layer(_ text: String = "words", version: String = "v1") -> NoteLayer {
        rig.layer(text, id: "words", version: version, author: .stt)
    }

    /// Edits of the user on a note's layer, and a comment on them.
    @discardableResult
    func edited(_ key: NoteKey, comment: String? = nil, text: String = "my edit") async throws -> DocumentRecord {
        let document = try rig.seededDocument(layer(), key: key)
        let writer = rig.writer(.existing(docID: document.id))
        writer.submit(text)
        try await writer.flush(closingSession: true)
        if let comment {
            try rig.addComment(doc: document.id, anchorRevision: try rig.head(document.id).id, status: comment)
        }
        return document
    }

    func rows(_ table: String) throws -> Int {
        try store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    /// Everything Notes holds of the key, by row.
    func held(_ key: NoteKey) throws -> (documents: Int, entries: Int) {
        try store.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_doc WHERE key = ?", arguments: [key.rawValue])
                    ?? 0,
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM note_folder_entry WHERE key = ?", arguments: [key.rawValue]) ?? 0
            )
        }
    }

    func file(_ key: NoteKey) throws {
        try store.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO note_folder (id, uuid, name, created_at, sort) VALUES (1, 'f', 'F', 1, 1)")
            try db.execute(
                sql: "INSERT INTO note_folder_entry (key, folder_id, added_at) VALUES (?, 1, 1)",
                arguments: [key.rawValue])
        }
    }
}

@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(1))) struct NoteRemovalSweepTests {
    @Test func aRemovedNoteTakesItsEditsRevisionsCommentsAndFolderEntry() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "resolved")
        try await r.edited(r.other, comment: "open")
        try r.file(r.key)
        r.voice.removed = [r.key]
        r.voice.base.existing = [r.other]

        await r.reconciler.sweep()

        #expect(try r.held(r.key) == (0, 0))
        #expect(try r.held(r.other).documents == 1)
        // Only the other note's revisions and comment are left.
        #expect(try r.rows("note_comment") == 1)
        #expect(
            try r.store.read { db in
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM note_revision WHERE doc_id NOT IN (SELECT id FROM note_doc)")
            } == 0)
    }

    @Test func copiesDetachedBeforeAreDeletedToo() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "resolved")
        r.voice.base.existing = []
        await r.reconciler.sweep()
        #expect(try r.held(r.key).documents == 1, "not removed: the edits are kept as a copy")
        #expect(try r.store.liveDocuments(key: r.key).isEmpty)

        r.voice.removed = [r.key]
        await r.reconciler.sweep()
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func aRemovedNoteNeverBecomesAKeptCopyOnTheWay() async throws {
        // The tombstone appears after the removal pass of this sweep asked, before the detach.
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "open")
        r.voice.base.existing = []
        r.voice.removed = [r.key]
        await r.library.sweep()
        #expect(try r.store.liveDocuments(key: r.key).count == 1, "left for the removal pass")
        #expect(try r.held(r.key).documents == 1)
        await r.reconciler.sweep()
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func anErrorMeansUnknownAndNothingChanges() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "resolved")
        try r.file(r.key)
        r.voice.removed = [r.key]
        r.voice.base.existing = []
        r.voice.base.existsBehavior = .throwsError
        r.voice.fails = true

        await r.reconciler.sweep()
        await r.reconciler.trashSweep()
        #expect(await r.reconciler.reconcile(r.key) != .removed)
        #expect(try r.held(r.key) == (1, 1))
        #expect(try r.store.liveDocuments(key: r.key).count == 1)

        // `exists` answers "gone" but the removals cannot be read: nothing is deleted or turned into a copy.
        r.voice.base.existsBehavior = .answers
        await r.reconciler.sweep()
        #expect(await r.reconciler.reconcile(r.key) == .unavailable)
        #expect(try r.held(r.key).documents == 1)
        #expect(try r.store.liveDocuments(key: r.key).count == 1)
    }

    @Test func whileTheSourceIsOffNothingChangesAndTheNextSweepFinishes() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key)
        r.voice.removed = [r.key]
        r.box.sources = [r.meetings]
        await r.library.refreshSources()
        await r.reconciler.sweep()
        #expect(try r.store.liveDocuments(key: r.key).count == 1)

        r.box.sources = [r.meetings, r.voice]
        await r.library.refreshSources()
        await r.reconciler.sweep()
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func notesClosedForHoursDeletesAtItsFirstSweep() async throws {
        // The source removed the note while Notes was not running: a fresh library and reconciler over the store.
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "resolved")
        r.voice.removed = [r.key]
        let library = NoteLibrary(
            sources: { [box = r.box] in box.sources }, overlays: StoreOverlayIndex(store: r.store),
            detacher: r.detacher, clock: r.rig.clock)
        let reconciler = SourceReconciler(
            store: r.store, library: library, detacher: r.detacher, registry: r.registry, clock: r.rig.clock,
            log: r.rig.log)
        await reconciler.sweep()
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func theChangeOfASourceDeletesWithoutWaitingForTheFullSweep() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key)
        r.voice.removed = [r.key]
        await r.reconciler.trashSweep()
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func openingARemovedNoteDeletesInsteadOfDetaching() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key, comment: "open")
        r.voice.removed = [r.key]
        #expect(await r.reconciler.reconcile(r.key) == .removed)
        #expect(try r.held(r.key).documents == 0)
    }

    @Test func anOpenEditorIsStoppedWithoutWriting() async throws {
        let r = try RemovalRig()
        let document = try await r.edited(r.key)
        let writer = r.registry.writer(for: .live(r.key, layer: "words"), item: .live(r.key)) {
            r.rig.writer(.existing(docID: document.id), registry: r.registry)
        }
        writer.submit("typed and not saved yet")
        // A pad with no row yet: its first write would create the overlay again.
        let seed = try r.rig.plan(r.layer(), key: r.other)
        let unsaved = r.registry.writer(for: .live(r.other, layer: "words"), item: .live(r.other)) {
            r.rig.writer(.seed(seed), registry: r.registry)
        }
        unsaved.submit("typed")
        var discarded = Set<NoteItemID>()
        r.registry.onDiscard = { discarded.formUnion($0) }
        r.voice.removed = [r.key, r.other]

        await r.reconciler.sweep()

        #expect(discarded == [.live(r.key), .live(r.other)])
        #expect(r.registry.documentIDs.isEmpty)
        writer.submit("after the removal")
        _ = try? await writer.flush()
        _ = try? await unsaved.flush()
        #expect(try r.held(r.key).documents == 0)
        #expect(try r.held(r.other).documents == 0)
        #expect(try r.rows("note_revision") == 0)
    }

    @Test func aSourceCanOnlyRemoveKeysItWasAskedAboutAndOwns() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key)
        let meeting = NoteKey(pluginID: "meetings", id: "m1")
        try await r.edited(meeting)
        let manual = try r.store.createManualNote(body: "mine", now: r.rig.started)
        r.voice.extra = [meeting, manual, r.other]
        r.meetings.existing = [meeting]

        await r.reconciler.sweep()

        #expect(r.voice.asked.allSatisfy { $0.allSatisfy { $0.pluginID == "voicenotes" } })
        #expect(try r.held(meeting).documents == 1)
        #expect(try r.held(manual).documents == 1)
        #expect(try r.held(r.key).documents == 1)
    }

    @Test func theStoreNeverDeletesAManualNoteByThisWay() throws {
        let r = try RemovalRig()
        let manual = try r.store.createManualNote(body: "mine", now: r.rig.started)
        #expect(try r.store.deleteRemovedNotes([manual]) == 0)
        #expect(try r.held(manual).documents == 1)
        #expect(try r.store.heldSourceKeys().isEmpty)
    }

    @Test func aFailedDeleteIsTriedAgain() async throws {
        let r = try RemovalRig()
        try await r.edited(r.key)
        try r.store.write { db in
            try db.execute(
                sql: "CREATE TRIGGER stop BEFORE DELETE ON note_doc BEGIN SELECT RAISE(ABORT, 'full disk'); END")
        }
        try r.file(r.key)
        r.voice.removed = [r.key]
        await r.reconciler.sweep()
        #expect(try r.held(r.key) == (1, 1), "one transaction")

        try r.store.write { db in try db.execute(sql: "DROP TRIGGER stop") }
        await r.reconciler.sweep()
        #expect(try r.held(r.key) == (0, 0))
    }

    @Test func manyKeysAreAskedInBatches() async throws {
        let keys = (0..<1_200).map { NoteKey(pluginID: "voicenotes", id: "n\($0)") }
        let source = RemovalSource()
        source.removed = Set(keys)
        let removed = await NoteRemovalSweep.removed(keys, of: source, clock: ManualClock(), budget: .seconds(60))
        #expect(removed == keys)
        #expect(source.asked.map(\.count) == [500, 500, 200])
    }
}
