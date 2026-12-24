import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// A copy with a comment of the user's outlives its recording, whatever the state of the thread. All data is
/// synthetic.
@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(5))) struct CommentedCopiesTests {
    enum Threads: CaseIterable, Sendable {
        case resolved, open, mixed

        var statuses: [CommentStatus] {
            switch self {
            case .resolved: [.resolved]
            case .open: [.open]
            case .mixed: [.resolved, .open]
            }
        }
    }

    /// How Notes learns that a recording is gone: an expiry or a deletion takes one, "Clear" takes all, and opening
    /// the note can find it first.
    enum Gone: CaseIterable, Sendable { case one, all, onOpen }

    private let text = "## Decisions\n\n- Ship on Monday."

    @MainActor
    private final class Rig {
        let r: ReconRig
        let source: ScriptedNoteSource
        private let text: String

        init(_ owner: PluginID, text: String) throws {
            r = try ReconRig()
            source = ScriptedNoteSource(owner)
            r.box.sources = [source]
            self.text = text
        }

        /// A recorded note the user never edited, with one comment thread per entry.
        func note(_ id: String, threads: [(author: String, status: CommentStatus)]) throws -> (NoteKey, Int64) {
            let key = NoteKey(pluginID: source.pluginID, id: id)
            let layer = r.rig.layer(text, id: "notes", version: "n1")
            let doc = try r.rig.seededDocument(layer, key: key)
            let content = r.rig.content(key: key, layers: [layer])
            source.contents[key] = content
            source.items.append(content.summary)
            let head = try r.rig.head(doc.id)
            let range = (head.body as NSString).range(of: "Monday")
            let anchor = try #require(CommentAnchors.make(in: head.body, range: range))
            for thread in threads {
                let number = try r.store.addThread(
                    docID: doc.id, author: thread.author, body: "Who decided?", anchor: anchor,
                    anchorRevisionID: head.id, now: r.rig.started)
                if thread.status == .resolved {
                    try r.store.setThreadStatus(
                        docID: doc.id, threadID: number, status: .resolved, now: r.rig.started)
                }
            }
            return (key, doc.id)
        }

        /// The recording of `key` goes; `staying` is what the source still has.
        func lose(_ key: NoteKey, staying: [NoteKey]) async {
            source.contents[key] = nil
            source.items.removeAll { !staying.contains($0.id) }
            source.existing = Set(staying)
            await r.reconciler.sweep()
        }
    }

    @Test(arguments: [PluginID("meetings"), PluginID("dictation")], Threads.allCases)
    func aCopyWithTheUsersCommentOutlivesItsRecording(_ owner: PluginID, _ threads: Threads) async throws {
        for gone in Gone.allCases {
            let t = try Rig(owner, text: text)
            let comments = threads.statuses.map { (author: CommentService.userAuthor, status: $0) }
            let (key, doc) = try t.note("commented", threads: comments)
            let (other, _) = try t.note("plain", threads: [])
            // Listed while its plugin is off.
            #expect(try t.r.store.keptOverlays(excludingPlugins: []).map(\.key) == [key])

            switch gone {
            case .one: await t.lose(key, staying: [other])
            case .all: await t.lose(key, staying: [])
            case .onOpen:
                t.source.contents[key] = nil
                #expect(await t.r.reconciler.reconcile(key) == .detached)
            }
            try t.r.store.applyRetention(now: t.r.rig.started)

            #expect(try t.r.store.detachedOverlays().map(\.key) == [key], "\(gone)")
            #expect(try t.r.store.comments(of: doc).count == comments.count, "\(gone)")
            #expect(try t.r.store.keptCopyCount(owner: owner) == 1, "\(gone)")
            #expect(try t.r.store.exportableDocumentIDs().contains(doc), "\(gone)")
        }
    }

    @Test func aResolvedCommentOfTheAgentAloneKeepsNothing() async throws {
        let t = try Rig("meetings", text: text)
        let (key, _) = try t.note("m1", threads: [(author: "agent", status: .resolved)])
        #expect(try t.r.store.keptCopyCount(owner: "meetings") == 0)

        await t.lose(key, staying: [])

        #expect(try t.r.store.detachedOverlays().isEmpty)
    }

    @Test func anOpenCommentOfAnotherAuthorStillKeeps() async throws {
        let t = try Rig("meetings", text: text)
        let (key, _) = try t.note("m1", threads: [(author: "agent", status: .open)])

        await t.lose(key, staying: [])

        #expect(try t.r.store.detachedOverlays().map(\.key) == [key])
        #expect(try t.r.store.keptCopyCount(owner: "meetings") == 1)
    }
}
