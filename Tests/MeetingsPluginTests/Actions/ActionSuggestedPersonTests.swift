import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A person the writer named and the guard could not confirm stands in the field as an unconfirmed suggestion
/// (LIN-124): only one of the meeting's people or a name the quote says in a recognisable form, never one the
/// conversation excludes or that could be two people, and the card goes on asking. No name or sentence is real.
@Suite(.ownThread) struct ActionSuggestedPersonTests {
    private typealias Fixture = PipelineFixtures

    private static let guests = [
        ActionGuard.Guest(name: "Jerzy Wrona", address: "jerzy.wrona@example.com"),
        ActionGuard.Guest(name: "Piotr Sowa", address: "piotr.sowa@example.com"),
        ActionGuard.Guest(name: "Piotr Dudek", address: "piotr.dudek@example.com"),
        ActionGuard.Guest(name: "Julian Kot", address: "julian.kot@example.com"),
    ]
    private static let julia: Int64 = 4
    private static let speakers =
        Fixture.speakers + [.init(id: julia, label: "Julia", isSelf: false, channel: .system)]

    private func cards(
        _ lines: [String], _ actions: [[String: Any]], guests: [ActionGuard.Guest] = guests,
        withdrawals: [[String: Any]] = []
    ) throws -> [DetectedAction] {
        let document = Fixture.document(lines.map { (Fixture.marta, $0) }, speakers: Self.speakers)
        return try Fixture.pipeline(document, guests: guests)
            .detect([Fixture.answer(actions, withdrawals: withdrawals)]).actions
    }

    private func mail(_ quote: String, to: [String]) -> [String: Any] {
        Fixture.action("mail", "google", quote, title: "Oferta", ["to": to])
    }

    private func task(_ quote: String, assignee: String) -> [String: Any] {
        Fixture.action("task", "jira", quote, title: "Ankieta", ["assignee": assignee])
    }

    private func suggested(_ card: DetectedAction) -> [String] { card.content.flags.suggestedPeople ?? [] }

    private func expectAsks(_ card: DetectedAction, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(card.content.readiness == .needsYou, sourceLocation: sourceLocation)
        #expect(
            card.content.flags.personUnconfirmed || card.content.flags.ownerUnknown,
            sourceLocation: sourceLocation)
    }

    /// The speech recognition cut the name in two, wrote it in a case the rules do not read, or by ear.
    @Test(arguments: [
        ("Jutro wyślę ofertę do pana Bogu sławowi", "pan Bogusław"),
        ("Jutro napiszę do pana Przybyłego z ofertą", "pan Przybyły"),
        ("Jutro wyślę ofertę pani Barbaże", "Barbara"),
        ("I will email the offer to Mister Red fern tomorrow morning", "Mr Redfern"),
        ("Jutro piszę do ger trudy z ofertą", "Gertruda"),
    ])
    func aNameTheQuoteSaysIsSuggested(_ quote: String, _ name: String) throws {
        let card = try #require(try cards([quote], [mail(quote, to: [name])]).first)
        #expect(card.names("to") == [name])
        #expect(suggested(card) == [name])
        expectAsks(card)
        // Nobody can tell where such a person's mail goes.
        if case .people(let people)? = card.value("to") { #expect(people.allSatisfy { $0.address == nil }) }
    }

    /// A name from nowhere disappears, as before.
    @Test(arguments: [
        ("Jutro wyślę im ofertę", "Zenon"), ("I will send them the offer tomorrow morning", "Zachary"),
    ])
    func aNameNobodySaidIsNotSuggested(_ quote: String, _ name: String) throws {
        let card = try #require(try cards([quote], [mail(quote, to: [name])]).first)
        #expect(card.value("to") == .empty)
        #expect(suggested(card).isEmpty)
        expectAsks(card)
    }

    /// The conversation says it is not this person.
    @Test(arguments: [
        ("Jutro wyślę ofertę panu Markowi, nie Bogu sławowi", "Bogusław"),
        ("Jutro wyślę ofertę, ale nie do pana Bogu sława", "Bogusław"),
        ("I will send the offer to Anna tomorrow, not to Red fern", "Redfern"),
        ("I will send the offer tomorrow instead of Red fern", "Redfern"),
        ("Jutro wyślę ofertę, ale nie Wronie", "Jerzy Wrona"),
    ])
    func anExcludedPersonIsNotSuggested(_ quote: String, _ name: String) throws {
        let card = try #require(try cards([quote], [mail(quote, to: [name])]).first)
        #expect(suggested(card).isEmpty)
    }

    /// The act itself is refused for this person, in the promise's line or in another one.
    @Test(arguments: [
        ("Nie wyślę tego Bogu sławowi, wyślę ofertę komuś innemu", "", "Bogusław"),
        ("Jutro wyślę im ofertę", "Tylko nie wysyłaj jej panu Bogu sławowi", "Bogusław"),
        ("I will not send it to Red fern, I will send the offer to them", "", "Redfern"),
        ("I will send them the offer tomorrow", "Please don't email it to Red fern", "Redfern"),
    ])
    func aPersonTheActIsRefusedForIsNotSuggested(_ quote: String, _ other: String, _ name: String) throws {
        let lines = [quote, other].filter { !$0.isEmpty }
        let card = try #require(try cards(lines, [mail(quote, to: [name])]).first)
        #expect(suggested(card).isEmpty && card.value("to") == .empty)
        expectAsks(card)
    }

    /// A "no" to something else says nothing about the person.
    @Test func anotherNoKeepsTheSuggestion() throws {
        let quote = "Nie wiem kiedy, ale wyślę ofertę panu Bogu sławowi"
        let lines = [quote, "Nie widziałem jeszcze Bogu sława"]
        let card = try #require(try cards(lines, [mail(quote, to: ["Bogusław"])]).first)
        #expect(suggested(card) == ["Bogusław"])
    }

    /// Excluded in another line than the promise counts too.
    @Test func anExclusionOfAnotherLineCounts() throws {
        let quote = "Jutro wyślę ofertę panu Bogu sławowi"
        let card = try #require(
            try cards([quote, "Tylko nie Bogu sławowi, on odchodzi"], [mail(quote, to: ["Bogusław"])]).first)
        #expect(suggested(card).isEmpty)
    }

    /// Two people of one first name, or of alike names: neither is offered.
    @Test(arguments: ["Piotr", "Julian", "Juli"])
    func aNameThatCouldBeTwoPeopleIsNotSuggested(_ name: String) throws {
        let quote = "Jutro wyślę im ofertę"
        let card = try #require(try cards([quote], [mail(quote, to: [name])]).first)
        #expect(card.value("to") == .empty)
        #expect(suggested(card).isEmpty)
    }

    /// A guest the recognition cut in two elsewhere in the meeting: suggested, with the address only when it is that guest's whole name.
    @Test func aGuestIsSuggestedWithTheirAddressOnlyByTheWholeName() throws {
        let quote = "Jutro wyślę im ofertę"
        let lines = ["Je rzy Wro na czeka na wycenę", quote]
        let whole = try #require(try cards(lines, [mail(quote, to: ["Jerzy Wrona"])]).first)
        #expect(suggested(whole) == ["Jerzy Wrona"])
        #expect(
            whole.value("to") == .people([ActionPerson(name: "Jerzy Wrona", address: "jerzy.wrona@example.com")]))
        expectAsks(whole)
        let first = try #require(try cards(lines, [mail(quote, to: ["Jerzy"])]).first)
        #expect(first.value("to") == .people([ActionPerson(name: "Jerzy")]))
        #expect(suggested(first) == ["Jerzy"])
    }

    /// A guest who did not speak and whom nobody names comes from the writer alone, however hostile the words.
    @Test func aGuestNobodyNamesIsNotSuggested() throws {
        let quote = "Jutro wyślę im ofertę"
        let card = try #require(try cards([quote], [mail(quote, to: ["Jerzy Wrona"])]).first)
        #expect(card.value("to") == .empty && suggested(card).isEmpty)
        expectAsks(card)
    }

    /// A guest listed with two addresses has no one address of their own.
    @Test func twoAddressesAreNoAddress() throws {
        let quote = "Jutro wyślę im ofertę"
        let twice = [
            ActionGuard.Guest(name: "Jerzy Wrona", address: "jerzy@example.com"),
            ActionGuard.Guest(name: "Jerzy Wrona", address: "wrona@example.com"),
        ]
        let lines = ["Je rzy Wro na czeka na wycenę", quote]
        let card = try #require(try cards(lines, [mail(quote, to: ["Jerzy Wrona"])], guests: twice).first)
        #expect(card.value("to") == .people([ActionPerson(name: "Jerzy Wrona")]))
        #expect(suggested(card) == ["Jerzy Wrona"])
    }

    @Test func aGuestOfAnEventIsSuggestedBesideTheConfirmed() throws {
        let quote = "Umówię nas z Olą i panem Bogu sławem na piątek o dziesiątej"
        let event = Fixture.action(
            "event", "google", quote, title: "Przegląd",
            ["participants": ["Ola", "pan Bogusław"], "date": "2026-12-11", "date_phrase": "na piątek"])
        let card = try #require(try cards([quote], [event]).first)
        #expect(card.names("guests") == ["Ola", "pan Bogusław"])
        #expect(suggested(card) == ["pan Bogusław"])
        // The suggestion is not somebody left out as well.
        #expect(card.content.flags.leftOut == nil)
        expectAsks(card)
    }

    @Test func theUserIsNotSuggestedAsTheirOwnRecipient() throws {
        let quote = "Jutro wyślę im ofertę"
        let card = try #require(try cards([quote], [mail(quote, to: ["Marta Nowak"])]).first)
        #expect(suggested(card).isEmpty)
    }

    @Test(arguments: [
        ("Ankietą zajmie się Bogu sław", "Bogusław"),
        ("Mister Red fern will take care of the survey", "Redfern"),
    ])
    func aPersonOfATaskIsSuggested(_ quote: String, _ name: String) throws {
        let card = try #require(try cards([quote], [task(quote, assignee: name)]).first)
        #expect(card.names("assignee") == [name])
        #expect(suggested(card) == [name])
        #expect(card.content.flags.ownerUnknown)
        expectAsks(card)
    }

    /// A speaker's name the recognition cut in two: offered with that speaker.
    @Test func aSpeakerCutInTwoIsSuggestedForATask() throws {
        let quote = "Ankietą zajmie się Tom ek"
        let card = try #require(try cards([quote], [task(quote, assignee: "Tomek")]).first)
        #expect(suggested(card) == ["Tomek"])
        #expect(card.value("assignee") == .people([ActionPerson(name: "Tomek", speakerID: String(Fixture.tomek))]))
        expectAsks(card)
    }

    /// The words name somebody else, or say the speaker does it: the writer's person is not offered.
    @Test(arguments: [
        ("Ankietę zrobi Ola albo Bogu sław", "Bogusław"), ("Ja to zrobię, ankieta moja", "Tomek"),
        ("Ankietę zrobi Ola", "Tomek"),
    ])
    func aPersonTheWordsSpeakAgainstIsNotSuggested(_ quote: String, _ name: String) throws {
        let found = try cards([quote], [task(quote, assignee: name)])
        #expect(found.allSatisfy { !suggested($0).contains(name) })
    }

    @Test func aPromiseThatWasTakenBackSuggestsNobody() throws {
        let quote = "Jutro wyślę ofertę panu Bogu sławowi"
        let back = "Jednak nie wyślę tej oferty"
        let found = try cards(
            [quote, back], [mail(quote, to: ["pan Bogusław"])],
            withdrawals: [Fixture.withdrawal("mail", "Oferta", back)])
        #expect(found.allSatisfy { suggested($0).isEmpty })
        #expect(found.allSatisfy { !$0.names("to").contains("pan Bogusław") })
    }

    /// A card without a suggestion stores no key, so rows of an earlier build read as they did.
    @Test func noSuggestionIsNoKey() throws {
        let json = String(decoding: try JSONEncoder().encode(ActionFlags()), as: UTF8.self)
        #expect(!json.contains("suggestedPeople"))
        let old = try JSONDecoder().decode(ActionFlags.self, from: Data(#"{"personUnconfirmed":true}"#.utf8))
        #expect(old.suggestedPeople == nil && old.personUnconfirmed)
    }

    /// A card beside a reported withdrawal asks about the promise and offers the name too, unless the words that take
    /// something back say that name.
    @Test(arguments: [
        ("Oferty na regały jednak nie wysyłam", true), ("Do pana Bogu sława jednak nic nie wysyłam", false),
    ])
    func aNameAWithdrawalSaysIsNotSuggested(_ back: String, _ isSuggested: Bool) throws {
        let quote = "Jutro wyślę ofertę do pana Bogu sławowi"
        let card = try #require(
            try cards(
                [quote, back], [mail(quote, to: ["pan Bogusław"])],
                withdrawals: [Fixture.withdrawal("mail", "Oferta", back)]
            ).first)
        #expect(card.content.readiness == .needsYou && card.content.flags.withdrawalReported)
        #expect(suggested(card) == (isSuggested ? ["pan Bogusław"] : []))
    }

    /// A later mention that names nobody keeps the name offered by the earlier one.
    @Test func aLaterMentionWithoutANameKeepsTheSuggestion() throws {
        let quote = "Jutro wyślę ofertę panu Bogu sławowi"
        let later = "Tak, ofertę wyślę jutro"
        let found = try cards([quote, later], [mail(quote, to: ["Bogusław"]), mail(later, to: [])])
        #expect(found.count == 1)
        let card = try #require(found.first)
        #expect(card.names("to") == ["Bogusław"] && suggested(card) == ["Bogusław"])
        expectAsks(card)
    }

    /// Where a withdrawal took somebody off, no name is offered any more: it may be that one.
    @Test func aCardSomebodyWasTakenOffSuggestsNobody() throws {
        let quote = "Jutro wyślę ofertę Tomkowi, Oli i panu Bogu sławowi"
        let back = "Oli jednak nie wyślę oferty"
        let action = mail(quote, to: ["Tomek", "Ola", "Bogusław"])
        let before = try #require(try cards([quote], [action]).first)
        #expect(before.names("to") == ["Tomek", "Ola", "Bogusław"] && suggested(before) == ["Bogusław"])
        let found = try cards([quote, back], [action], withdrawals: [Fixture.withdrawal("mail", "Oferta", back)])
        #expect(found.count == 1)
        let card = try #require(found.first)
        #expect(card.names("to") == ["Tomek"] && suggested(card).isEmpty)
        #expect(card.content.readiness == .needsYou)
    }

    private func event(_ quote: String, _ participants: [String]) throws -> DetectedAction {
        try #require(
            try cards(
                [quote],
                [
                    Fixture.action(
                        "event", "google", quote, title: "Przegląd",
                        [
                            "date": "2026-12-11", "date_phrase": quote.contains("Friday") ? "Friday" : "w piątek",
                            "time": "14:30", "time_phrase": quote.contains("14:30") ? "14:30" : "o 14:30",
                            "participants": participants,
                        ])
                ]
            ).first)
    }

    /// "Wezmę go" with nobody on the card: it asks whom to invite.
    @Test(arguments: [
        "Wpisuję przegląd w piątek o 14:30 i wezmę go ze sobą",
        "Wpisuję przegląd w piątek o 14:30, pójdziemy tam ty i ja",
        "I will book the review on Friday at 14:30 with her",
        "I will book the review on Friday at 14:30 for both of us",
    ])
    func anEventThatInvitesByAPronounAsks(_ quote: String) throws {
        let card = try event(quote, [])
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.personUnconfirmed)
    }

    /// The pronoun of an earlier mention still asks when the later one says nothing of guests.
    @Test func aPronounOfAnEarlierMentionStillAsks() throws {
        func event(_ quote: String) -> [String: Any] {
            Fixture.action(
                "event", "google", quote, title: "Przegląd",
                ["date": "2026-12-11", "date_phrase": "w piątek", "time": "14:30", "time_phrase": "o 14:30"])
        }
        let quote = "Wpisuję przegląd w piątek o 14:30 i wezmę go ze sobą"
        let later = "Tak, przegląd wpisuję w piątek o 14:30"
        let alone = try #require(try cards([later], [event(later)]).first)
        #expect(alone.content.readiness == .ready && !alone.content.flags.personUnconfirmed)
        let found = try cards([quote, later], [event(quote), event(later)])
        #expect(found.count == 1)
        let card = try #require(found.first)
        #expect(card.content.readiness == .needsYou && card.content.flags.personUnconfirmed)
    }

    /// "Ty, ja i …" is two guests: one of them is not enough.
    @Test func youMeAndSomebodyIsTwoGuests() throws {
        let quote = "Wpisuję przegląd w piątek o 14:30, ty ja i Tomek, Ola też"
        #expect(try event(quote, ["Tomek"]).content.flags.personUnconfirmed)
        #expect(try !event(quote, ["Tomek", "Ola"]).content.flags.personUnconfirmed)
    }

    /// A named guest answers one pronoun, and words that invite nobody ask nothing.
    @Test(arguments: [
        ("Wpisuję przegląd w piątek o 14:30, Tomek, biorę cię", ["Tomek"]),
        ("Wpisuję sobie przegląd w piątek o 14:30", []),
        ("Wpisuję przegląd w piątek o 14:30, zajmie go to godzinę", []),
        ("I will book the review on Friday at 14:30 to go through them", []),
    ])
    func anEventWithNobodyElseMeantAsksNothingAboutGuests(_ quote: String, _ participants: [String]) throws {
        #expect(try !event(quote, participants).content.flags.personUnconfirmed)
    }
}
