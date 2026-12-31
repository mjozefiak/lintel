import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// What a card of the calendar of this Mac says about the guests' names in the description (LIN-124).
@MainActor
@Suite("Notes: guests' names in an event of this Mac", .timeLimit(.minutes(1)))
struct ActionsGuestNamesTests {
    private let guests = ActionFieldID(rawValue: "guests")
    private let long = String(repeating: "Wiśniewska-Kowalczyk ", count: 4) + "Aleksandra"
    private let ada = ActionPerson(name: "Ada", address: "ada@example.com")
    private let bo = ActionPerson(name: "Bo")
    private let onlyAddress = ActionPerson(name: "cy@example.com", address: "cy@example.com")

    private func card(
        _ people: [ActionPerson], written: [String], state: ActionState = .ready
    ) -> ActionCardPresentation {
        var item = ActionCards.event()
        item.connectorID = ConnectorID(rawValue: "calendar.mac")
        item.fields.append(
            ActionField(id: guests, label: .verbatim("Guests"), type: .people, value: .people(people)))
        item.state = state
        if !written.isEmpty {
            let names = written.joined(separator: ", ")
            item.guestsInDescription = ActionGuestsInDescription(
                line: ActionStrings.guestsLine(names, count: written.count), names: names,
                isEveryone: written.count == people.count)
        }
        var context = ActionCardContext(appName: "Calendar")
        context.hasCalendarAccount = false
        return ActionCardPresentation(item, context)
    }

    private func added(missingDraft: Bool = false) -> ActionState {
        .done(
            ActionReceiptSummary(
                line: "Added", completedAt: Date(timeIntervalSince1970: 0),
                draftButton: missingDraft ? "Open Draft" : nil))
    }

    @Test("the line on the card is the one that is written, and no name is cut")
    func theCardShowsTheWrittenLine() {
        let shown = card([ActionPerson(name: long), bo], written: [long, "Bo"])
        #expect(shown.guestsLine == "Guests: \(long), Bo")
        #expect(shown.guestsSpoken == shown.guestsLine)
    }

    @Test("before the click the sentence says the names go into the description, and repeats none")
    func theSentenceBeforeTheClick() {
        #expect(
            card([bo], written: ["Bo"]).viaText
                == "Goes to your default calendar, with the guests’ names in the description. No one gets an invitation."
        )
        #expect(
            card([ada, bo], written: ["Ada", "Bo"]).viaText
                == "The event goes to your default calendar, with the guests’ names in the description. The invitation opens as an email draft with an .ics file. Replies won’t update the event."
        )
    }

    @Test("with a guest who is not written, the sentence says who is")
    func somebodyOnlyAnAddress() {
        let invited = card([bo, onlyAddress], written: ["Bo"])
        #expect(
            invited.viaText
                == "The event goes to your default calendar. Names in the description: Bo. The invitation opens as an email draft with an .ics file. Replies won’t update the event."
        )
        let uninvited = card([bo, ActionPerson(name: "cy@example.com")], written: ["Bo"])
        #expect(
            uninvited.viaText
                == "Goes to your default calendar. Names in the description: Bo. No one gets an invitation.")
        // Nobody to write: the sentence says nothing of names.
        #expect(card([onlyAddress], written: []).viaText == ActionStrings.viaIcsNoAccount)
    }

    @Test("a finished card names them under its result, not beside the day, and says who was invited")
    func theFinishedCard() {
        let alone = card([bo], written: ["Bo"], state: added())
        #expect(alone.doneGuests?.names == "Names in the description: Bo.")
        #expect(alone.doneGuests?.invitation == "Lintel invited no one.")
        #expect(!alone.subline.contains("Bo") && !alone.spokenSubline.contains("Bo"))
        let drafted = card([ada, bo], written: ["Ada", "Bo"], state: added())
        #expect(drafted.doneGuests?.invitation == "Invitation draft opened: Ada. It goes out only when you send it.")
        #expect(card([ada], written: ["Ada"], state: added(missingDraft: true)).doneGuests?.invitation == nil)
        // An event made without the names keeps them where they were.
        let old = card([bo], written: [], state: added())
        #expect(old.doneGuests == nil && old.subline.contains("Bo"))
        // A card still to be approved says nothing of a result.
        let open = card([bo], written: ["Bo"])
        #expect(open.doneGuests == nil && open.subline(open: false).contains("Bo"))
    }

    @Test("the texts are the mock-up's, in both languages")
    func theTexts() throws {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                struct Localization: Decodable {
                    struct Unit: Decodable { var value: String }
                    var stringUnit: Unit?
                }
                var localizations: [String: Localization]?
            }
            var strings: [String: Entry]
        }
        var root = URL(filePath: #filePath).deletingLastPathComponent()
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        let expected: [String: (en: String, pl: String)] = [
            "actions.guests.many": ("Guests: %@", "Goście: %@"),
            "actions.via.calendar.named": (
                "Goes to your default calendar, with the guests’ names in the description. No one gets an invitation.",
                "Trafi do Twojego domyślnego kalendarza, z imionami gości w opisie. Nikt nie dostanie zaproszenia."
            ),
            "actions.via.icsNoAccount.named": (
                "The event goes to your default calendar, with the guests’ names in the description. The invitation opens as an email draft with an .ics file. Replies won’t update the event.",
                "Wydarzenie trafi do Twojego domyślnego kalendarza, z imionami gości w opisie. Zaproszenie otworzy się jako szkic maila z plikiem .ics. Odpowiedzi gości nie zaktualizują wydarzenia."
            ),
            "actions.done.namesInDescription": ("Names in the description: %@.", "Imiona w opisie: %@."),
            "actions.done.invitedNoOne": ("Lintel invited no one.", "Lintel nikogo nie zaprosił."),
            "actions.done.invitationDraft": (
                "Invitation draft opened: %@. It goes out only when you send it.",
                "Szkic zaproszenia otwarty: %@. Wyjdzie dopiero, gdy go wyślesz."
            ),
        ]
        for (key, text) in expected {
            let localizations = catalog.strings[key]?.localizations
            #expect(localizations?["en"]?.stringUnit?.value == text.en, "\(key)")
            #expect(localizations?["pl"]?.stringUnit?.value == text.pl, "\(key)")
        }
    }
}
