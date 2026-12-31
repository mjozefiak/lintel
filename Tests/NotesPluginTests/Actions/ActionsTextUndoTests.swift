#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

extension ActionsHiddenKeysTests {
    /// Edit > Undo in a card's texts (title, subject, body, description, notes, numbers). Each keeps its own history:
    /// one kept by the window outlives the text, and its Undo would call a view that is gone. Every case asks first
    /// that the window holds nothing, so a text that leaves its history there fails here and calls no dead view.
    @MainActor @Suite("Undo of the menu in a card's texts")
    struct TextUndo {
        private let mail = ActionCards.key("mail")
        private let subject = ActionFieldID(rawValue: "subject")

        private func type(_ words: String, in rig: HiddenRig) async {
            for character in words { await rig.press(String(character), code: 0) }
        }

        /// The cursor at the end of the card's text that reads `words`, with one more letter typed.
        private func typeInto(_ words: String, in rig: HiddenRig) async throws -> NSTextView {
            let text = try await rig.cardText(words)
            try await rig.focus(text)
            text.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
            await type("x", in: rig)
            try #require(text.string == words + "x")
            return text
        }

        private func form() -> ActionItem {
            var item = ActionCards.mail()
            item.fields += [
                ActionField(
                    id: ActionFieldID(rawValue: "body"), label: .verbatim("Body"), type: .longText,
                    value: .longText("Hello")),
                ActionField(
                    id: ActionFieldID(rawValue: "points"), label: .verbatim("Points"), type: .number,
                    value: .number(3)),
            ]
            return item
        }

        @Test("each text of a card has its own Undo, offered by the menu only while there is something of its own")
        func itsOwn() async throws {
            let rig = try await HiddenRig([form()], at: .tab, staysKey: true)
            defer { rig.close() }
            for words in ["Recap", "Hello", "3"] {
                let text = try await rig.cardText(words)
                try await rig.focus(text)
                #expect(!rig.menuOffersUndo, "nothing typed yet in \(words)")
                text.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
                await type("1", in: rig)
                try #require(!rig.windowCanUndo, "the window holds nothing of \(words)")
                #expect(rig.menuOffersUndo, "\(words)")

                await rig.undo()
                #expect(text.string == words)
                #expect(!rig.menuOffersUndo, "\(words)")
                await rig.redo()
                #expect(text.string == words + "1")
            }
            // In one text, Undo never reaches what was typed in another.
            let first = try await rig.cardText("Recap1")
            try await rig.focus(first)
            await rig.undo()
            #expect(first.string == "Recap")
            #expect(try await rig.cardText("Hello1").string == "Hello1")
        }

        /// The card's text that reads `words`, typed into and held by nothing here.
        private func leftBehind(_ words: String, in rig: HiddenRig) async throws -> () -> NSTextView? {
            weak var old = try await typeInto(words, in: rig)
            return { old }
        }

        @Test(
            "after another card or meeting the old text is freed, and Undo reaches nothing",
            arguments: HiddenPlace.allCases)
        func freed(place: HiddenPlace) async throws {
            var second = ActionCards.event(note: place == .tab ? ActionCards.note : ActionCards.other)
            second.fields[0].value = .text("Review")
            // In the tab another card of the meeting, in the inbox a card of another meeting.
            let rig = try await HiddenRig(
                place == .tab ? [ActionCards.mail(), second] : [ActionCards.mail()], at: place, staysKey: true,
                otherMeeting: place == .tab ? [] : [second])
            defer { rig.close() }
            func open(_ key: ActionKey) async {
                switch place {
                case .tab: rig.model.actions.toggle(key)
                case .inbox: rig.model.actions.pick(key)
                }
                await rig.drain()
            }

            var words = "Recap"
            for round in 1...20 {
                let old = try await leftBehind(words, in: rig)
                words += "x"
                await open(second.key)
                let gone = await pollUntil("round \(round): the old text freed") {
                    autoreleasepool { old() == nil }
                }
                try #require(gone)
                try #require(!rig.windowCanUndo, "round \(round): the window holds nothing")

                let title = try await rig.cardText("Review")
                try await rig.focus(title)
                #expect(!rig.menuOffersUndo, "round \(round)")
                await rig.undo()
                #expect(title.string == "Review", "round \(round)")
                await open(mail)
            }
            let edits = await rig.writes().filter { if case .edit(mail, subject, _) = $0 { true } else { false } }
            #expect(edits.last == .edit(mail, subject, .text(words)), "no Undo reached the first card")
            #expect(rig.value(of: "title", on: second.key) == .text("Review"))
        }

        @Test("a text that leaves the card takes its history with it")
        func leaving() async throws {
            let second = ActionCards.issue()
            let rig = try await HiddenRig([ActionCards.mail(), second], at: .tab, staysKey: true)
            defer { rig.close() }
            // Held here, as AppKit may hold a view for a while after it left the screen.
            let text = try await typeInto("Recap", in: rig)
            let history = try #require(text.undoManager)
            try #require(history !== text.window?.undoManager)
            try #require(history.canUndo)

            rig.model.actions.toggle(second.key)
            await rig.drain()
            let cleared = await pollUntil("the old text's history cleared") { !history.canUndo }
            #expect(cleared)
        }

        /// Undo brings the line break back, the field takes it out again, and the history ends with it: not while
        /// Foundation is still inside that Undo, which it answers with an exception.
        @Test("Undo that brings back a line break of the source's text leaves one line and no history")
        func undoOfALineBreak() async throws {
            var card = ActionCards.mail()
            card.fields[1].value = .text("Re\ncap")
            let rig = try await HiddenRig([card], at: .tab, staysKey: true)
            defer { rig.close() }
            let text = try await rig.cardText("Re\ncap")
            try await rig.focus(text)
            text.selectAll(nil)
            await rig.insert("New")
            try #require(text.string == "New")

            await rig.undo()
            #expect(text.string == "Re cap")
            #expect(rig.value(of: "subject", on: mail) == .text("Re cap"))
            #expect(text.undoManager?.canUndo == false)
            #expect(text.undoManager?.canRedo == false)
        }

        /// What puts text into a field that the user did not type there key by key.
        enum Outside: CaseIterable { case source, pastedLines }

        @Test("text that comes from outside ends the history of the text", arguments: Outside.allCases)
        func fromOutside(how: Outside) async throws {
            let rig = try await HiddenRig([ActionCards.mail()], at: .tab, staysKey: true)
            defer { rig.close() }
            let text = try await typeInto("Recap", in: rig)
            switch how {
            case .source:
                // A text with the cursor takes nothing from outside.
                try await rig.focus(try rig.searchField())
                rig.source.changeElsewhere(mail) { $0.fields[1].value = .text("No") }
                let read = await pollUntil("the card read again") {
                    rig.host.layoutSubtreeIfNeeded()
                    return text.string == "No"
                }
                try #require(read)
                try await rig.focus(text)
            case .pastedLines:
                await rig.insert("\n\n\n")
                try #require(!text.string.contains("\n"))
            }
            let shown = text.string
            try #require(text.undoManager?.canUndo == false, "nothing left to undo")
            #expect(!rig.menuOffersUndo)

            await rig.undo()
            #expect(text.string == shown)
        }

        @Test("as the card leaves its window, the window has nothing to undo and the card keeps what was typed")
        func asTheWindowCloses() async throws {
            let rig = try await HiddenRig([ActionCards.mail()], at: .tab, staysKey: true)
            defer { rig.close() }
            _ = try await typeInto("Recap", in: rig)
            rig.takeDownContent()
            await rig.drain()
            try #require(!rig.windowCanUndo)
            rig.sendUndoToWindow()
            #expect(rig.value(of: "subject", on: mail) == .text("Recapx"))
        }
    }
}
#endif
