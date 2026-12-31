import AppKit
import Foundation
import LintelKit
import SwiftUI
import Testing

@testable import NotesPlugin

/// The blocks of `markdown` as a document of one layer by `author`, without an overlay, draws them.
@MainActor private func drawn(_ markdown: String, by author: NoteAuthor, layer: String = "notes") -> [NoteBlock.Kind] {
    let document = loaded(markdown, by: author, layer: layer)
    return document.blocks.map { document.drawnKind(of: $0) }
}

@MainActor private func loaded(
    _ markdown: String, by author: NoteAuthor, layer: String = "notes"
) -> NoteDocumentModel {
    let key = NoteKey(pluginID: "meetings", id: "m1")
    let document = NoteDocumentModel(id: .live(key))
    document.apply(
        NoteContent(
            summary: NoteSummary(id: key, kind: .meeting, startedAt: Date(timeIntervalSince1970: 100), state: .ready),
            layers: [NoteLayer(id: layer, author: author, markdown: markdown, version: "1")]))
    return document
}

private func bullet(_ text: String) -> NoteBlock.Kind { .list([.init(depth: 0, marker: .bullet, text: text)]) }

/// In text the user wrote, a single Enter is a new line in the preview (LIN-144).
@MainActor
@Suite("Note line breaks")
struct NoteLineBreakTests {
    @Test(
        "lines the user wrote stay lines",
        arguments: [
            ("alpha\nbeta", NoteBlock.Kind.paragraph("alpha\nbeta")),
            ("one\ntwo\nthree", .paragraph("one\ntwo\nthree")),
            ("trailing   \nspaces\t\nhere", .paragraph("trailing\nspaces\nhere")),
            ("windows\r\nline\r\nends", .paragraph("windows\nline\nends")),
            ("*important\n#tag", .paragraph("*important\n#tag")),
            ("#nospace\n2 * 3", .paragraph("#nospace\n2 * 3")),
            ("# Title\nunder it", .paragraph("# Title\nunder it")),
            ("> first\n> second", .quote("first\nsecond")),
            ("> first  \n> second ", .quote("first\nsecond")),
        ])
    func userLines(markdown: String, kind: NoteBlock.Kind) {
        #expect(drawn(markdown, by: .human) == [kind])
    }

    @Test("an empty line still parts paragraphs")
    func emptyLine() {
        #expect(drawn("alpha\n\nbeta", by: .human) == [.paragraph("alpha"), .paragraph("beta")])
    }

    @Test("a line above a list leaves the list as it is")
    func lineAndList() {
        #expect(
            drawn("To buy:\n- milk\n- bread", by: .human)
                == [.paragraph("To buy:"), bullet("milk"), bullet("bread")])
    }

    @Test(
        "two and three lines stay lines, in Polish and in English",
        arguments: [
            ("Zadzwonić do Oli\nwysłać ofertę", "Zadzwonić do Oli\nwysłać ofertę"),
            ("Żółta łódź\nstoi w porcie\ndo piątku", "Żółta łódź\nstoi w porcie\ndo piątku"),
            ("Call Ola\nsend the offer", "Call Ola\nsend the offer"),
            ("Call Ola  \nsend the offer  \nby Friday", "Call Ola\nsend the offer\nby Friday"),
            ("Zadzwonić  \nwysłać", "Zadzwonić\nwysłać"),
        ])
    func plAndEn(markdown: String, text: String) {
        #expect(drawn(markdown, by: .human) == [.paragraph(text)])
    }

    @Test(
        "a line under a list item is a line of its own in that item",
        arguments: [
            ("- mleko\ni jeszcze chleb", bullet("mleko\ni jeszcze chleb")),
            ("- milk\n  and more", bullet("milk\nand more")),
            ("- milk  \nthen bread  \nthen eggs", bullet("milk\nthen bread\nthen eggs")),
            ("- [ ] open\nstill open", .list([.init(depth: 0, marker: .task(done: false), text: "open\nstill open")])),
            ("3. third\n   goes on", .list([.init(depth: 0, marker: .number(3), text: "third\ngoes on")])),
        ])
    func lineAfterList(markdown: String, kind: NoteBlock.Kind) {
        #expect(drawn(markdown, by: .human) == [kind])
    }

    @Test("a model's list item with a second line reads as before")
    func modelListLine() {
        #expect(drawn("- milk\nand more", by: .agent) == [bullet("milk and more")])
        #expect(drawn("- milk  \nand more", by: .stt) == [bullet("milk   and more")])
    }

    @Test("a nested item under a line keeps its depth")
    func nestedUnderALine() {
        let lines: [NoteBlock.ListLine] = [
            .init(depth: 0, marker: .bullet, text: "a\nb"), .init(depth: 1, marker: .bullet, text: "c"),
        ]
        #expect(drawn("- a\nb\n  - c", by: .human) == [.list(lines)])
    }

    @Test("what is stored and copied keeps the text as typed")
    func textUnchanged() {
        let body = "Przed listą\n- mleko\npo liście  \nkoniec"
        let document = loaded(body, by: .human)
        _ = document.blocks.map { document.drawnKind(of: $0) }
        #expect(document.layers.map(\.markdown) == [body])
        #expect(document.markdown?.hasSuffix("\n\n\(body)\n") == true)
    }

    @Test("the view draws two lines of a list item for the user and one for a model")
    func listViewHeight() throws {
        let one = try height(loaded("- alpha beta", by: .human))
        #expect(try height(loaded("- alpha\nbeta", by: .human)) > one * 1.4)
        #expect(try height(loaded("- alpha\nbeta", by: .agent)) == one)
    }

    @Test(
        "list items of one line, tables, code and headings are drawn as before",
        arguments: [
            "- milk", "- [ ] open", "3. third", "| a | b |\n| - | - |\n| 1 | 2 |", "```\nfirst\nsecond\n```",
            "## Heading",
        ])
    func otherBlocks(markdown: String) {
        #expect(drawn(markdown, by: .human) == drawn(markdown, by: .agent))
        #expect(drawn(markdown, by: .human) == NoteBlocks.parse(loaded(markdown, by: .agent).layers[0]).map(\.kind))
    }

    @Test(
        "the text of a model, of speech to text and of an unknown author looks as before",
        arguments: [NoteAuthor.agent, .stt, NoteAuthor(rawValue: "somebody")])
    func otherAuthors(author: NoteAuthor) {
        #expect(drawn("alpha\nbeta", by: author) == [.paragraph("alpha beta")])
        #expect(drawn("> first\n> second", by: author) == [.quote("first second")])
        #expect(drawn("trailing   \nspaces", by: author) == [.paragraph("trailing spaces")])
    }

    @Test("the line break reaches the text on screen, and what VoiceOver reads")
    func inlineKeepsBreaks() {
        #expect(String(NoteInline.attributed("alpha\nbeta\n**bold**").characters) == "alpha\nbeta\nbold")
        #expect(String(NoteInline.attributed("*important\n#tag").characters) == "*important\n#tag")
    }

    /// The height of the block as the preview and the full window draw it.
    private func height(_ document: NoteDocumentModel) throws -> CGFloat {
        let block = try #require(document.blocks.first)
        let host = NSHostingView(rootView: NoteBlockBody(document: document, block: block).frame(width: 500))
        return host.fittingSize.height
    }

    @Test("the view draws two lines for the user and one for a model")
    func viewHeight() throws {
        let one = try height(loaded("alpha beta", by: .human))
        #expect(try height(loaded("alpha\nbeta", by: .human)) > one * 1.5)
        #expect(try height(loaded("alpha\nbeta", by: .agent)) == one)
        let quote = try height(loaded("> alpha beta", by: .human))
        #expect(try height(loaded("> alpha\n> beta", by: .human)) > quote * 1.5)
        #expect(try height(loaded("> alpha\n> beta", by: .agent)) == quote)
    }

    @Test("only the drawing of a block asks for kept lines")
    func onlyTheViewAsks() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        func users(of word: String) throws -> Set<String> {
            Set(
                try files.filter { try String(contentsOf: $0, encoding: .utf8).contains(word) }
                    .map(\.lastPathComponent))
        }
        #expect(try users(of: "drawnKind") == ["NoteDocumentModel.swift", "NoteBlockViews.swift"])
        #expect(try users(of: "keepsLineBreaks") == ["NoteBlock.swift", "NoteDocumentModel.swift"])
    }
}

/// The same through the real store: who wrote a block comes from the stored revisions.
@MainActor
@Suite("Note line breaks and stored authors", .finishesRigs, .timeLimit(.minutes(5)))
struct StoredNoteLineBreakTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func manual(_ body: String, in rig: DocRig) throws -> (NoteDocumentModel, NoteKey) {
        let key = try rig.store.createManualNote(body: body, now: now)
        let heads = try NoteOverlayContent.heads(for: .live(key), in: rig.store)
        let document = NoteDocumentModel(id: .live(key))
        document.apply(
            NoteOverlayContent.compose(item: .live(key), source: nil, heads: heads, summary: nil),
            attributions: NoteOverlayContent.attributions(heads: heads))
        return (document, key)
    }

    @Test("a note you wrote is drawn line by line, and nothing but the drawing changes")
    func manualNote() async throws {
        let rig = try DocRig()
        let body = "alpha\nbeta\n\n> gamma\n> delta"
        let (document, key) = try manual(body, in: rig)
        let destination = rig.harness.root.appending(path: "export", directoryHint: .isDirectory)

        #expect(
            document.blocks.map { document.drawnKind(of: $0) } == [.paragraph("alpha\nbeta"), .quote("gamma\ndelta")])
        // What is stored, copied, exported, searched and addressed by index is the text as typed.
        #expect(document.blocks.map(\.kind) == [.paragraph("alpha beta"), .quote("gamma delta")])
        #expect(document.blocks.map(\.source) == ["alpha\nbeta", "> gamma\n> delta"])
        #expect(document.markdown?.hasSuffix("\n\n\(body)\n") == true)
        #expect(document.layers.map(\.markdown) == [body])
        let stored = try rig.store.liveDocuments(key: key)
        let revisions = try rig.store.revisions(of: try #require(stored.first).id)
        #expect(revisions.map(\.body) == [body])
        #expect(try await StoreOverlayIndex(store: rig.store).search("beta").map(\.key) == [key])
        let outcome = try await NotesExporter(store: rig.store).export(to: destination)
        let names = try FileManager.default.contentsOfDirectory(atPath: outcome.folder.path)
        let file = try #require(names.first { $0.hasSuffix(".md") })
        #expect(try Data(contentsOf: outcome.folder.appending(path: file)) == Data(body.utf8))
    }

    @Test("in a model's notes only the block you changed, and its kept copy, is drawn line by line")
    func correctedBlock() async throws {
        let rig = try DocRig()
        let layer = rig.layer("alpha\nbeta\n\ngamma\ndelta")
        let seed = try rig.seededDocument(layer)
        let writer = rig.writer(.existing(docID: seed.id))
        writer.submit("alpha\nbeta\n\ngamma\ndelta, corrected")
        try await writer.flush(closingSession: true)

        let heads = try NoteOverlayContent.heads(for: .live(rig.meeting), in: rig.store)
        let attributions = NoteOverlayContent.attributions(heads: heads)
        let expected: [NoteBlock.Kind] = [.paragraph("alpha beta"), .paragraph("gamma\ndelta, corrected")]

        let live = NoteDocumentModel(id: .live(rig.meeting))
        live.apply(
            NoteOverlayContent.compose(
                item: .live(rig.meeting), source: rig.content(layers: [layer]), heads: heads, summary: nil),
            attributions: attributions)
        #expect(live.blocks.map { live.drawnKind(of: $0) } == expected)

        // The kept copy of a removed recording calls its layers the user's; the stored authors still decide.
        let item = NoteItemID.detached(rig.meeting, startedAtMs: 1)
        let kept = NoteDocumentModel(id: item)
        kept.apply(
            NoteOverlayContent.compose(item: item, source: nil, heads: heads, summary: nil),
            attributions: attributions)
        #expect(kept.layers.map(\.author) == [.human])
        #expect(kept.blocks.map { kept.drawnKind(of: $0) } == expected)
    }
}
