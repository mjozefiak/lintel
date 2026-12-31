import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// One writer per document, and typed text goes over the head only while it descends from it.
@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(5)))
struct OneWriterTests {
    private func lend(_ r: ReconRig, _ doc: DocumentRecord) -> RevisionWriter {
        r.registry.lend(
            docID: doc.id, store: r.store, for: .live(r.key, layer: "notes"), item: .live(r.key), clock: r.rig.clock,
            log: r.rig.log)
    }

    private var id: NoteDocumentID { .live(NoteKey(pluginID: "meetings", id: "m1"), layer: "notes") }

    @Test func anEditorOpenedDuringAWriteFromOutsideGetsThatWriter() throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent"))
        let lent = lend(r, doc)
        let editors = r.registry.writer(for: id, item: .live(r.key)) {
            Issue.record("a second writer was made")
            return lent
        }
        #expect(editors === lent)
        r.registry.giveBack(lent)
        #expect(r.registry.writer(for: id) === lent, "the editor holds it")
    }

    @Test func aBorrowedWriterNobodyElseHoldsIsForgottenWithTheLastGiveBack() throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent"))
        let first = lend(r, doc)
        let second = lend(r, doc)
        #expect(first === second)
        r.registry.giveBack(second)
        #expect(r.registry.writer(for: id) === first)
        r.registry.giveBack(first)
        #expect(r.registry.documentIDs.isEmpty)
    }

    @Test func aNoteLeftDuringAWriteKeepsItsWriterUntilTheWriteEnds() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent"))
        let held = r.registry.writer(for: id, item: .live(r.key)) { r.rig.writer(.existing(docID: doc.id)) }
        let lent = lend(r, doc)
        await r.registry.release(item: .live(r.key))
        #expect(r.registry.writer(for: id) === held, "still borrowed")
        r.registry.giveBack(lent)
        #expect(r.registry.documentIDs.isEmpty)
    }

    @Test func aReconciliationGivesItsWriterBack() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent", version: "n1"))
        r.publish([r.rig.layer("agent again", version: "n2")])
        await r.reconciler.reconcile(r.key)
        #expect(try r.rig.head(doc.id).body == "agent again")
        #expect(r.registry.documentIDs.isEmpty)

        // With an editor's writer there, that one writes, and it stays.
        let held = r.registry.writer(for: id, item: .live(r.key)) { r.rig.writer(.existing(docID: doc.id)) }
        r.publish([r.rig.layer("agent once more", version: "n3")])
        await r.reconciler.reconcile(r.key)
        #expect(try r.rig.head(doc.id).body == "agent once more")
        #expect(r.registry.writer(for: id) === held)
    }

    @Test func aBufferThatDoesNotShowTheMovedHeadNeverGoesOverIt() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("seed"))
        let writer = r.rig.writer(.existing(docID: doc.id))
        writer.rebase(on: "seed")
        writer.submit("seed A")
        try await writer.flush()
        try await writer.appendApplied(author: .agent, body: "agent")
        writer.submit("seed A k")
        guard case .keptAsProposal(let kept) = try await writer.flush() else {
            Issue.record("expected a proposal")
            return
        }
        #expect(try r.rig.head(doc.id).body == "agent")
        writer.submit("seed A kk")
        #expect(try await writer.flush() == .keptAsProposal(revisionID: kept), "the same buffer, the same proposal")

        // The editor shows the head now: its typing follows from it, and the kept text stays as it was.
        #expect(writer.rebase(on: "agent"))
        writer.submit("agent k")
        try await writer.flush()
        #expect(try r.rig.head(doc.id).body == "agent k")
        #expect(try r.store.revision(id: kept)?.body == "seed A kk")
        #expect(try r.store.revision(id: kept)?.state == .proposed)
    }

    @Test func discardingTheKeptTextDoesNotLetTheOldBufferOverTheHead() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("seed"))
        let writer = r.rig.writer(.existing(docID: doc.id))
        writer.rebase(on: "seed")
        writer.submit("seed A")
        try await writer.flush()
        try await writer.appendApplied(author: .agent, body: "agent")
        writer.submit("seed A k")
        guard case .keptAsProposal(let kept) = try await writer.flush() else {
            Issue.record("expected a proposal")
            return
        }
        try await writer.discardProposal(id: kept, confirmedRemoval: true)
        writer.submit("seed A kk")
        guard case .keptAsProposal(let next) = try await writer.flush() else {
            Issue.record("expected a second proposal")
            return
        }
        #expect(next != kept)
        #expect(try r.rig.head(doc.id).body == "agent")
    }

    /// The kept text is written by the same retry as any other: a store that refuses once loses nothing.
    @Test func aFailedWriteOfTheKeptTextIsWrittenByTheRetry() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("seed"))
        let writer = r.rig.writer(.existing(docID: doc.id))
        writer.rebase(on: "seed")
        writer.submit("seed A")
        try await writer.flush()
        try await writer.appendApplied(author: .agent, body: "agent")

        // The first write into the proposal fails, then the one that makes it grow.
        try r.rig.failNextInsert(body: "seed A k")
        writer.submit("seed A k")
        await #expect(throws: (any Error).self) { try await writer.flush() }
        try r.rig.clearFault()
        guard case .keptAsProposal(let kept) = try await writer.flush() else {
            Issue.record("the retry did not keep the text")
            return
        }
        #expect(try r.store.revision(id: kept)?.body == "seed A k")

        try r.store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fault_update BEFORE UPDATE ON note_revision
                    BEGIN SELECT RAISE(ABORT, 'injected'); END
                    """)
        }
        writer.submit("seed A kk")
        await #expect(throws: (any Error).self) { try await writer.flush() }
        try r.store.write { db in try db.execute(sql: "DROP TRIGGER fault_update") }
        #expect(try await writer.flush() == .keptAsProposal(revisionID: kept))
        #expect(try r.store.revision(id: kept)?.body == "seed A kk")
        #expect(try r.rig.head(doc.id).body == "agent")
    }

    /// The first write is measured against the text the editor shows, not against the head that moved meanwhile.
    @Test func theFirstWriteOfAnEditorThatShowsAnOlderHead() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("seed"))
        let writer = r.rig.writer(.existing(docID: doc.id))
        writer.rebase(on: "seed")
        try await writer.appendApplied(author: .agent, body: "agent")
        writer.submit("seed k")
        _ = try await writer.flush()
        #expect(try r.rig.head(doc.id).body == "agent")
        #expect(try r.store.revisions(of: doc.id).contains { $0.state == .proposed && $0.body == "seed k" })
        await writer.closeSession()
    }

    /// Every writer comes from the registry, which keeps one per document. A new place that makes one has to be
    /// added here, after checking that it goes through the registry.
    @Test func onlyTheRegistryAndTheEditingSessionMakeAWriter() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var makers: [String: Int] = [:]
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines) {
                let code = line.components(separatedBy: "//").first ?? ""
                if code.range(of: #"\bRevisionWriter(\.init)?\("#, options: .regularExpression) != nil {
                    makers[file.lastPathComponent, default: 0] += 1
                }
            }
        }
        // The session's four: an editor and My notes, each with an open store or one opened at the first write,
        // all inside `registry.writer(for:)`.
        #expect(makers == ["NoteDocumentRegistry.swift": 1, "NoteEditingSession.swift": 4])
    }
}
