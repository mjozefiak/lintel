import AppKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import NotesPlugin

/// The views are hosted outside any window: nothing shows and nothing takes the keyboard.
@MainActor
private func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap { fields($0) }
}

enum NoteEntry: CaseIterable, Sendable { case reply, comment, title }

enum SlowSource: CaseIterable, Sendable { case late, silent, fails, changesTwice, deleted }

/// One note on a real panel, with something being written in it.
@MainActor
private final class EntryScreen {
    static let typed = "moje niedokonczone zdanie"
    let note: SlowNote
    let document: NoteDocumentModel
    let host: NSHostingView<AnyView>
    private(set) var field: NSTextField?

    init(_ entry: NoteEntry, threads: Int = 1) async throws {
        note = try SlowNote { environment in
            environment.loadComments = { _, layer in
                let threads = (1...Int64(threads)).map { number in
                    let comment = CommentRecord(
                        id: number, docID: 1, threadID: number, author: "human",
                        createdAt: Date(timeIntervalSince1970: 1), body: "komentarz", anchorRevisionID: 1,
                        anchor: CommentAnchor(start: 0, end: 1, blockHash: "h", quote: "q", prefix: "", suffix: ""),
                        status: .open, resolvedAt: nil)
                    return CommentThread(threadID: number, comments: [comment])
                }
                return .loaded(
                    CommentsSnapshot(docID: 1, layer: layer, threads: threads, headBody: "", isDetached: false))
            }
        }
        let model = note.model
        model.qaReplies = true
        await model.refresh()
        model.select(row: note.id)
        document = try await note.open()
        let view =
            switch entry {
            case .reply: AnyView(NoteCommentsPane(model: model, document: document))
            case .comment, .title:
                AnyView(NoteDocumentView(model: model, document: document).environment(model.preferences))
            }
        // The reply field is there as soon as its card is; the others come after a step.
        host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        if entry != .reply { await draw() }
        switch entry {
        case .reply:
            await model.refreshComments(note.id)
        case .comment:
            document.qaCommentQuote = "agrest"
            model.beginEditing(note.id)
        case .title:
            break
        }
        for _ in 0..<200 where field == nil {
            await draw()
            field =
                switch entry {
                case .title: fields(host).first { $0.stringValue == document.summary?.title }
                case .reply: fields(host).first
                // The editor's header has a title field of its own: the popover's is the empty one.
                case .comment: fields(host).first { $0.stringValue.isEmpty }
                }
        }
        #expect(field != nil)
    }

    func draw() async {
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(5))
        host.layoutSubtreeIfNeeded()
    }

    func type(_ text: String, into other: NSTextField? = nil) async {
        guard let field = other ?? field else { return }
        field.stringValue = text
        field.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: field))
        for _ in 0..<3 { await draw() }
    }

    /// The same field, with the same words, is still on the panel.
    func keeps(_ text: String) async -> Bool {
        for _ in 0..<3 { await draw() }
        return fields(host).contains { $0 === field && $0.stringValue == text }
    }

    /// The source takes its time, or does not answer; the read of the change ends as `kind` says.
    func change(_ kind: SlowSource) async throws {
        let source = note.rig.source
        let calls = source.contentCalls
        let gate = Gate()
        switch kind {
        case .silent: source.contentBehavior = .hangs
        case .fails: source.contentBehavior = .throwsError
        case .late, .changesTwice, .deleted:
            gate.hold()
            source.contentGate = gate
        }
        note.publishNew()
        if kind == .deleted { source.contents = [:] }
        let read = Task { await note.model.loadContent(note.id) }
        await source.waitForContentStarts(calls + 1)
        if kind != .fails {
            _ = await note.clock.waitForSleepers(1)
            note.clock.advance(by: .milliseconds(kind == .silent ? 5_000 : 400))
        }
        if kind == .changesTwice { note.publishNew("- agrest i gruszka", version: "n3") }
        source.contentGate = nil
        gate.release()
        await read.value
    }
}

@MainActor
@Suite("Notes: an unfinished entry holds its note", .serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct NotesUnfinishedEntryTests {
    @Test(
        "a reply, a new comment and a title being written stay while the source is slow, silent or failing",
        arguments: NoteEntry.allCases, SlowSource.allCases)
    func entryStays(entry: NoteEntry, kind: SlowSource) async throws {
        let screen = try await EntryScreen(entry)
        defer { screen.note.end() }
        await screen.type(EntryScreen.typed)
        try await screen.change(kind)
        if kind == .deleted {
            // The source answered that the note is not there: the note goes, the entry with it.
            #expect(await waitForObserved("the note to go") { screen.document.phase == .gone })
            #expect(await screen.keeps(EntryScreen.typed) == false)
        } else {
            #expect(await screen.keeps(EntryScreen.typed))
            #expect(screen.document.content != nil)
        }
    }

    @Test(
        "once the entry is cleared, a note that changed meanwhile is read again and waits as any other",
        arguments: [NoteEntry.reply, .title])
    func clearingLetsGo(entry: NoteEntry) async throws {
        let screen = try await EntryScreen(entry)
        defer { screen.note.end() }
        let before = entry == .title ? (screen.document.summary?.title ?? "") : ""
        await screen.type(EntryScreen.typed)
        try await screen.change(.silent)
        #expect(screen.document.content != nil)

        let calls = screen.note.rig.source.contentCalls
        await screen.type(before)
        await screen.note.rig.source.waitForContentStarts(calls + 1)
        _ = await screen.note.clock.waitForSleepers(1)
        screen.note.clock.advance(by: .milliseconds(150))
        #expect(await waitForObserved("the old text to go") { screen.document.content == nil })
    }
}

extension NotesUnfinishedEntryTests {
    /// The note's next read, which runs out of the usual time: the text goes.
    private func goes(_ screen: EntryScreen, after calls: Int) async {
        await screen.note.rig.source.waitForContentStarts(calls + 1)
        _ = await screen.note.clock.waitForSleepers(1)
        screen.note.clock.advance(by: .milliseconds(150))
        #expect(await waitForObserved("the old text to go") { screen.document.content == nil })
    }

    @Test("two replies begun: clearing one leaves the other its guard")
    func eachEntryCounts() async throws {
        let screen = try await EntryScreen(.reply, threads: 2)
        defer { screen.note.end() }
        for _ in 0..<50 where fields(screen.host).count < 2 { await screen.draw() }
        let both = fields(screen.host)
        try #require(both.count == 2)
        await screen.type(EntryScreen.typed, into: both[0])
        await screen.type("druga odpowiedz", into: both[1])
        await screen.type("", into: both[1])
        try await screen.change(.silent)
        #expect(screen.document.content != nil)
        #expect(both[0].stringValue == EntryScreen.typed)
    }

    @Test(
        "the view goes, its entry with it: the note is read again and waits as any other",
        arguments: NoteEntry.allCases)
    func goneViewLetsGo(entry: NoteEntry) async throws {
        let screen = try await EntryScreen(entry)
        defer { screen.note.end() }
        await screen.type(EntryScreen.typed)
        try await screen.change(.silent)
        #expect(screen.document.content != nil)
        let calls = screen.note.rig.source.contentCalls
        screen.host.rootView = AnyView(EmptyView())
        await screen.draw()
        await goes(screen, after: calls)
    }

    @Test("an entry begun while a read is on its way: the read is made again, with a held note's time")
    func entryBegunWhileReading() async throws {
        let screen = try await EntryScreen(.reply)
        defer { screen.note.end() }
        let source = screen.note.rig.source
        let calls = source.contentCalls
        let gate = Gate()
        gate.hold()
        source.contentGate = gate
        screen.note.publishNew()
        source.contents = [:]
        let read = Task { await screen.note.model.loadContent(screen.note.id) }
        await source.waitForContentStarts(calls + 1)
        await screen.type(EntryScreen.typed)
        _ = await screen.note.clock.waitForSleepers(1)
        screen.note.clock.advance(by: .milliseconds(150))
        // The second read finds the note gone.
        await source.waitForContentStarts(calls + 2)
        source.contentGate = nil
        gate.release()
        await read.value
        #expect(await waitForObserved("the note to go") { screen.document.phase == .gone })
    }
}
