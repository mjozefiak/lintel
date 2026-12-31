import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The card says where an event of the calendar of this Mac goes: the default calendar, which others may see.
@MainActor
@Suite("Actions: the default calendar", .timeLimit(.minutes(5)))
struct ActionsSharedCalendarTests {
    nonisolated static let sentence = "If this is a shared calendar, others will see this event too."

    private func line(_ item: ActionItem, _ context: ActionCardContext) -> String? {
        ActionCardPresentation(item, context).sharedCalendarLine
    }

    nonisolated static let guests: [[ActionPerson]] = [
        [],
        [ActionPerson(name: "Ola"), ActionPerson(name: "Marek")],
        [ActionPerson(name: "Ola", address: "ola@example.com"), ActionPerson(name: "Marek")],
    ]

    @Test("over the button of a ready card, with and without addresses, and of one that asks", arguments: guests)
    func beforeTheAdd(people: [ActionPerson]) {
        var item = ActionsFixtures.eventOnThisMac(people)
        #expect(line(item, ActionsFixtures.localEventContext()) == Self.sentence)
        item.state = .needsYou
        #expect(line(item, ActionsFixtures.localEventContext()) == Self.sentence)
    }

    @Test("also over a button that would add again")
    func beforeARetry() {
        for failure: ActionFailure in [.rejected, .offline, .unknownOutcome] {
            let item = ActionsFixtures.failed(ActionsFixtures.eventOnThisMac(), failure)
            #expect(line(item, ActionsFixtures.localEventContext()) == Self.sentence, "\(failure)")
        }
        var denied = ActionsFixtures.localEventContext()
        denied.accessDenied = true
        #expect(line(ActionsFixtures.failed(ActionsFixtures.eventOnThisMac(), .forbidden), denied) == Self.sentence)
    }

    @Test("not where nothing can be added any more, nor on an event of an account, nor on a mail")
    func elsewhere() {
        let done = ActionsFixtures.receipt("Added", "Dodano")
        for state: ActionState in [done, .dismissed, .running, .holding(until: ActionsFixtures.now)] {
            let item = ActionsFixtures.eventOnThisMac(state: state)
            #expect(line(item, ActionsFixtures.localEventContext()) == nil, "\(state)")
        }
        #expect(line(ActionsFixtures.eventGuests(), ActionsFixtures.eventContext()) == nil)
        #expect(line(ActionsFixtures.mail(), ActionsFixtures.mailContext()) == nil)
    }

    @Test("the card draws the line directly over its buttons")
    func theCardDrawsIt() throws {
        let source = try String(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "../../../Sources/NotesPlugin/UI/Actions/ActionCardView.swift"),
            encoding: .utf8)
        let line = try #require(source.range(of: "presentation.sharedCalendarLine"))
        let buttons = try #require(source.range(of: "ActionButtonsRow(", range: line.upperBound..<source.endIndex))
        #expect(!source[line.upperBound..<buttons.lowerBound].contains("if let"))
    }

    nonisolated static let words = [
        (
            "actions.via.calendar.shared", "If this is a shared calendar, others will see this event too.",
            "Jeśli ten kalendarz jest wspólny, inni też zobaczą to wydarzenie."
        ),
        (
            "actions.via.calendarMac", "Goes to your default calendar. No one else is invited.",
            "Trafi do Twojego domyślnego kalendarza. Nikt inny nie jest zapraszany."
        ),
        (
            "actions.via.calendar.noAddresses",
            "Goes to your default calendar, without a guest list. No one gets an invitation.",
            "Trafi do Twojego domyślnego kalendarza, bez listy gości. Nikt nie dostanie zaproszenia."
        ),
        (
            "actions.done.calendarMac", "Added to your default calendar", "Dodano do domyślnego kalendarza"
        ),
    ]

    @Test("the approved words, in both languages", arguments: words)
    func theCatalog(key: String, english: String, polish: String) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[key] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        for (language, expected) in [("en", english), ("pl", polish)] {
            let unit = (localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect(unit?["value"] as? String == expected, "\(key) \(language)")
        }
    }
}
