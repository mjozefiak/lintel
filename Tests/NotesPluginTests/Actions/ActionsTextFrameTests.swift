#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

extension ActionsHiddenKeysTests {
    /// The words of a card's text are drawn inside its field. The text view once grew by itself as a line was added,
    /// before SwiftUI gave it its new frame, and in the app was left a line lower, over the next field.
    @MainActor @Suite("A card's text stays inside its field")
    struct TextFrame {
        enum Field: CaseIterable { case title, subject, body }

        /// Where the words are and where their field is, in the window, from the text's own layout.
        private struct Geometry {
            var lines = 0
            var words = NSRect.zero
            var field = NSRect.zero

            /// The first line starts at the top of the field and the last one ends inside it.
            var isInside: Bool { abs(words.maxY - field.maxY) < 1 && words.minY > field.minY - 1 }
        }

        private func geometry(of text: NSTextView) throws -> Geometry {
            let manager = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            // What SwiftUI gave its frame to: the view it puts the text view in.
            let field = try #require(text.superview)
            manager.ensureLayout(for: container)
            var geometry = Geometry()
            var glyph = 0
            while glyph < manager.numberOfGlyphs {
                var range = NSRange()
                manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
                glyph = NSMaxRange(range)
                geometry.lines += 1
            }
            let origin = text.textContainerOrigin
            let used = manager.usedRect(for: container).offsetBy(dx: origin.x, dy: origin.y)
            geometry.words = text.convert(used, to: nil)
            geometry.field = field.convert(field.bounds, to: nil)
            return geometry
        }

        /// Fails with what was done and where the words ended up.
        @discardableResult
        private func expectInside(
            _ text: NSTextView, _ what: String, sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> Geometry {
            let now = try geometry(of: text)
            try #require(
                now.isInside, "\(what): \(now.lines) lines, words \(now.words), field \(now.field)",
                sourceLocation: sourceLocation)
            return now
        }

        /// Does what changes the text. At once, before SwiftUI has had a turn, the view has neither moved nor grown
        /// by itself; after it, the words are inside the field. Returns the number of lines.
        @discardableResult
        private func step(
            _ text: NSTextView, _ what: String, in rig: HiddenRig, turns: Int = 30,
            sourceLocation: SourceLocation = #_sourceLocation, _ change: () -> Void
        ) async throws -> Int {
            change()
            let field = try #require(text.superview)
            try #require(
                text.frame == field.bounds, "\(what), at once: text \(text.frame), field \(field.bounds)",
                sourceLocation: sourceLocation)
            await rig.drain(turns: turns)
            return try expectInside(text, what, sourceLocation: sourceLocation).lines
        }

        private func type(_ character: String, into text: NSTextView) {
            text.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        private func card(_ field: Field) -> (item: ActionItem, words: String) {
            switch field {
            case .title: return (ActionCards.issue(), "Export")
            case .subject: return (ActionCards.mail(), "Recap")
            case .body:
                var item = ActionCards.mail()
                item.fields.append(
                    ActionField(
                        id: ActionFieldID(rawValue: "body"), label: .verbatim("Body"), type: .longText,
                        value: .longText("Hello")))
                return (item, "Hello")
            }
        }

        @Test("as it is typed, deleted, pasted, resized, set from outside, undone", arguments: Field.allCases)
        func stays(field: Field) async throws {
            let (item, words) = card(field)
            let id = ActionFieldID(rawValue: "\(field)")
            let rig = try await HiddenRig([item], at: .tab, staysKey: true)
            defer { rig.close() }
            let text = try await rig.cardText(words)
            try await rig.focus(text)
            text.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
            try expectInside(text, "as opened")

            // Letter by letter up to the fourth line.
            var reached: Set<Int> = []
            var typed = 0
            while try geometry(of: text).lines < 4 {
                try #require(typed < 600, "the fourth line is never reached")
                let next = typed % 6 == 5 ? " " : "w"
                typed += 1
                reached.insert(
                    try await step(text, "typed \(typed) letters", in: rig, turns: 3) { type(next, into: text) })
            }
            #expect(reached.isSuperset(of: [2, 3, 4]))

            // And back to one line.
            while try geometry(of: text).lines > 1 {
                typed -= 1
                try await step(text, "deleted down to \(typed) letters", in: rig, turns: 3) { text.deleteBackward(nil) }
            }

            let long = String(repeating: "a long pasted text ", count: 20)
            #expect(try await step(text, "pasted", in: rig) { type(long, into: text) } > 2)
            let pasted = text.string

            let width = try geometry(of: text).field.width
            await rig.resize(width: 900)
            try #require(try geometry(of: text).field.width < width, "the field narrowed")
            try expectInside(text, "narrower window")
            await rig.resize(width: 1_300)
            try expectInside(text, "wider window")
            await rig.resize(width: 1_100)
            try expectInside(text, "the window as before")

            try await step(text, "undone", in: rig) { rig.undoAtOnce() }
            try #require(text.string != pasted)
            await rig.redo()
            try #require(text.string == pasted)
            try expectInside(text, "redone")

            // Set from outside, which a text with the cursor does not take.
            try await rig.focus(try rig.searchField())
            try expectInside(text, "the cursor elsewhere")
            for outside in ["No", long + long, "Yes"] {
                rig.source.changeElsewhere(item.key) { item in
                    guard let index = item.fields.firstIndex(where: { $0.id == id }) else { return }
                    item.fields[index].value = field == .body ? .longText(outside) : .text(outside)
                }
                let read = await pollUntil("the card read again") {
                    rig.host.layoutSubtreeIfNeeded()
                    return text.string == outside
                }
                try #require(read)
                await rig.drain()
                try expectInside(text, "set from outside to \(outside.count) letters")
            }
        }

        /// The text view asks to be scrolled to the cursor while it is still as tall as before the new line.
        @Test("a new line typed at the bottom of the cards is scrolled into sight")
        func followsTheCursor() async throws {
            let (item, words) = card(.body)
            let rig = try await HiddenRig([item], at: .tab, size: NSSize(width: 1_100, height: 420), staysKey: true)
            defer { rig.close() }
            let text = try await rig.cardText(words)
            try await rig.focus(text)
            text.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
            let scroll = try #require(text.enclosingScrollView)
            let document = try #require(scroll.documentView)
            try #require(document.isFlipped)
            // The field's lower edge on the lower edge of what is seen.
            let bottom = text.convert(text.bounds, to: document).maxY
            scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom - scroll.contentView.bounds.height))
            scroll.reflectScrolledClipView(scroll.contentView)
            await rig.drain()
            try #require(abs(text.visibleRect.maxY - text.bounds.maxY) < 1, "the field ends where the view does")

            var typed = 0
            var lines = try geometry(of: text).lines
            while lines < 5 {
                try #require(typed < 600, "the fifth line is never reached")
                let next = typed % 6 == 5 ? " " : "w"
                typed += 1
                type(next, into: text)
                await rig.drain(turns: 3)
                let now = try geometry(of: text).lines
                if now > lines {
                    #expect(
                        text.visibleRect.maxY > text.bounds.maxY - 1,
                        "line \(now): seen \(text.visibleRect) of \(text.bounds)")
                }
                lines = now
            }
        }
    }
}
#endif
