import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card whose quote can mean more than one person asks and names them all (decision 200). Every sentence is made up.
@Suite(.serialized)
struct ActionQuotedPeopleTests {
    private typealias Fixture = PipelineFixtures

    struct Row: Sendable, CustomTestStringConvertible {
        var sentence: String
        var type = "mail"
        /// Whom the writer put on this card.
        var written: [String]
        /// Everybody the card names; `nil` where the rule says nothing of it.
        var asks: [String]?
        var testDescription: String { "\(type): \(sentence)" }
    }

    static func found(
        _ row: Row, meeting: [String], user: String, other: (sentence: String, to: String)?
    ) throws -> [DetectedAction] {
        let speakers: [MeetingDocument.Speaker] =
            [.init(id: 1, label: user, isSelf: true, channel: .mic)]
            + meeting.enumerated().map {
                .init(id: Int64($0.offset + 2), label: $0.element, isSelf: false, channel: .system)
            }
        let lines = [row.sentence] + (other.map { [$0.sentence] } ?? [])
        let document = Fixture.document(lines.map { (Fixture.marta, $0) }, speakers: speakers)
        var more: [String: Any] = ["text": "Treść."]
        if row.type == "task" {
            more["assignee"] = row.written.first
        } else {
            more[row.type == "event" ? "participants" : "to"] = row.written
        }
        let target = row.type == "task" ? "jira" : row.type == "message" ? "slack" : "google"
        let quote = String(row.sentence.dropLast())
        var actions = [Fixture.action(row.type, target, quote, speaker: user, title: "Protokół", more)]
        if let other {
            actions.append(
                Fixture.action(
                    "mail", "google", String(other.sentence.dropLast()), speaker: user, title: "Faktura",
                    ["text": "Faktura.", "to": [other.to]]))
        }
        return try Fixture.pipeline(document, guests: ActionTwoListsTests.guests(meeting), selfName: user)
            .detect([Fixture.answer(actions)]).actions
    }

    static let polish: [Row] = [
        Row(sentence: "Prześlę Zenobii protokół z odbioru.", written: ["Zenobia"]),
        Row(
            sentence: "Prześlę Zenobii protokół, który spisał Wincenty.", written: ["Zenobia"],
            asks: ["Zenobia", "Wincenty"]),
        Row(
            sentence: "Dobrze, Wincenty, protokół prześlę Balbinie.", written: ["Balbina"],
            asks: ["Wincenty", "Balbina"]),
        Row(
            sentence: "Prześlę protokół Zenobii i Wincentemu.", written: ["Zenobia", "Wincenty"],
            asks: ["Zenobia", "Wincenty"]),
        Row(sentence: "Prześlę Zenobii protokół z ulicy Garncarskiej.", written: ["Zenobia"]),
        Row(sentence: "Zygfryd prześle Zenobii protokół.", written: ["Zenobia"]),
        Row(sentence: "Prześlę Zenobii protokół w piątek.", written: ["Zenobia"]),
        Row(sentence: "Prześlę Zenobii, czyli Zenobii Nowak, protokół.", written: ["Zenobia"]),
        Row(
            sentence: "Zaproszę Zenobię na odbiór, o który prosił Wincenty.", type: "event", written: ["Zenobia"],
            asks: ["Zenobia", "Wincenty"]),
        Row(
            sentence: "Napiszę do Zenobii w sprawie protokołu od Wincentego.", type: "message",
            written: ["Zenobia"], asks: ["Zenobia", "Wincenty"]),
        Row(
            sentence: "Przygotuję Zenobii protokół, o który prosił Wincenty.", type: "task", written: [],
            asks: ["Zenobia", "Wincenty"]),
    ]

    @Test(arguments: polish)
    func inPolish(row: Row) throws {
        let found = try Self.found(
            row, meeting: ["Zenobia", "Wincenty"], user: "Zygfryd",
            other: ("Balbinie wyślę fakturę.", "Balbina"))
        let card = try #require(found.first { $0.content.title == "Protokół" })
        #expect(card.content.flags.mergedPeople == row.asks, "\(card.content.fields.map(\.value))")
        if row.asks != nil { #expect(!ActionsEval.isReady(card)) }
    }

    static let english: [Row] = [
        Row(sentence: "I'll drop Barnaby a line on Friday.", written: ["Barnaby"]),
        Row(
            sentence: "I'll drop Barnaby a line about Clementine's sketches.", written: ["Barnaby"],
            asks: ["Barnaby", "Clementine"]),
        Row(
            sentence: "Sure, Frida, I'll get the sketches over to Barnaby.", written: ["Barnaby"],
            asks: ["Frida", "Barnaby"]),
        Row(sentence: "I'll drop Barnaby a line about the Oslo sketches.", written: ["Barnaby"]),
        Row(sentence: "Alex will get the sketches to Barnaby.", written: ["Barnaby"]),
    ]

    @Test(arguments: english)
    func inEnglish(row: Row) throws {
        let found = try Self.found(
            row, meeting: ["Frida", "Barnaby"], user: "Alex", other: ("I'll send Clementine the invoice.", "Clementine")
        )
        let card = try #require(found.first { $0.content.title == "Protokół" })
        #expect(card.content.flags.mergedPeople == row.asks, "\(card.content.fields.map(\.value))")
        if row.asks != nil { #expect(!ActionsEval.isReady(card)) }
    }

    /// The random meetings of `RandomMeetingsTests`, where Marta promises things to Tomek and Ola: a card whose quote
    /// names both asks, names both and is not ready.
    @Test func inRandomMeetingsAQuoteWithBothAlwaysAsks() throws {
        var random = RandomMeeting.Numbers(seed: 418)
        var both = 0
        var two = 0
        for index in 0..<1500 {
            let item = RandomMeeting(&random).item(index)
            let speakers = item.speakers.enumerated().map {
                MeetingDocument.Speaker(
                    id: Int64($0.offset + 1), label: $0.element, isSelf: $0.offset == 0,
                    channel: $0.offset == 0 ? .mic : .system)
            }
            let document = Fixture.document(item.lines.map { (Fixture.marta, $0) }, speakers: speakers)
            for card in try Fixture.pipeline(document).detect([item.answer]).actions {
                let onCard = card.content.fields.flatMap { field -> [String] in
                    guard case .people(let people) = field.value else { return [] }
                    return people.map(\.name)
                }
                if Set(onCard).subtracting(["Marta"]).count > 1 {
                    two += 1
                    #expect(!ActionsEval.isReady(card), "\(index): \(card.evidence.quote) \(onCard)")
                    let named = Set(card.content.flags.mergedPeople ?? [])
                    #expect(named.isSuperset(of: Set(onCard).subtracting(["Marta"])), "\(index): \(onCard) \(named)")
                }
                let words = ActionText.tokens(card.evidence.quote)
                let tomek = words.contains { $0 == "tomek" || $0.hasPrefix("tomk") }
                let ola = words.contains { ["ola", "oli", "ole", "olu"].contains($0) }
                guard tomek && ola else { continue }
                both += 1
                let named = Set(card.content.flags.mergedPeople ?? [])
                #expect(named.isSuperset(of: ["Tomek", "Ola"]), "\(index): \(card.evidence.quote) \(named)")
                #expect(!ActionsEval.isReady(card), "\(index): \(card.evidence.quote)")
            }
        }
        #expect(both > 100)
        #expect(two > 100)
    }

    /// The second answer may take a card's question about a withdrawal off; it still asks about its quote.
    @Test func aCardFreedByTheSecondAnswerStillAsksAboutTheTwoInItsQuote() throws {
        let sentence = "Prześlę Zenobii farbę, którą zamówił Wincenty."
        let lines = [sentence, "Wyślę Zenobii ofertę na regały.", "Oferty na regały jednak nie wysyłam."]
        let document = Fixture.document(
            lines.map { (Fixture.marta, $0) }, speakers: ActionTwoListsTests.speakers(["Zenobia", "Wincenty"]))
        let actions = [
            Fixture.action("mail", "google", String(sentence.dropLast()), title: "Farba", ["to": ["Zenobia"]])
        ]
        let withdrawal = Fixture.withdrawal(
            "mail", "Oferta na regały", "Oferty na regały jednak nie wysyłam"
        ).merging(["promise": ["Wyślę Zenobii ofertę na regały"]]) { $1 }
        let pipeline = Fixture.pipeline(document)
        let plain = try pipeline.detect([Fixture.answer(actions)])
        var outcome = try pipeline.detect([Fixture.answer(actions, withdrawals: [withdrawal])])
        #expect(outcome.actions.first?.content.flags.withdrawalReported == true)
        let second = try #require(outcome.second)
        outcome.takeOffQuestion(of: Set(second.cards.indices))
        let card = try #require(outcome.actions.first)
        #expect(!card.content.flags.withdrawalReported)
        #expect(card.content.flags.mergedPeople == ["Zenobia", "Wincenty"])
        #expect(card == plain.actions.first)
        #expect(!ActionsEval.isReady(card))
    }

    struct Reading: Sendable, CustomTestStringConvertible {
        var quote: String
        var meeting: [String] = ["Zenobia"]
        var written: [String] = []
        var found: [String]
        var isSeveral = false
        var testDescription: String { quote }
    }

    /// One condition of the rule each: who is nobody here, what is no name and what is one name.
    static let readings: [Reading] = [
        // The user, whatever the writer calls them.
        Reading(quote: "Zygfryd prześle Zenobii protokół", written: ["Zygfryd", "Zygfryd Lis"], found: ["Zenobia"]),
        Reading(quote: "Użytkownik prześle Zenobii protokół", written: ["użytkownik"], found: ["Zenobia"]),
        // A channel and a label are no person.
        Reading(quote: "Napiszę Zenobii na Sprzedaż", written: ["#sprzedaz"], found: ["Zenobia"]),
        Reading(quote: "Speaker prześle Zenobii protokół", meeting: ["Zenobia", "Speaker 2"], found: ["Zenobia"]),
        // A day of the week and a month are nobody, unless the word is a name exactly.
        Reading(quote: "Prześlę Zenobii protokół piątego marca", written: ["Marc"], found: ["Zenobia"]),
        Reading(
            quote: "Prześlę Zenobii protokół, o który prosił Maj", written: ["Maj"], found: ["Zenobia", "Maj"],
            isSeveral: true),
        // A man's first name ending in "-y" declines like an adjective.
        Reading(
            quote: "Prześlę Zenobii protokół od Wincentego", written: ["Wincenty"], found: ["Zenobia", "Wincenty"],
            isSeveral: true),
        // "Danieli" is never Daniel.
        Reading(
            quote: "Wyślę Danielowi protokół Danieli", meeting: ["Daniel", "Daniela"], found: ["Daniel", "Daniela"],
            isSeveral: true),
        // A first name and a surname side by side are one name; with a comma between they are two.
        Reading(
            quote: "Wyślę Tomkowi Lisowi protokół", meeting: ["Tomek Lis", "Tomek Nowak"], found: ["Tomek Lis"]),
        Reading(
            quote: "Wyślę to Tomkowi, Nowak spisał protokół", meeting: ["Tomek Lis", "Nowak"],
            found: ["Tomek Lis", "Nowak"], isSeveral: true),
        // Two forms of a name the writer gave are one person.
        Reading(quote: "Jasne Kubo, wyślę ofertę do Kuby", meeting: [], written: ["Kubo", "Kuba"], found: ["Kubo"]),
        // A surname said later settles which of the two the first name means.
        Reading(
            quote: "Wyślę Tomkowi protokół od Tomka Lisa", meeting: ["Tomek Lis", "Tomek Nowak"],
            found: ["Tomek Lis", "Tomek Nowak"]),
        // One word that two people answer to is one person, and both are named.
        Reading(quote: "Wyślę Oli protokół", meeting: ["Ola Lis", "Ola Nowak"], found: ["Ola Lis", "Ola Nowak"]),
    ]

    @Test(arguments: readings)
    func oneConditionEach(reading: Reading) {
        let quoted = ActionQuotedPeople(
            speakers: reading.meeting, guests: reading.meeting, written: reading.written, user: ["Zygfryd"],
            isEnglish: false)
        // Every guest of this meeting is also a voice, as most are.
        let read = quoted.read([reading.quote])
        #expect(read.names == reading.found)
        #expect(read.isSeveral == reading.isSeveral)
    }

    struct OnCard: Sendable, CustomTestStringConvertible {
        var type = "mail"
        var sentence: String
        var meeting: [String]
        var written: [String]
        var asks: [String]?
        var testDescription: String { "\(type) \(written): \(sentence)" }
    }

    /// Two or more people in the field ask, whatever the quote says.
    static let fields: [OnCard] = [
        // "Jerzemu" is a case the name rules do not know.
        OnCard(
            sentence: "Prześlę protokół Jerzemu.", meeting: ["Jerzy", "Zenobia"], written: ["Jerzy", "Zenobia"],
            asks: ["Jerzy", "Zenobia"]),
        OnCard(
            sentence: "I'll send Barnaby the sketches.", meeting: ["Frida", "Barnaby"], written: ["Barnaby", "Frida"],
            asks: ["Barnaby", "Frida"]),
        OnCard(
            type: "event", sentence: "Umówię odbiór w piątek.", meeting: ["Zenobia", "Wincenty", "Balbina"],
            written: ["Zenobia", "Wincenty", "Balbina"], asks: ["Zenobia", "Wincenty", "Balbina"]),
        OnCard(
            type: "message", sentence: "Napiszę w sprawie protokołu.", meeting: ["Zenobia", "Wincenty"],
            written: ["Zenobia", "Wincenty"], asks: ["Zenobia", "Wincenty"]),
        // One in the field and another one in the quote are two.
        OnCard(
            type: "task", sentence: "Przygotuję protokół, o który prosił Wincenty.",
            meeting: ["Zenobia", "Wincenty"], written: ["Zenobia"], asks: ["Wincenty", "Zenobia"]),
        // A word of the quote that could mean either of the two in the field does not make them one.
        OnCard(
            sentence: "Wyślę zdjęcia Oli.", meeting: ["Ola Lis", "Ola Nowak"], written: ["Ola Lis", "Ola Nowak"],
            asks: ["Ola Lis", "Ola Nowak"]),
        // The user and a channel are nobody, and two names of one person are one.
        OnCard(
            type: "message", sentence: "Napiszę o protokole.", meeting: ["Zenobia"], written: ["Zenobia", "#odbiory"]),
        OnCard(sentence: "Prześlę protokół.", meeting: ["Zenobia"], written: ["Zenobia", "Zygfryd"]),
        OnCard(sentence: "Prześlę protokół.", meeting: ["Zenobia Lis"], written: ["Zenobia", "Zenobia Lis"]),
        OnCard(sentence: "Prześlę Zenobii protokół.", meeting: ["Zenobia"], written: ["Zenobia"]),
    ]

    @Test(arguments: fields)
    func twoInTheField(row: OnCard) throws {
        let quoted = ActionQuotedPeople(
            speakers: row.meeting, guests: row.meeting, written: row.written, user: ["Zygfryd"],
            isEnglish: row.sentence.hasPrefix("I'"))
        let found = try Self.found(
            Row(sentence: row.sentence, type: row.type, written: []), meeting: row.meeting, user: "Zygfryd", other: nil)
        var content = try #require(found.first, "\(row)").content
        content.flags.mergedPeople = nil
        content.fields = [
            StoredActionField(
                id: ActionFieldID(rawValue: "to"), type: .people,
                value: .people(row.written.map { ActionPerson(name: $0) }))
        ]
        content.flags.ownerUnknown = false
        quoted.ask(about: [row.sentence], on: &content)
        #expect(content.flags.mergedPeople == row.asks)
    }

    /// The same through the pipeline, which keeps the field as it was.
    @Test func aMailForTwoAsksAndKeepsBoth() throws {
        let found = try Self.found(
            Row(sentence: "Prześlę protokół Zenobii i Jerzemu.", written: ["Zenobia", "Jerzy"]),
            meeting: ["Zenobia", "Jerzy"], user: "Zygfryd", other: nil)
        let card = try #require(found.first)
        #expect(Set(card.content.flags.mergedPeople ?? []) == ["Zenobia", "Jerzy"])
        #expect(Set(card.names("to")) == ["Zenobia", "Jerzy"])
        #expect(!ActionsEval.isReady(card))
    }

    /// Whom the card asks about here is not said to be left out too.
    @Test func nobodyIsListedAndLeftOut() throws {
        let row = Row(sentence: "Prześlę Zenobii protokół.", written: ["Zenobia"])
        let found = try Self.found(row, meeting: ["Zenobia", "Wincenty"], user: "Zygfryd", other: nil)
        var content = try #require(found.first).content
        content.flags.leftOut = ["Wincenty", "Balbina"]
        let quoted = ActionQuotedPeople(
            speakers: ["Zenobia", "Wincenty"], guests: [], written: [], user: ["Zygfryd"], isEnglish: false)
        quoted.ask(about: ["Prześlę Zenobii protokół, który spisał Wincenty"], on: &content)
        #expect(content.flags.mergedPeople == ["Zenobia", "Wincenty"])
        #expect(content.flags.leftOut == ["Balbina"])
    }

    /// One person in the quote changes nothing on a ready card, and adds nothing to one that asks and shows them.
    @Test func onePersonAddsNothingWhereTheyAreShownOrNothingIsAsked() throws {
        let quote = "Napiszę na kanale raporty, że o raport prosił Wincenty"
        let document = Fixture.document(
            [(Fixture.marta, quote + ".")], speakers: ActionTwoListsTests.speakers(["Zenobia", "Wincenty"]))
        let ready = try #require(
            Fixture.pipeline(document).detect([
                Fixture.answer([
                    Fixture.action(
                        "message", "slack", quote, title: "Raport", ["text": "Raport.", "to": ["#raporty"]])
                ])
            ]).actions.first)
        #expect(ready.content.flags.mergedPeople == nil)
        #expect(ActionsEval.isReady(ready))
        // The person stands in the field of a card that asks for the day; the unknown owner is picked from everybody.
        for row in [
            Row(sentence: "Zaproszę Zenobię na odbiór.", type: "event", written: ["Zenobia"]),
            Row(sentence: "Przygotuję Zenobii protokół.", type: "task", written: []),
        ] {
            let found = try Self.found(row, meeting: ["Zenobia", "Wincenty"], user: "Zygfryd", other: nil)
            let card = try #require(found.first)
            #expect(!ActionsEval.isReady(card), "\(row)")
            #expect(card.content.flags.mergedPeople == nil, "\(row)")
        }
    }

    /// Whom only a withdrawal names is a person the writer named.
    @Test func aPersonNamedByAWithdrawalAloneCounts() throws {
        let sentence = "Prześlę Zenobii protokół od Balbiny."
        let lines = [sentence, "Oferty na regały jednak nie wysyłam."]
        let document = Fixture.document(
            lines.map { (Fixture.marta, $0) }, speakers: ActionTwoListsTests.speakers(["Zenobia"]))
        let actions = [
            Fixture.action("mail", "google", String(sentence.dropLast()), title: "Protokół", ["to": ["Zenobia"]])
        ]
        let withdrawal = Fixture.withdrawal(
            "mail", "Oferta na regały", "Oferty na regały jednak nie wysyłam"
        ).merging(["to": ["Balbina"]]) { $1 }
        let found = try Fixture.pipeline(document)
            .detect([Fixture.answer(actions, withdrawals: [withdrawal])]).actions
        #expect(found.first?.content.flags.mergedPeople == ["Zenobia", "Balbina"])
    }

    /// The words a card shows as what took its promise back are a quote of the card too.
    @Test func whoStandsInTheWordsThatTookItBackCounts() throws {
        let sentence = "Prześlę Zenobii farbę."
        let lines = [sentence, "Farby dla Wincentego jednak nie wysyłam."]
        let document = Fixture.document(
            lines.map { (Fixture.marta, $0) }, speakers: ActionTwoListsTests.speakers(["Zenobia", "Wincenty"]))
        let actions = [
            Fixture.action("mail", "google", String(sentence.dropLast()), title: "Farba", ["to": ["Zenobia"]])
        ]
        let withdrawal = Fixture.withdrawal("mail", "Farba", "Farby dla Wincentego jednak nie wysyłam")
        let found = try Fixture.pipeline(document)
            .detect([Fixture.answer(actions, withdrawals: [withdrawal])]).actions
        let card = try #require(found.first)
        #expect(card.content.flags.said != nil)
        #expect(card.content.flags.mergedPeople == ["Zenobia", "Wincenty"])
    }

    /// Two proposals that became one card: the quote the card does not show still counts.
    @Test(arguments: [true, false])
    func whoStandsInEitherQuoteOfAJoinedCardCounts(longerFirst: Bool) throws {
        let said = [
            ActionTwoListsTests.Said(
                text: "Wyślę Zenobii ofertę, którą przygotował Wincenty.", people: ["Zenobia"], body: "Oferta."),
            ActionTwoListsTests.Said(text: "Wyślę Zenobii ofertę.", people: ["Zenobia"], body: "Oferta."),
        ]
        let found = try ActionTwoListsTests.actions(
            "mail", longerFirst ? said : said.reversed(), people: ["Zenobia", "Wincenty"])
        #expect(found.count == 1)
        #expect(found.first?.content.flags.mergedPeople == ["Zenobia", "Wincenty"])
    }

    /// Two voices of one first name are two people, and both are listed.
    @Test func twoPeopleOfOneFirstNameAreBothListed() throws {
        let quoted = ActionQuotedPeople(
            speakers: ["Tomek", "Tomek Lis", "Ola"], guests: [], written: [], user: [], isEnglish: false)
        let found = try Self.found(
            Row(sentence: "Prześlę Zenobii protokół.", written: ["Zenobia"]), meeting: ["Zenobia"], user: "Zygfryd",
            other: nil)
        var content = try #require(found.first).content
        quoted.ask(about: ["Prześlę Oli protokół Tomka Lisa, który poprawił Tomek"], on: &content)
        #expect(content.flags.mergedPeople == ["Ola", "Tomek Lis", "Tomek", "Zenobia"])
    }

    /// "Ola Nowak" of the invite is the voice labelled "Ola", not a second person.
    @Test func aGuestWhoIsAVoiceIsOnePerson() {
        let quoted = ActionQuotedPeople(
            speakers: ["Ola"], guests: ["Ola Nowak"], written: ["Oli"], user: [], isEnglish: false)
        let read = quoted.read(["Wyślę Oli protokół, pani Nowak"])
        #expect(read.names == ["Ola"])
        #expect(!read.isSeveral)
    }

    /// A card that asks anyway names the one person of its quote who stands nowhere on it.
    @Test func aTaskWithNobodyOnItNamesThePersonOfItsQuote() throws {
        let row = Row(sentence: "Przydzielę to Balbinie.", type: "task", written: [])
        let found = try Self.found(
            row, meeting: ["Zenobia", "Wincenty"], user: "Zygfryd",
            other: ("Balbinie wyślę fakturę.", "Balbina"))
        let card = try #require(found.first { $0.content.title == "Protokół" })
        #expect(!ActionsEval.isReady(card))
        #expect(card.content.flags.mergedPeople == ["Balbina"], "\(card.content.fields.map(\.value))")
    }
}
