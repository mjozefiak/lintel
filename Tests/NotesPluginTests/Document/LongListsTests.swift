#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The grey number beside the heading of a long section (LIN-124) is drawn and nothing else: it is in no copy, file
/// or text of the note, and a screen reader says it with its heading. Over the gallery's note of a long meeting.
@MainActor
@Suite(.serialized)
struct LongListsTests {
    private static let id = NoteItemID.live(GalleryLongNoteSource.key)

    private static func headingText(_ block: NoteBlock) -> String? {
        guard case .heading(_, let text) = block.kind else { return nil }
        return text
    }

    @Test("the gallery's note has sections of 10, 11, 25 and 40 items, some tasks done", arguments: [false, true])
    func theNoteHasTheListsItClaims(polish: Bool) {
        let blocks = NoteBlocks.parse(
            NoteLayer(
                id: "notes", author: .agent, markdown: NotesLongListsGallery.markdown(polish: polish), version: "1"))
        // The items under each heading: every item is a block of its own.
        var items: [Int] = []
        var numbers: [Int?] = []
        var done = 0
        var open = 0
        for block in blocks {
            if case .heading = block.kind {
                numbers.append(NoteBlocks.longSectionCount(at: block.index, in: blocks))
                items.append(0)
            }
            guard case .list(let lines) = block.kind else { continue }
            items[items.count - 1] += lines.count
            done += lines.filter { $0.marker == .task(done: true) }.count
            open += lines.filter { $0.marker == .task(done: false) }.count
        }
        #expect(items.filter { $0 > 0 } == [10, 11, 25, 40, 2])
        // Summary, the two topics, decisions, next steps, open questions, participants.
        #expect(numbers == [nil, nil, 11, 25, 40, nil, nil])
        #expect(done == 10 && open == 30)
    }

    @Test("Copy, Copy Markdown and Save .md write the headings without the number", arguments: [false, true])
    func theNumberLeavesInNoCopyAndNoFile(polish: Bool) async throws {
        let pasteboard = RecordingPasteboard()
        let saver = ScriptedSaver()
        let model = NotesLongListsGallery.model(polish: polish, pasteboard: pasteboard, saver: saver)
        await model.refresh()
        model.select(row: Self.id)
        model.open(Self.id)
        await model.loadContent(Self.id)
        let document = try #require(model.currentDocument)

        model.copyMarkdown()
        await model.saveMarkdown()
        let copied = try #require(pasteboard.writes.last?.items.first?.representations.first?.data)
        let texts = [
            String(decoding: copied, as: UTF8.self), try #require(saver.saved.last?.text),
            // What the preview's Copy and the editor take.
            try #require(document.markdown),
        ]
        let words = NotesLongListsGallery.Words(polish: polish)
        let headings = [
            words.summary, words.pilots, words.release, words.decisions, words.nextSteps, words.questions,
            words.participants,
        ]
        for text in texts {
            let written = text.split(separator: "\n").filter { $0.hasPrefix("### ") }.map(String.init)
            #expect(written == headings.map { "### \($0)" })
        }
        // Drawing the number changed nothing in the note's own text.
        #expect(document.content?.layers.first?.markdown == NotesLongListsGallery.markdown(polish: polish))
        #expect(document.blocks.compactMap(Self.headingText) == headings)
    }

    /// What each element of `view` says, drawn in a window that is never shown and tall enough for every row.
    private static func read(_ view: some View) async throws -> [[String]] {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        let size = NSSize(width: 880, height: 4000)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        // Said again after the wait: the flag is the process's, and a suite that ran meanwhile may have taken it
        // back, which empties the tree.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow.map(\.names)
    }

    @Test("a screen reader says the number with its heading, and no number for ten items")
    func voiceOverSaysTheNumberWithItsHeading() async throws {
        let model = NotesLongListsGallery.model(polish: false)
        await model.refresh()
        model.select(row: Self.id)
        model.open(Self.id)
        await model.loadContent(Self.id)
        try #require(model.currentDocument?.phase == .loaded)

        let elements = try await Self.read(NotesSectionView(model: model))
        let words = NotesLongListsGallery.Words(polish: false)

        for (heading, number) in [(words.release, "11"), (words.decisions, "25"), (words.nextSteps, "40")] {
            #expect(
                elements.contains { names in names.contains { $0.contains(heading) && $0.contains(number) } },
                "no element says \(heading) with \(number)")
            #expect(!elements.contains { $0.contains(number) }, "\(number) is read on its own")
        }
        // Ten items: the heading is read as it is written.
        #expect(elements.contains { $0.contains(words.pilots) })
        #expect(!elements.contains { names in names.contains { $0.contains(words.pilots) && $0.contains("10") } })
    }

    @Test("the gallery's states draw different pictures, the same each time: each scroll arrived")
    func theScrolledStatesDiffer() async throws {
        let states = NotesLongListsGallery.scene.states
        #expect(states.count == 12)
        for textSize in [TextSize.medium, .extraLarge] {
            let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
            var pictures: [String: String] = [:]
            for state in states {
                let first = GalleryGoldens.sha256(
                    try GalleryRenderer.pngData(try await GalleryRenderer.render(state, variant)))
                let again = GalleryGoldens.sha256(
                    try GalleryRenderer.pngData(try await GalleryRenderer.render(state, variant)))
                #expect(first == again, "\(state.id) \(variant.name) draws differently the second time")
                pictures[state.id] = first
            }
            #expect(Set(pictures.values).count == pictures.count, "two states draw the same picture at \(textSize)")
        }
    }
}
#endif
