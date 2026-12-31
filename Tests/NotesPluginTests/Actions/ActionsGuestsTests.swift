import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// Who is on an event's card is seen before the one click (LIN-57).
@MainActor
@Suite("Guests on an event card")
struct ActionsGuestsTests {
    nonisolated static let names = [
        "Ola", "Marek", "Jan", "Ala", "Ewa", "Iza", "Adam", "Bo", "Cy", "Dan", "Eli", "Fay", "Gus", "Hal", "Ida",
        "Jo", "Kai", "Lu", "Mia", "Ned", "Oz", "Pia", "Quin",
    ]

    private func people(_ count: Int, unnamed: Int = 0) -> [ActionPerson] {
        Self.names.prefix(count).map { ActionPerson(name: $0) }
            + Array(repeating: ActionPerson(name: ""), count: unnamed)
    }

    @Test(
        "one to 23 guests in Polish: the whole line names everybody, the collapsed card two and how many more",
        arguments: [
            (1, "Ola", "Ola"),
            (2, "Ola i Marek", "Ola i Marek"),
            (3, "Ola, Marek i Jan", "Ola, Marek i Jan"),
            (4, "Ola, Marek, Jan i Ala", "Ola, Marek i 2 inne osoby"),
            (5, "Ola, Marek, Jan, Ala i Ewa", "Ola, Marek i 3 inne osoby"),
            (6, "Ola, Marek, Jan, Ala, Ewa i Iza", "Ola, Marek i 4 inne osoby"),
            (
                23,
                "Ola, Marek, Jan, Ala, Ewa, Iza, Adam, Bo, Cy, Dan, Eli, Fay, Gus, Hal, Ida, Jo, Kai, Lu, Mia, Ned, "
                    + "Oz, Pia i Quin",
                "Ola, Marek i 21 innych osób"
            ),
        ])
    func polish(count: Int, all: String, short: String) throws {
        let guests = ActionGuests(people: people(count), words: try Catalog().words("pl"))
        #expect(guests.all() == all)
        #expect(guests.short == short)
    }

    @Test(
        "the same in English, with no comma before “and”",
        arguments: [
            (1, "Ola"), (2, "Ola and Marek"), (3, "Ola, Marek and Jan"), (4, "Ola, Marek and 2 others"),
            (5, "Ola, Marek and 3 others"), (6, "Ola, Marek and 4 others"), (23, "Ola, Marek and 21 others"),
        ])
    func english(count: Int, short: String) throws {
        let guests = ActionGuests(people: people(count), words: try Catalog().words("en"))
        #expect(guests.short == short)
        #expect(guests.all().components(separatedBy: ", ").count == max(1, count - 1))
    }

    @Test(
        "persons with no name and no address stand together at the end and are never left out of the number",
        arguments: [
            (0, 1, "osoba bez imienia", "osoba bez imienia"),
            (0, 2, "2 osoby bez imienia", "2 osoby bez imienia"),
            (0, 4, "4 osoby bez imienia", "4 osoby bez imienia"),
            (0, 5, "5 osób bez imienia", "5 osób bez imienia"),
            (0, 22, "22 osoby bez imienia", "22 osoby bez imienia"),
            (1, 1, "Ola i osoba bez imienia", "Ola i osoba bez imienia"),
            (1, 2, "Ola i 2 osoby bez imienia", "Ola i 2 osoby bez imienia"),
            (1, 3, "Ola i 3 osoby bez imienia", "Ola i 3 osoby bez imienia"),
            (1, 5, "Ola i 5 osób bez imienia", "Ola i 5 osób bez imienia"),
            (1, 22, "Ola i 22 osoby bez imienia", "Ola i 22 osoby bez imienia"),
            (2, 1, "Ola, Marek i osoba bez imienia", "Ola, Marek i osoba bez imienia"),
            (2, 2, "Ola, Marek i 2 osoby bez imienia", "Ola, Marek i 2 inne osoby"),
            (2, 5, "Ola, Marek i 5 osób bez imienia", "Ola, Marek i 5 innych osób"),
            (3, 22, "Ola, Marek, Jan i 22 osoby bez imienia", "Ola, Marek i 23 inne osoby"),
        ])
    func unnamed(named: Int, unnamed: Int, all: String, short: String) throws {
        let guests = ActionGuests(people: people(named, unnamed: unnamed), words: try Catalog().words("pl"))
        #expect(guests.all() == all)
        #expect(guests.short == short)
    }

    @Test("a guest with only an address is that address, and two of one name are both said")
    func addressOnly() throws {
        let words = try Catalog().words("en")
        let guests = ActionGuests(
            people: [
                ActionPerson(name: "", address: "ada@example.com"),
                ActionPerson(name: "  ", address: "bo@example.com"),
                ActionPerson(name: " \n", address: " "),
            ], words: words)
        #expect(guests.all() == "ada@example.com, bo@example.com and unnamed person")
        let same = ActionGuests(people: [ActionPerson(name: "Ola"), ActionPerson(name: "Ola")], words: words)
        #expect(same.all() == "Ola and Ola")
    }

    @Test("one very long name loses its middle; VoiceOver reads it whole")
    func longName() {
        let name = "Aleksandra " + String(repeating: "Konstantynowicz-", count: 6) + "Zielińska"
        let guests = ActionGuests(people: [ActionPerson(name: name), ActionPerson(name: "Jan")])
        let shown = guests.all()
        #expect(shown.hasPrefix("Aleksandra ") && shown.contains("…") && shown.contains("Zielińska"))
        #expect(shown.count < ActionGuests.longestName + 12)
        #expect(guests.all(shortened: false).contains(name))
    }

    private func event(_ guests: [ActionPerson]?) -> ActionItem {
        var item = ActionCards.event()
        if let guests {
            item.fields.append(
                ActionField(
                    id: ActionFieldID(rawValue: "guests"), label: .verbatim("Guests"), type: .people,
                    value: .people(guests)))
        }
        return item
    }

    private func card(_ item: ActionItem, account: Bool = false) -> ActionCardPresentation {
        var context = ActionCardContext(appName: "Calendar", account: nil)
        context.hasCalendarAccount = account
        return ActionCardPresentation(item, context)
    }

    private let ola = ActionPerson(name: "Ola", address: "ola@example.com")
    private let marek = ActionPerson(name: "Marek")
    private let jan = ActionPerson(name: "Jan")

    @Test("above the button: who, then where it goes and who gets no invitation, in every layout")
    func whereItGoes() throws {
        for account in [false, true] {
            let none = card(event([]), account: account)
            #expect(none.guestsLine == ActionStrings.noGuests)
            #expect(none.subline.hasSuffix(ActionStrings.noGuests))
            #expect(none.viaText == (account ? "Via" : ActionStrings.viaCalendarMac))

            for (guests, via, note) in [
                // Nobody has an address: no one is told, and "nobody else is invited" would read as no guests.
                ([marek, jan], ActionStrings.viaNoOneInvited, nil),
                ([ola], ActionStrings.viaIcsNoAccount, nil),
                ([ola, marek], ActionStrings.viaIcsNoAccount, ActionStrings.noInvitation("Marek")),
                (
                    [ola, ActionPerson(name: ""), ActionPerson(name: "")], ActionStrings.viaIcsNoAccount,
                    ActionStrings.noInvitation(ActionStrings.guestsUnnamed(2))
                ),
            ] {
                #expect(ActionGuests(people: [marek, jan]).listed == "Marek, Jan")
                let shown = card(event(guests), account: account)
                let line = try #require(shown.guestsLine)
                let names = ActionGuests(people: guests).all()
                #expect(line == ActionStrings.guestsLine(names, count: guests.count))
                #expect(shown.viaText == (account ? "Via" : via), "\(guests) \(account)")
                let field = try #require(shown.field("guests"))
                // With the names above the button, so not under the field as well.
                #expect(shown.addressNote(field) == nil, "\(guests) \(account)")
                #expect(shown.guestsNote == (account ? nil : note), "\(guests) \(account)")
            }
        }
    }

    @Test("who gets no invitation is drawn exactly once on a card that can still be approved, and a mail keeps its own")
    func saidOnce() {
        let sentence = ActionStrings.noInvitation("Marek")
        for state in [ActionState.ready, .needsYou, .failed(.notConnected)] {
            var item = event([ola, marek])
            item.state = state
            #expect(drawn(card(item)).filter { $0.contains(sentence) }.count == 1, "\(state)")
        }
        var other = event([ola, marek])
        other.fields[other.fields.count - 1] = ActionField(
            id: ActionFieldID(rawValue: "attendees"), label: .verbatim("Attendees"), type: .people,
            value: .people([ola, marek]))
        // No line of guests above the button: the sentence stays under the field.
        #expect(card(other).guestsLine == nil)
        #expect(card(other).addressNote(other.fields[other.fields.count - 1]) == sentence)

        var mail = ActionCards.mail()
        mail.fields[0].value = .people([ola, marek])
        #expect(card(mail).addressNote(mail.fields[0]) == ActionStrings.noAddress("Marek"))
        // Start says it in those words; the card has a box for the address, so under it only the draft is named.
        #expect(card(mail).fieldNote(mail.fields[0]) == ActionStrings.addressInDraft)
        #expect(drawn(card(mail)).filter { $0.contains(ActionStrings.addressInDraft) }.count == 1)
        #expect(!drawn(card(mail)).contains { $0.contains(ActionStrings.noAddress("Marek")) })
    }

    @Test("no chip of the guests field is empty: the address stands for the name, else the person is unnamed")
    func noEmptyChip() {
        let said = drawn(
            card(event([ActionPerson(name: ""), ActionPerson(name: " ", address: "bo@example.com")])))
        #expect(said.contains(ActionStrings.fieldRemove(ActionStrings.guestsUnnamed(1))))
        #expect(said.contains(ActionStrings.fieldAddressFor(ActionStrings.guestsUnnamed(1))))
        #expect(said.contains(ActionStrings.fieldRemove("bo@example.com")))
    }

    /// Everything VoiceOver reads of an open card's body. Said and read in one turn of the main actor: the flag is the
    /// process's, so no other suite can take it back in between.
    private func drawn(_ presentation: ActionCardPresentation) -> [String] {
        func assistive(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }
        assistive(true)
        defer { assistive(false) }
        let host = NSHostingView(rootView: ActionCardBody(presentation: presentation, handlers: ActionCardHandlers()))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 1_200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow.flatMap(\.names)
    }

    @Test("an event with no list of guests says nothing about guests")
    func noList() {
        let shown = card(event(nil))
        #expect(shown.guestsLine == nil)
        #expect(!shown.subline.contains(ActionStrings.noGuests))
    }

    @Test("the line above the button names all of 5 and all of 23; a mail names every recipient too")
    func everybody() throws {
        for count in [5, 23] {
            let line = try #require(card(event(people(count))).guestsLine)
            for name in Self.names.prefix(count) { #expect(line.contains(name), "\(count): \(name)") }
        }
        var mail = ActionCards.mail()
        mail.fields[0].value = .people(people(5))
        #expect(card(mail).subline.hasSuffix(": Ola, Marek, Jan, Ala and Ewa (5 without an address)"))
        #expect(card(mail).guestsLine == nil)
    }

    @Test("the open card's header leaves the names to the line under it; a card that left the user's hands keeps them")
    func openHeader() {
        var item = event(people(5))
        let ready = card(item)
        let names = ActionGuests(people: people(5)).short
        #expect(ready.subline(open: false).hasSuffix(names))
        #expect(!ready.subline(open: true).contains("Ola"))
        #expect(ready.subline.contains(ready.subline(open: true)), "the date stays")
        for state in [ActionState.holding(until: .distantFuture), .running, .dismissed] {
            item.state = state
            #expect(card(item).subline(open: true).hasSuffix(names), "\(state)")
        }
    }

    @Test("VoiceOver reads every name, none cut, also from the collapsed card")
    func voiceOver() {
        let long = "Aleksandra " + String(repeating: "Konstantynowicz-", count: 6) + "Zielińska"
        let shown = card(event(people(5) + [ActionPerson(name: long)]))
        for name in Self.names.prefix(5) + [long] {
            #expect(shown.accessibilityRow.contains(name), "\(name)")
            #expect(shown.spokenSubline.contains(name), "\(name)")
        }
        #expect(card(event([])).accessibilityRow.contains(ActionStrings.noGuests))
    }

    /// The line is drawn: a card with a long list of guests is taller by the rows they take, at any width.
    @Test("the guests wrap to as many rows as they need on the card")
    func theLineWraps() {
        func height(_ count: Int, width: CGFloat, _ size: TextSize) -> CGFloat {
            let shown = card(event(people(count)))
            return NSHostingView(
                rootView: ActionCardBody(presentation: shown, handlers: ActionCardHandlers())
                    .lintelTextSize(size)
                    .frame(width: width)
            ).fittingSize.height
        }
        for size in [TextSize.medium, .extraLarge] {
            // The people field above grows too, so the two cards are compared through the line alone.
            let line = NSHostingView(
                rootView: ActionGuestsLine(text: card(event(people(23))).guestsLine ?? "", spoken: "")
                    .lintelTextSize(size)
                    .frame(width: 300)
            ).fittingSize.height
            let one = NSHostingView(
                rootView: ActionGuestsLine(text: "Ola", spoken: "").lintelTextSize(size).frame(width: 300)
            ).fittingSize.height
            #expect(line >= one * 3, "\(size): \(line) against \(one)")
            #expect(height(23, width: 340, size) > height(1, width: 340, size) + one * 2, "\(size)")
        }
    }
}

/// The guest words of the catalog the app is built from: the tests run without a compiled one.
private struct Catalog {
    let strings: [String: Any]

    init() throws {
        var folder = URL(filePath: #filePath).deletingLastPathComponent()
        while folder.path != "/",
            !FileManager.default.fileExists(atPath: folder.appending(path: "Package.swift").path)
        {
            folder = folder.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: folder.appending(path: "Resources/Localizable.xcstrings"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        strings = try #require(root["strings"] as? [String: Any])
    }

    /// The value of a key, in the plural form of `count` (CLDR's rules for whole numbers).
    private func value(_ key: String, _ language: String, count: Int = 1) -> String {
        let entry = strings[key] as? [String: Any]
        let localization = (entry?["localizations"] as? [String: Any])?[language] as? [String: Any]
        var unit = localization?["stringUnit"] as? [String: String]
        if let forms = (localization?["variations"] as? [String: Any])?["plural"] as? [String: Any] {
            let few = (2...4).contains(count % 10) && !(12...14).contains(count % 100)
            let category = count == 1 ? "one" : language == "en" ? "other" : few ? "few" : "many"
            unit = (forms[category] as? [String: Any])?["stringUnit"] as? [String: String]
        }
        return unit?["value"] ?? "missing \(key) \(language)"
    }

    func words(_ language: String) -> ActionGuests.Words {
        let and = value("actions.guests.and", language)
        let others = { (count: Int) in
            value("actions.guests.others", language, count: count).replacingOccurrences(of: "%lld", with: "\(count)")
        }
        let unnamed = { (count: Int) in
            value("actions.guests.unnamed", language, count: count).replacingOccurrences(of: "%lld", with: "\(count)")
        }
        return ActionGuests.Words(
            and: { first, last in
                and.replacingOccurrences(of: "%1$@", with: first).replacingOccurrences(of: "%2$@", with: last)
            }, others: others, unnamed: unnamed)
    }
}
