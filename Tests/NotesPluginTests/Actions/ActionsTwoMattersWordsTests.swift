import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// Which words the question whether these are two things takes (`ActionQuestion.Kind.maybeTwoMatters`), from the
/// card's "To" and the names of the question. Every name is made up.
@MainActor
struct ActionsTwoMattersWordsTests {
    struct Layout: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var to: [String]
        var names: [String]
        /// It asks whether it goes to all of them, instead of saying that somebody may be missing.
        var asksAboutAll: Bool
    }

    nonisolated static let layouts: [Layout] = [
        Layout(testDescription: "both in To", to: ["Tomek", "Ola"], names: ["Tomek", "Ola"], asksAboutAll: true),
        Layout(testDescription: "other order", to: ["Ola", "Tomek"], names: ["tomek", "Ola"], asksAboutAll: true),
        Layout(
            testDescription: "one more in To", to: ["Tomek", "Ola", "Kuba"], names: ["Tomek", "Ola"],
            asksAboutAll: true),
        Layout(testDescription: "one outside", to: ["Tomek"], names: ["Tomek", "Ola"], asksAboutAll: false),
        Layout(testDescription: "nobody in To", to: [], names: ["Tomek", "Ola"], asksAboutAll: false),
        Layout(testDescription: "one name", to: ["Tomek"], names: ["Tomek"], asksAboutAll: false),
        Layout(testDescription: "no name", to: ["Tomek"], names: [], asksAboutAll: false),
    ]

    private func notice(
        _ kind: ActionKind, _ layout: Layout, isNamedInQuote: Bool = false, namesNobodyElse: Bool = true
    ) throws -> (notice: ActionNotice, card: ActionStrings.TwoMattersCard) {
        var item = ActionCards.mail()
        item.kind = kind
        item.fields[0].value = layout.to.isEmpty ? .empty : .people(layout.to.map { ActionPerson(name: $0) })
        var context = ActionCardContext(appName: "Gmail")
        context.mergedPeople = layout.names
        context.quoteNamesSomebodyElse = isNamedInQuote
        context.quoteNamesNobodyElse = namesNobodyElse
        let presentation = ActionCardPresentation(item, context)
        return (try #require(presentation.notices.first { $0.id == "matters" }), presentation.twoMattersCard)
    }

    @Test(
        "a mail and a message ask about all of them only when every name is in To",
        arguments: [ActionKind.mail, .message], layouts)
    func theWordsFollowTo(_ kind: ActionKind, _ layout: Layout) throws {
        let (notice, card) = try notice(kind, layout)
        let asIs = ActionStrings.twoMatters(card, layout.names)
        let title =
            kind == .mail ? "These may be two separate emails" : "These may be two separate messages"
        #expect(notice.title == title)
        if layout.asksAboutAll {
            let people = "People: \(layout.names.joined(separator: ", "))."
            #expect(notice.text == "\(people) Check that it should go to all of these people.")
        } else {
            #expect(notice.text == asIs.text)
        }
        // VoiceOver says what is seen.
        #expect(notice.spoken == "\(notice.title). \(notice.text ?? "")")
    }

    @Test(
        "where the quote may name somebody else, the card says somebody may be missing",
        arguments: [ActionKind.mail, .message], layouts)
    func withADoubtAboutTheQuoteTheOldWordsStay(_ kind: ActionKind, _ layout: Layout) throws {
        let (notice, card) = try notice(kind, layout, namesNobodyElse: false)
        #expect(notice.text == ActionStrings.twoMatters(card, layout.names).text)
    }

    @Test(
        "a quote that names somebody else changes the title of a mail and a message, not the text",
        arguments: [ActionKind.mail, .message])
    func theQuoteChangesTheTitle(_ kind: ActionKind) throws {
        let layout = Self.layouts[3]
        let (quoted, card) = try notice(kind, layout, isNamedInQuote: true)
        #expect(quoted.title == "The quote names someone else: check who this is for")
        #expect(quoted.text == ActionStrings.twoMatters(card, layout.names).text)
        // VoiceOver says what is seen.
        #expect(quoted.spoken == "\(quoted.title). \(quoted.text ?? "")")
    }

    @Test("with everybody in To the title stays", arguments: [ActionKind.mail, .message])
    func theTitleStaysWithEverybodyInTo(_ kind: ActionKind) throws {
        let layout = Self.layouts[0]
        let (quoted, _) = try notice(kind, layout, isNamedInQuote: true)
        #expect(quoted.title == (try notice(kind, layout)).notice.title)
    }

    @Test("an event and a task keep their words", arguments: [ActionKind.event, .task])
    func otherKindsKeepTheirWords(_ kind: ActionKind) throws {
        for layout in Self.layouts {
            for isNamed in [false, true] {
                let (notice, card) = try notice(kind, layout, isNamedInQuote: isNamed)
                let asIs = ActionStrings.twoMatters(card, layout.names)
                #expect(notice.title == asIs.title)
                #expect(notice.text == ActionStrings.twoMatters(card, layout.names).text)
            }
        }
    }

    @Test(
        "the approved words are in the catalog in both languages",
        arguments: [
            (
                "actions.matters.ask.all", "Check that it should go to all of these people.",
                "Sprawdź, czy ma iść do wszystkich tych osób."
            ),
            (
                "actions.matters.title.quoted", "The quote names someone else: check who this is for",
                "W cytacie jest ktoś jeszcze: sprawdź, do kogo to"
            ),
        ])
    func theCatalogHasTheWords(_ key: String, _ english: String, _ polish: String) throws {
        var root = URL(filePath: #filePath)
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try #require((catalog["strings"] as? [String: Any])?[key] as? [String: Any])
        let languages = try #require(entry["localizations"] as? [String: [String: [String: String]]])
        #expect(languages["en"]?["stringUnit"]?["value"] == english)
        #expect(languages["pl"]?["stringUnit"]?["value"] == polish)
    }
}
