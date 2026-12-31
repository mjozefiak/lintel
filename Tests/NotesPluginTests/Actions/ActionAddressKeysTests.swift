#if DEBUG
import AppKit
import LintelKit
import Testing

@testable import NotesPlugin

extension ActionsHiddenKeysTests {
    /// The box by a person in the app's own card: the keys and hidden content. Inside that suite, which is
    /// serialized: both open windows that take the keyboard, and interleaved they take it from each other.
    @MainActor @Suite("The box by a person's address, in the card")
    struct AddressKeys {
        private let to = ActionFieldID(rawValue: "to")
        private let mail = ActionCards.key("mail")

        private func card(_ people: [ActionPerson]) -> ActionItem {
            var item = ActionCards.mail()
            item.fields[0].value = .people(people)
            return item
        }

        private func box(_ rig: HiddenRig) throws -> NSTextField {
            try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
        }

        @Test(
            "Return saves the address for the person by the box and takes the cursor to the next",
            arguments: HiddenPlace.allCases)
        func returnGoesOn(place: HiddenPlace) async throws {
            let anna = ActionPerson(name: "Anna")
            let marek = ActionPerson(name: "Marek")
            let rig = try await HiddenRig([card([anna, marek])], at: place, staysKey: true)
            defer { rig.close() }
            #expect(rig.boxes(ActionStrings.fieldEnterAddress).count == 1)
            // Somebody lacks an address: the box that adds one more person stands all the same.
            #expect(rig.boxes(ActionStrings.fieldAddRecipient).count == 1)
            #expect(rig.elements.flatMap(\.names).contains(ActionStrings.fieldAddressFor("Anna")))

            try await rig.focus(try box(rig))
            await rig.insert("a@example.com")
            await rig.press("\r", code: 36)
            let addressed = ActionPerson(name: "Anna", address: "a@example.com")
            #expect(rig.value(of: "to", on: mail) == .people([addressed, marek]))

            // Nothing was clicked: the next words go to Marek's box.
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            await rig.insert("m@example.com")
            await rig.press("\r", code: 36)
            #expect(
                rig.value(of: "to", on: mail)
                    == .people([addressed, ActionPerson(name: "Marek", address: "m@example.com")]))
            #expect(rig.boxes(ActionStrings.fieldEnterAddress).isEmpty)
            // Nobody is left: the cursor stays in the field, in the box that adds.
            try await rig.waitForCursor(in: ActionStrings.fieldAddRecipient)
        }

        private func press(_ name: String, in rig: HiddenRig) throws {
            try #require(rig.elements.first { $0.role == "AXButton" && $0.names.contains(name) }).press()
        }

        @Test("a click on somebody else takes the box there with the cursor, without what was typed")
        func clickOnAnother() async throws {
            let anna = ActionPerson(name: "Anna")
            let marek = ActionPerson(name: "Marek")
            let rig = try await HiddenRig([card([anna, marek])], at: .tab, staysKey: true)
            defer { rig.close() }
            try await rig.focus(try box(rig))
            await rig.insert("anna@")
            try press("Marek", in: rig)
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
            #expect(rig.boxes(ActionStrings.fieldEnterAddress).count == 1)
            let slot = ActionPersonSlot(index: 0, person: anna)
            #expect(rig.model.actions.content.contexts[mail]?.addressEntries[to] == [slot: "anna@"])

            // And back: what was typed for Anna is there again.
            try press("Anna", in: rig)
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress, holding: "anna@")
            #expect(rig.value(of: "to", on: mail) == .people([anna, marek]))
        }

        @Test("a click on a known address opens it with the cursor")
        func clickOnAnAddress() async throws {
            let kasia = ActionPerson(name: "Kasia", address: "kasia@example.com")
            let rig = try await HiddenRig([card([kasia])], at: .tab, staysKey: true)
            defer { rig.close() }
            try press("kasia@example.com", in: rig)
            try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress, holding: "kasia@example.com")
        }

        @Test("Escape in an opened address puts the old one back")
        func escape() async throws {
            let kasia = ActionPerson(name: "Kasia", address: "kasia@example.com")
            let rig = try await HiddenRig([card([kasia])], at: .tab, staysKey: true)
            defer { rig.close() }
            #expect(rig.boxes(ActionStrings.fieldEnterAddress).isEmpty)
            rig.model.actions.cardHandlers(mail).aimEntry(to, ActionPersonSlot(index: 0, person: kasia))
            let opened = try box(rig)
            #expect(opened.stringValue == "kasia@example.com")
            try await rig.focus(opened)
            (rig.responder as? NSTextView)?.selectAll(nil)
            await rig.insert("someone")
            #expect(rig.model.actions.content.contexts[mail]?.addressEntries[to] != nil)
            await rig.press("\u{1B}", code: 53)
            #expect(rig.model.actions.content.contexts[mail]?.addressEntries[to] == nil)
            #expect(rig.value(of: "to", on: mail) == .people([kasia]))
            #expect(rig.source.calls.isEmpty)
        }

        @Test("leaving the box saves what was typed")
        func leaving() async throws {
            let rig = try await HiddenRig([card([ActionPerson(name: "Anna")])], at: .tab, staysKey: true)
            defer { rig.close() }
            try await rig.focus(try box(rig))
            await rig.insert("a@example.com")
            try await rig.focus(try await rig.entryBox())
            #expect(
                rig.value(of: "to", on: mail) == .people([ActionPerson(name: "Anna", address: "a@example.com")]))
        }

        @Test("the box keeps the cursor and what is typed when a new width moves it to another line")
        func aNewWidth() async throws {
            let people = [
                ActionPerson(name: "Ola", address: "ola.sund@example.com"), ActionPerson(name: "Marek"),
                ActionPerson(name: "Kasia"),
            ]
            let rig = try await HiddenRig([card(people)], at: .tab, staysKey: true)
            defer { rig.close() }
            let typed = try box(rig)
            try await rig.focus(typed)
            await rig.insert("m@exam")

            /// Where the box stands from the start of its field, which "Add Recipient" never leaves on a new line.
            func place() throws -> CGPoint {
                let adds = try #require(rig.boxes(ActionStrings.fieldAddRecipient).first)
                let here = try box(rig).convert(NSPoint.zero, to: nil)
                let there = adds.convert(NSPoint.zero, to: nil)
                return CGPoint(x: here.x - there.x, y: here.y - there.y)
            }
            var places: Set<String> = []
            for width in [CGFloat(1_100), 760, 700, 640, 900, 1_100] {
                await rig.resize(width: width)
                places.insert("\(try place())")
                let now = try box(rig)
                #expect(now === typed, "at \(width) pt the box is another view")
                #expect(now.currentEditor() != nil, "at \(width) pt the cursor left the box")
                #expect(now.stringValue == "m@exam", "at \(width) pt")
            }
            #expect(places.count > 1, "no width moved the box: \(places)")

            await rig.insert("ple.com")
            #expect(typed.stringValue == "m@example.com", "the cursor is where it was")
        }

        /// Owner decision 88 A: such a mail stands ready with its file still to add.
        @Test("a mail with a promised file and no address shows the file to add and the empty address box")
        func promisedFile() async throws {
            var item = card([ActionPerson(name: "Anna")])
            item.questions = [ActionQuestion(kind: .missingFile, names: ["list.pdf"])]
            let rig = try await HiddenRig([item], at: .tab, staysKey: true)
            defer { rig.close() }
            #expect(try box(rig).stringValue.isEmpty)
            let read = rig.elements.flatMap(\.names)
            #expect(read.contains { $0.contains("list.pdf") })
            #expect(read.contains(ActionStrings.fieldAddressFor("Anna")))
        }

        @Test(
            "hidden content: nothing is typed or approved, and no name or address is read out",
            arguments: HiddenPlace.allCases)
        func hidden(place: HiddenPlace) async throws {
            let people = [ActionPerson(name: "Kasia", address: "kasia@example.com"), ActionPerson(name: "Marek")]
            let rig = try await HiddenRig([card(people)], at: place, staysKey: true)
            defer { rig.close() }
            try await rig.focus(try box(rig))
            await rig.hide(true)
            await rig.insert("m@example.com")
            await rig.press("\r", code: 36)
            await rig.commandReturn()
            #expect(await rig.writes().isEmpty)
            #expect(rig.value(of: "to", on: mail) == .people(people))
            let read = rig.elements.flatMap(\.names)
            for word in ["Kasia", "kasia@example.com", "Marek"] {
                #expect(!read.contains { $0.contains(word) }, "\(word)")
            }
        }
    }
}
#endif
