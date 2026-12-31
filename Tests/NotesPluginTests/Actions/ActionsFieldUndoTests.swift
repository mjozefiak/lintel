#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import NotesPlugin

/// How the user goes on from a box after Undo.
enum WayOn: CaseIterable { case leave, returnKey, commandReturn, button }

/// The two lists of people with a box by a person.
@MainActor
enum UndoList: CaseIterable {
    case mail, event

    var key: ActionKey { ActionCards.key(self == .mail ? "mail" : "event") }
    var field: String { self == .mail ? "to" : "guests" }

    func card(_ people: [ActionPerson]) -> ActionItem {
        guard self == .event else {
            var item = ActionCards.mail()
            item.fields[0].value = .people(people)
            return item
        }
        var item = ActionCards.event()
        item.fields.append(
            ActionField(
                id: ActionFieldID(rawValue: "guests"), label: .verbatim("Guests"), type: .people,
                value: .people(people)))
        return item
    }
}

extension ActionsHiddenKeysTests {
    /// Undo of the menu in the boxes of a card. Every case starts with another window having had the keyboard, as a
    /// test running beside takes it.
    @MainActor @Suite("Undo of the menu in a box of a card")
    struct BoxUndo {
        private let to = ActionFieldID(rawValue: "to")
        private let mail = ActionCards.key("mail")
        private let ada = ActionPerson(name: "Ada", address: "ada@example.com")
        private let anna = ActionPerson(name: "Anna")

        private func rig(_ people: [ActionPerson], at place: HiddenPlace = .tab) async throws -> HiddenRig {
            var item = ActionCards.mail()
            item.fields[0].value = .people(people)
            return try await HiddenRig([item], at: place, staysKey: true)
        }

        private func type(_ words: String, in rig: HiddenRig) async {
            for character in words { await rig.press(String(character), code: 0) }
        }

        /// Goes on from `box` the given way; what was asked of the mail app, past every countdown.
        private func goOn(_ way: WayOn, from box: NSTextField, in rig: HiddenRig) async throws
            -> [ScriptedActionSource.Call]
        {
            switch way {
            case .leave:
                try await rig.focus(try rig.searchField())
                try #require(box.currentEditor() == nil)
            case .returnKey: await rig.press("\r", code: 36)
            case .commandReturn: await rig.commandReturn()
            case .button:
                let item = try #require(rig.model.actions.content.items.first)
                let buttons = rig.model.actions.content.presentation(of: item).buttons
                let primary = try #require(buttons.first { $0.isPrimary && $0.isEnabled })
                try await rig.button(primary.title).press()
            }
            return await rig.writes()
        }

        private func edits(_ calls: [ScriptedActionSource.Call]) -> [ScriptedActionSource.Call] {
            calls.filter { if case .edit = $0 { true } else { false } }
        }

        @Test(
            "shown, Undo and Redo change the box that adds a person and the card together; hidden, neither of them",
            arguments: HiddenPlace.allCases, [false, true])
        func addingBox(place: HiddenPlace, hidden: Bool) async throws {
            let rig = try await rig([ada], at: place)
            defer { rig.close() }
            let box = try await rig.entryBox()
            try await rig.focus(box)
            let typed = "bo@example.co"
            await type(typed, in: rig)
            if hidden { await rig.hide(true) }

            try rig.anotherWindowTakesKey()
            await rig.undo()
            #expect(box.stringValue == (hidden ? typed : ""))
            #expect(rig.entry(of: "to", on: mail) == (hidden ? typed : nil))

            try rig.anotherWindowTakesKey()
            await rig.redo()
            #expect(box.stringValue == typed)
            #expect(rig.entry(of: "to", on: mail) == typed)

            await rig.hide(false)
            #expect(box.stringValue == typed)
            #expect(rig.entry(of: "to", on: mail) == typed)
            #expect(rig.value(of: "to", on: mail) == .people([ada]))
        }

        @Test(
            "an undone address joins no recipients, whichever way the user goes on",
            arguments: WayOn.allCases)
        func undoneInTheAddingBox(way: WayOn) async throws {
            let rig = try await rig([ada])
            defer { rig.close() }
            let box = try await rig.entryBox()
            try await rig.focus(box)
            await type("bo@example.co", in: rig)

            try rig.anotherWindowTakesKey()
            await rig.undo()
            let calls = try await goOn(way, from: box, in: rig)

            #expect(edits(calls) == [])
            #expect(rig.value(of: "to", on: mail) == .people([ada]))
            #expect(rig.entry(of: "to", on: mail) == nil)
            // Return and leaving send nothing; the two ways that send, send the card as it reads.
            #expect(calls.count == (way == .leave || way == .returnKey ? 0 : 1), "\(calls)")
        }

        @Test(
            "shown, Undo changes a person's address box and the card together; hidden, neither of them",
            arguments: HiddenPlace.allCases, [false, true])
        func addressBox(place: HiddenPlace, hidden: Bool) async throws {
            let rig = try await rig([anna], at: place)
            defer { rig.close() }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            let typed = "a@example.co"
            await type(typed, in: rig)
            if hidden { await rig.hide(true) }

            try rig.anotherWindowTakesKey()
            await rig.undo()
            let slot = ActionPersonSlot(index: 0, person: anna)
            let held = { rig.model.actions.content.contexts[mail]?.addressEntries[to] }
            #expect(box.stringValue == (hidden ? typed : ""))
            #expect(held() == (hidden ? [slot: typed] : nil))

            try rig.anotherWindowTakesKey()
            await rig.redo()
            await rig.hide(false)
            #expect(box.stringValue == typed)
            #expect(held() == [slot: typed])
            #expect(rig.value(of: "to", on: mail) == .people([anna]))
        }

        @Test(
            "after Return, Undo brings one person's address into nobody else's box, whichever way the user goes on",
            arguments: UndoList.allCases, WayOn.allCases)
        func afterReturn(list: UndoList, way: WayOn) async throws {
            let chris = ActionPerson(name: "Chris")
            let rig = try await HiddenRig([list.card([anna, chris])], at: .tab, staysKey: true)
            defer { rig.close() }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            await type("a@example.co", in: rig)
            await rig.press("\r", code: 36)
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            let saved = ActionValue.people([ActionPerson(name: "Anna", address: "a@example.co"), chris])
            try #require(rig.value(of: list.field, on: list.key) == saved)

            await rig.undo()
            #expect(box.stringValue == "", "Chris's box")
            let calls = try await goOn(way, from: box, in: rig)

            #expect(edits(calls).count == 1, "\(calls)")
            #expect(rig.value(of: list.field, on: list.key) == saved)
            // A card that was sent has no box left.
            let kept = rig.boxes(ActionStrings.fieldEnterAddress).map(\.stringValue).filter { !$0.isEmpty }
            #expect(kept == [], "Chris's box")
        }

        @Test("an undone address becomes nobody's, whichever way the user goes on", arguments: WayOn.allCases)
        func undoneInTheAddressBox(way: WayOn) async throws {
            let rig = try await rig([anna])
            defer { rig.close() }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            await type("a@example.co", in: rig)

            try rig.anotherWindowTakesKey()
            await rig.undo()
            let calls = try await goOn(way, from: box, in: rig)

            #expect(edits(calls) == [])
            #expect(rig.value(of: "to", on: mail) == .people([anna]))
            #expect(rig.model.actions.content.contexts[mail]?.addressEntries[to] == nil)
        }

        /// The box by a person, typed in and not saved; its text is no address yet.
        private func startAnAddress(in rig: HiddenRig) async throws -> NSTextField {
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            await type("a@", in: rig)
            return box
        }

        private func press(_ name: String, in rig: HiddenRig) async throws {
            try await rig.button(name).press()
            await rig.drain()
        }

        @Test("the person the box came to has their own typing undone and redone, and nothing before it")
        func theirOwnTyping() async throws {
            let chris = ActionPerson(name: "Chris")
            let rig = try await rig([anna, chris])
            defer { rig.close() }
            try await rig.focus(try #require(rig.boxes(ActionStrings.fieldEnterAddress).first))
            await type("a@example.co", in: rig)
            await rig.press("\r", code: 36)
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)

            await type("c@ex", in: rig)
            await rig.undo()
            #expect(box.stringValue == "")
            await rig.undo()
            #expect(box.stringValue == "")
            await rig.redo()
            #expect(box.stringValue == "c@ex")
            #expect(
                rig.model.actions.content.contexts[mail]?.addressEntries[to]
                    == [ActionPersonSlot(index: 1, person: chris): "c@ex"])
        }

        /// The ways the box leaves a person with nothing saved for them or with them gone.
        enum Leaving: CaseIterable { case clickOnTheNext, removal, readAgain }

        @Test("a box that goes to another person brings no Undo along", arguments: Leaving.allCases)
        func anotherPerson(how: Leaving) async throws {
            let chris = ActionPerson(name: "Chris")
            let rig = try await rig([anna, chris])
            defer { rig.close() }
            _ = try await startAnAddress(in: rig)
            switch how {
            case .clickOnTheNext: try await press("Chris", in: rig)
            case .removal: try await press(ActionStrings.fieldRemove("Anna"), in: rig)
            case .readAgain:
                rig.source.changeElsewhere(mail) { $0.fields[0].value = .people([chris]) }
                let read = await pollUntil("the card read again") {
                    rig.value(of: "to", on: mail) == .people([chris])
                }
                try #require(read)
                await rig.drain()
            }
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)

            await rig.undo()
            #expect(box.stringValue == "", "Chris's box")
            let held = rig.model.actions.content.contexts[mail]?.addressEntries[to] ?? [:]
            #expect(!held.keys.contains { $0.person == chris })
        }

        @Test("Add Recipient that has added somebody is not given them back by Undo")
        func afterAdding() async throws {
            let rig = try await rig([ada])
            defer { rig.close() }
            let box = try await rig.entryBox()
            try await rig.focus(box)
            await type("bo@example.co", in: rig)
            await rig.press("\r", code: 36)
            let added = ActionPerson(name: "bo@example.co", address: "bo@example.co")
            try #require(rig.value(of: "to", on: mail) == .people([ada, added]))

            await rig.undo()
            #expect(box.stringValue == "")
            #expect(rig.entry(of: "to", on: mail) == nil)
        }

        @Test("the card's longer texts keep their Undo when a list's people change")
        func theSubjectKeepsItsOwn() async throws {
            let rig = try await rig([anna])
            defer { rig.close() }
            let subject = try await rig.cardText("Recap")
            try await rig.focus(subject)
            subject.setSelectedRange(NSRange(location: 5, length: 0))
            await type("x", in: rig)
            // The cursor stays in the subject while the people of the card change.
            rig.source.changeElsewhere(mail) { $0.fields[0].value = .people([ada]) }
            let read = await pollUntil("the card read again") { rig.value(of: "to", on: mail) == .people([ada]) }
            try #require(read)
            await rig.drain()

            await rig.undo()
            #expect(subject.string == "Recap")
        }

        @Test("what was typed in a list's box is not undone into the search field")
        func intoTheSearchField() async throws {
            let rig = try await rig([ada])
            defer { rig.close() }
            try await rig.focus(try await rig.entryBox())
            // No address yet, so leaving the box adds nobody.
            await type("bo@", in: rig)
            let search = try rig.searchField()
            try await rig.focus(search)

            await rig.undo()
            #expect(search.stringValue == "")
            #expect(rig.value(of: "to", on: mail) == .people([ada]))
        }

        @Test("Undo on another card changes nothing of it", arguments: [false, true])
        func onAnotherCard(inText: Bool) async throws {
            let second = UndoList.event.card([])
            let rig = try await HiddenRig([ActionCards.mail(), second], at: .tab, staysKey: true)
            defer { rig.close() }
            if inText {
                let subject = try await rig.cardText("Recap")
                try await rig.focus(subject)
                subject.setSelectedRange(NSRange(location: 5, length: 0))
                await type("x", in: rig)
            } else {
                try await rig.focus(try await rig.entryBox())
                await type("bo@ex", in: rig)
            }
            rig.model.actions.toggle(second.key)
            await rig.drain()

            // A history left on the window would name a text that is gone: stop before Undo calls it.
            try #require(!rig.windowCanUndo)
            if inText {
                let title = try await rig.cardText("Review")
                try await rig.focus(title)
                await rig.undo()
                #expect(title.string == "Review")
            } else {
                let box = try await rig.entryBox()
                try await rig.focus(box)
                await rig.undo()
                #expect(box.stringValue == "")
                #expect(rig.entry(of: "guests", on: second.key) == nil)
            }
            #expect(rig.value(of: "title", on: second.key) == .text("Review"))
        }

        @Test(
            "Undo on a card of another meeting changes nothing of it",
            arguments: HiddenPlace.allCases, [false, true])
        func onAnotherMeeting(place: HiddenPlace, inText: Bool) async throws {
            var second = ActionCards.event(note: ActionCards.other)
            second.fields.append(
                ActionField(
                    id: ActionFieldID(rawValue: "guests"), label: .verbatim("Guests"), type: .people,
                    value: .people([])))
            let rig = try await HiddenRig(
                [ActionCards.mail()], at: place, staysKey: true, otherMeeting: [second])
            defer { rig.close() }
            if inText {
                let subject = try await rig.cardText("Recap")
                try await rig.focus(subject)
                subject.setSelectedRange(NSRange(location: 5, length: 0))
                await type("x", in: rig)
            } else {
                try await rig.focus(try await rig.entryBox())
                await type("bo@", in: rig)
            }
            switch place {
            case .inbox: rig.model.actions.pick(second.key)
            case .tab:
                rig.model.select(row: .live(ActionCards.other))
                await rig.model.loadPreview(.live(ActionCards.other))
                let read = await pollUntil("the other meeting's actions") {
                    rig.model.actions.loadedNote == ActionCards.other
                }
                try #require(read)
                rig.model.actions.selectTab(true)
                if rig.model.actions.openKey != second.key { rig.model.actions.toggle(second.key) }
            }
            await rig.drain()

            // A history left on the window would name a text that is gone: stop before Undo calls it.
            try #require(!rig.windowCanUndo)
            if inText {
                let title = try await rig.cardText("Review")
                try await rig.focus(title)
                await rig.undo()
                #expect(title.string == "Review")
            } else {
                let box = try await rig.entryBox()
                try await rig.focus(box)
                await rig.undo()
                #expect(box.stringValue == "")
                #expect(rig.entry(of: "guests", on: second.key) == nil)
            }
            #expect(rig.value(of: "title", on: second.key) == .text("Review"))
        }

        /// The two ways the box passes to the next person with a step left in the history.
        enum Passing: CaseIterable { case returnKey, clickOnTheNext }

        @Test(
            "Undo before the next turn of the run loop brings nobody the last one's text",
            arguments: Passing.allCases)
        func atOnce(how: Passing) async throws {
            let chris = ActionPerson(name: "Chris")
            let rig = try await rig([anna, chris])
            defer { rig.close() }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            switch how {
            case .returnKey:
                await type("a@example.co", in: rig)
                rig.send("\r", code: 36)
            case .clickOnTheNext:
                await type("a@", in: rig)
                try await rig.button("Chris").press()
            }
            rig.drawAtOnce()
            // The box is Chris's already, and the editor that Undo would reach serves it.
            try #require(box.stringValue == "")
            try #require(rig.boxes(ActionStrings.fieldEnterAddress).first === box)
            try #require(box.currentEditor() != nil && rig.responder === box.currentEditor())

            rig.undoAtOnce()
            rig.drawAtOnce()
            #expect(box.stringValue == "", "Chris's box")
            await rig.drain()
            #expect(box.stringValue == "", "Chris's box")
            let held = rig.model.actions.content.contexts[mail]?.addressEntries[to] ?? [:]
            #expect(!held.keys.contains { $0.person == chris })
        }

        @Test("the third person is given nothing of the two before them")
        func theThird() async throws {
            let chris = ActionPerson(name: "Chris")
            let dana = ActionPerson(name: "Dana")
            let rig = try await rig([anna, chris, dana])
            defer { rig.close() }
            try await rig.focus(try #require(rig.boxes(ActionStrings.fieldEnterAddress).first))
            for address in ["a@example.co", "c@example.co"] {
                await type(address, in: rig)
                await rig.press("\r", code: 36)
                try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)

            await rig.undo()
            #expect(box.stringValue == "", "Dana's box")
            await rig.press("\r", code: 36)
            #expect(
                rig.value(of: "to", on: mail)
                    == .people([
                        ActionPerson(name: "Anna", address: "a@example.co"),
                        ActionPerson(name: "Chris", address: "c@example.co"), dana,
                    ]))
        }

        @Test("after the last one's Return, Undo gives the box that adds nothing")
        func afterTheLast() async throws {
            let rig = try await rig([anna])
            defer { rig.close() }
            try await rig.focus(try #require(rig.boxes(ActionStrings.fieldEnterAddress).first))
            await type("a@example.co", in: rig)
            await rig.press("\r", code: 36)
            try await rig.waitForCursor(in: ActionStrings.fieldAddRecipient)

            await rig.undo()
            #expect(try await rig.entryBox().stringValue == "")
            #expect(rig.entry(of: "to", on: mail) == nil)
            #expect(rig.value(of: "to", on: mail) == .people([ActionPerson(name: "Anna", address: "a@example.co")]))
        }

        @Test("removing somebody keeps the Undo of what is being typed in the search field")
        func theSearchKeepsItsOwn() async throws {
            let rig = try await rig([anna, ada])
            defer { rig.close() }
            let search = try rig.searchField()
            try await rig.focus(search)
            await type("Plan", in: rig)
            try await press(ActionStrings.fieldRemove("Anna"), in: rig)
            try #require(rig.value(of: "to", on: mail) == .people([ada]))
            try #require(search.currentEditor() != nil, "the cursor stayed in the search")

            await rig.undo()
            #expect(search.stringValue == "")
        }

        @Test("a list scrolled under the search field keeps the Undo of the search too")
        func theSearchOverAScrolledList() async throws {
            var item = ActionCards.mail()
            item.fields[0].value = .people([anna, ada])
            let rig = try await HiddenRig(
                [item] + (1...8).map { ActionCards.issue("more-\($0)") }, at: .tab,
                size: NSSize(width: 310, height: 600), staysKey: true)
            defer { rig.close() }
            let search = try rig.searchField()
            try await rig.focus(search)
            await type("Plan", in: rig)
            try await rig.scroll(try await rig.entryBox(), levelWith: search)
            try await press(ActionStrings.fieldRemove("Anna"), in: rig)
            try #require(rig.value(of: "to", on: mail) == .people([ada]))
            try #require(search.currentEditor() != nil, "the cursor stayed in the search")

            await rig.undo()
            #expect(search.stringValue == "")
        }

        @Test("removing somebody from To keeps the Undo of what is being typed for Cc")
        func theOtherList() async throws {
            var item = ActionCards.mail()
            item.fields[0].value = .people([anna, ada])
            let cc = ActionFieldID(rawValue: "cc")
            item.fields.append(ActionField(id: cc, label: .verbatim("Cc"), type: .people, value: .people([])))
            let rig = try await HiddenRig([item], at: .tab, staysKey: true)
            defer { rig.close() }
            let boxes = rig.boxes(ActionStrings.fieldAddRecipient)
            try #require(boxes.count == 2)
            let copy = boxes[1]
            try await rig.focus(copy)
            await type("bo@", in: rig)
            try #require(rig.entry(of: "cc", on: mail) == "bo@")
            try await press(ActionStrings.fieldRemove("Anna"), in: rig)
            try #require(rig.value(of: "to", on: mail) == .people([ada]))
            try #require(copy.currentEditor() != nil, "the cursor stayed in Cc")

            await rig.undo()
            #expect(copy.stringValue == "")
        }

        @Test("a window that turns dark keeps the Undo of what is being typed")
        func drawnAgain() async throws {
            let rig = try await rig([anna])
            defer { rig.close() }
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try await rig.focus(box)
            await type("a@ex", in: rig)
            await rig.turnDark()

            await rig.undo()
            #expect(box.stringValue == "")
        }

        @Test("back on the first card, Undo brings nothing that was typed elsewhere")
        func backOnTheFirstCard() async throws {
            let second = UndoList.event.card([])
            let rig = try await HiddenRig([ActionCards.mail(), second], at: .tab, staysKey: true)
            defer { rig.close() }
            try await rig.focus(try await rig.entryBox())
            await type("bo@", in: rig)
            rig.model.actions.toggle(second.key)
            await rig.drain()
            try await rig.focus(try await rig.entryBox())
            await type("eve@", in: rig)
            rig.model.actions.toggle(mail)
            await rig.drain()
            let box = try await rig.entryBox()
            try await rig.focus(box)

            await rig.undo()
            #expect(box.stringValue == "bo@")
            #expect(rig.entry(of: "to", on: mail) == "bo@")
        }

        /// Where the cursor is when a click takes the box to somebody: in the box that adds to their list, or outside
        /// the list, from where it comes back a turn later.
        enum CursorAt: CaseIterable { case addingBox, searchField, subject }

        @Test(
            "a click on somebody brings nothing typed elsewhere into their box",
            arguments: CursorAt.allCases, ["bo@", "bo@example.co"])
        func clickedFromElsewhere(cursor: CursorAt, typed: String) async throws {
            let chris = ActionPerson(name: "Chris")
            let rig = try await rig([anna, chris])
            defer { rig.close() }
            try await rig.focus(try await rig.entryBox())
            await type(typed, in: rig)
            switch cursor {
            case .addingBox: break
            case .searchField:
                try await rig.focus(try rig.searchField())
                await type("Plan", in: rig)
            case .subject:
                let subject = try await rig.cardText("Recap")
                try await rig.focus(subject)
                await type("x", in: rig)
            }

            try await rig.button("Chris").press()
            rig.drawAtOnce()
            rig.undoAtOnce()
            rig.drawAtOnce()
            await rig.drain()
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
            try #require(rig.responder === box.currentEditor())
            #expect(box.stringValue == "", "Chris's box")
            await rig.undo()
            #expect(box.stringValue == "", "Chris's box")

            try await rig.focus(try rig.searchField())
            guard case .people(let people) = rig.value(of: "to", on: mail) else {
                Issue.record("the list of recipients")
                return
            }
            #expect(Array(people.prefix(2)) == [anna, chris])
            #expect(rig.model.actions.content.contexts[mail]?.addressEntries[to] == nil)
        }
    }
}
#endif
