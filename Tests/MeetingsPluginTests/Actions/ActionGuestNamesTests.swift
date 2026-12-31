import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The line with the guests' names in the description of an event of the calendar of this Mac (LIN-124).
@Suite struct ActionGuestNamesTests {
    private func written(
        _ people: [ActionPerson], kind: ActionKind = .event, connector: String = "calendar.mac"
    ) -> ActionGuestsInDescription? {
        ActionGuestNames.inDescription(
            kind: kind, connector: ConnectorID(rawValue: connector),
            fields: [
                ActionField(
                    id: ActionCardContent.guests, label: .verbatim("Guests"), type: .people, value: .people(people))
            ])
    }

    private func named(_ names: String...) -> [ActionPerson] { names.map { ActionPerson(name: $0) } }

    @Test func theLineNamesEverybodyAsTheCardDoes() {
        #expect(
            written(named("Kofi Mensah"))
                == ActionGuestsInDescription(line: "Guest: Kofi Mensah", names: "Kofi Mensah", isEveryone: true))
        let three = written(named("Kofi Mensah", "Anna Lis", "Marek Lis"))
        #expect(three?.line == "Guests: Kofi Mensah, Anna Lis and Marek Lis")
        #expect(three?.names == "Kofi Mensah, Anna Lis and Marek Lis" && three?.isEveryone == true)
    }

    @Test func twoPeopleOfOneNameAreBothThere() {
        #expect(written(named("Anna", "Anna"))?.line == "Guests: Anna and Anna")
    }

    /// A voice nobody has named yet, and the user's own label, say nothing to whoever reads the calendar.
    @Test(arguments: ["Mówca 2", "mówca 2", "Speaker 1", "Ja", "Me", "Rozmówca", "Uczestnik 3"])
    func aLabelThatNamesNobodyIsNotWritten(_ label: String) throws {
        #expect(written(named(label)) == nil)
        let both = try #require(written(named(label, "Anna Lis")))
        #expect(both.line == "Guest: Anna Lis" && !both.isEveryone)
    }

    @Test(arguments: ["Anna 600 700 800", "+48 600 700 800", "600-700-800", "Anna (22) 555 01 23"])
    func aPhoneNumberIsNotWritten(_ name: String) throws {
        #expect(written(named(name)) == nil)
        let both = try #require(written(named("Anna Lis", name)))
        #expect(both.line == "Guest: Anna Lis" && !both.isEveryone)
    }

    /// What only looks a little like a label, a number or an address is a name.
    @Test(arguments: ["Jan", "Janina Ja", "Maja", "Anna 2", "Ola z IT", "Beata", "Matt Atwood", "Jan Paweł 2"])
    func anOrdinaryNameIsWritten(_ name: String) {
        #expect(written(named(name))?.line == "Guest: \(name)")
    }

    @Test func aVeryLongNameIsNotCutAndALineBreakInItIsASpace() {
        let long = String(repeating: "Wiśniewska-Kowalczyk ", count: 6) + "Aleksandra"
        #expect(written(named(long))?.line == "Guest: \(long)")
        #expect(written(named("Anna\nLis", " Kofi\r\nMensah "))?.line == "Guests: Anna Lis and Kofi Mensah")
    }

    @Test func onlyNamesNeverAnAddress() throws {
        let kofi = ActionPerson(name: "Kofi Mensah", address: "kofi@example.com")
        #expect(
            written([kofi])
                == ActionGuestsInDescription(
                    line: "Guest: Kofi Mensah", names: "Kofi Mensah", isEveryone: true))
        for name in [
            "anna@example.com", "Anna <anna@example.com>", "Anna anna@example.com", "anna@localhost",
            "anna＠example.com", "anna małpa firma kropka pl", "anna at example dot com", "anna@example\n.com",
            "anna małpa firma",
            "anna at gmail",
            "https://example.com/anna", "", "  ",
        ] {
            #expect(written([ActionPerson(name: name, address: "anna@example.com")]) == nil, "\(name)")
            let both = try #require(written([kofi, ActionPerson(name: name)]), "\(name)")
            #expect(both.line == "Guest: Kofi Mensah" && !both.isEveryone, "\(name)")
        }
    }

    @Test func onlyAnEventOfThisMacsCalendarHasTheLine() {
        let people = named("Kofi Mensah")
        for connector in ["google", "jira", "linear", "mail.draft"] {
            #expect(written(people, connector: connector) == nil, "\(connector)")
        }
        #expect(written(people, kind: .mail) == nil)
        #expect(written([]) == nil)
        #expect(
            ActionGuestNames.inDescription(kind: .event, connector: ConnectorID(rawValue: "calendar.mac"), fields: [])
                == nil)
    }
}
