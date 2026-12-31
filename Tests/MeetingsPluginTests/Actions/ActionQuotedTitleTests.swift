import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// When a card that may be two things says that its quote names somebody who is not in its people field
/// (`ActionQuestion.quoteNamesSomebodyElse`).
struct ActionQuotedTitleTests {
    private typealias Fixture = PipelineFixtures
    typealias Line = ActionMattersTests.Line

    static func shown(_ lines: [Line], edits: ActionEdits = ActionEdits()) throws -> [ActionItem] {
        let meeting = ActionMattersTests.speakers
        let document = Fixture.document(lines.map { (Fixture.marta, $0.text) }, speakers: meeting)
        let detected = try Fixture.pipeline(document).detect([Fixture.answer(lines.compactMap(\.action))]).actions
        let speakers = meeting.map {
            MeetingsStore.SpeakerRow(id: $0.id, label: $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        return detected.map { card in
            var flags = card.content.flags
            flags.writtenBy = "claude"
            let stored = StoredAction(
                id: 1, uuid: "u", meetingID: 1, meetingUUID: "m", meetingTitle: nil,
                meetingStartedAt: Fixture.started, ordinal: 0, kind: card.content.kind,
                connector: card.content.connector, toolName: nil, schemaFingerprint: nil, origin: .detected,
                state: card.content.readiness.state, failure: nil, title: card.content.title,
                quote: card.evidence.quote, quoteSegmentID: card.evidence.segmentID, quoteStartMs: 0,
                quoteChannel: .mic, quoteSpeakerID: Fixture.marta, speakerID: card.evidence.speakerID,
                speakerName: card.evidence.speakerName, speakerRole: card.evidence.speakerRole, chosenOwner: nil,
                taskRef: nil, proposed: card.content.fields, edits: edits, flags: flags, receipt: nil,
                holdUntil: nil, startedAt: nil, decidedAt: nil, doneAt: nil, createdAt: Fixture.started,
                meetingWriter: nil)
            var context = ActionCardContext()
            context.connection = .connected
            return MeetingActionMapping.item(
                stored, speakers: speakers, context: context, selfName: nil,
                pluginID: PluginID(rawValue: "meetings"))
        }
    }

    struct Layout: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var lines: [Line]
        /// Per card: what it says about its quote, and its revision as it was before the question said anything about
        /// the quote. Every card asks and waits, before and after.
        var cards: [(isNamed: Bool, revision: String)]
    }

    static let layouts: [Layout] = [
        Layout(
            testDescription: "the quote itself names her, Polish",
            lines: [.mail("Wyślę Tomkowi i Oli ofertę.", ["Tomek"])],
            cards: [(true, "7cb1c0b92d0c9a5d907e0335c4e5409d739a220279157273efc7602d19df2fc4")]),
        Layout(
            testDescription: "the quote itself names her, English",
            lines: [.mail("I'll send the offer to Tom and Kate.", ["Tom"], title: "Offer")],
            cards: [(true, "3bb8f5a022498832e59aae5c2b588b840e749506781dae9eefc7b06c0b27b1ce")]),
        // Joined cards show the quote of the later line, so only that one counts.
        Layout(
            testDescription: "one list, the shown quote does not name her",
            lines: [.mail("Wyślę Oli ofertę.", ["Tomek"]), .mail("Wyślę Tomkowi ofertę.", ["Tomek"])],
            cards: [(false, "26a0abe121f5c4b1adb779729a918ca6455e5fb050a96cd67f4106ca789ff765")]),
        Layout(
            testDescription: "one list, the shown quote names her",
            lines: [.mail("Wyślę Tomkowi ofertę.", ["Tomek"]), .mail("Wyślę Oli ofertę.", ["Tomek"])],
            cards: [(true, "ce7a688ad4275688ae6f61783eb34e3cc8f60d52f4f77e2b825d7d87c5b1a2ec")]),
        Layout(
            testDescription: "two people, then one",
            lines: [
                .mail("I'll send the offer to Tom and Kate.", ["Tom", "Kate"], title: "Offer"),
                .mail("I'll send the offer to Tom.", ["Tom"], title: "Offer"),
            ],
            cards: [(false, "67d0c0e3fb44fb0089eebf013ac29ce2742b0da62703eea5f89a78a66aee348a")]),
        Layout(
            testDescription: "one person, then two",
            lines: [
                .mail("I'll send the offer to Tom.", ["Tom"], title: "Offer"),
                .mail("I'll send the offer to Tom and Kate.", ["Tom", "Kate"], title: "Offer"),
            ],
            cards: [
                (false, "2cedf4f442134ac24e56d13ae969caa82ea4661025f81034d4bba7443f4f963e"),
                (false, "b0b7c7b74f3749379bddc16953bed5975fa3c2256cc8c203ccb1d300a87e0f19"),
            ]),
    ]

    private static func named(_ card: ActionItem) -> Bool? {
        card.questions.first { $0.kind == .maybeTwoMatters }?.quoteNamesSomebodyElse
    }

    @Test(arguments: layouts)
    func theCardSaysSoOnlyOfTheQuoteItShowsAndNothingElseChanges(_ layout: Layout) throws {
        let cards = try Self.shown(layout.lines)
        #expect(cards.map(Self.named) == layout.cards.map(\.isNamed))
        #expect(cards.map(\.revision) == layout.cards.map(\.revision))
        #expect(cards.map(\.state) == layout.cards.map { _ in .needsYou })
    }

    /// A list the user changed may hold a name in any form, so the card says nothing about the quote.
    @Test func aChangedListSaysNothing() throws {
        var edits = ActionEdits()
        edits.values = [
            .init(id: ActionFieldID(rawValue: "to"), value: .people([ActionPerson(name: "Tomasz")]))
        ]
        let cards = try Self.shown([.mail("Wyślę Tomkowi i Oli ofertę.", ["Tomek"])], edits: edits)
        #expect(cards.map(Self.named) == [false])
    }

    struct Everybody: Sendable, CustomTestStringConvertible {
        var quote: String
        var speakers: [String] = ["Tomek", "Ola"]
        var recipients: [String] = ["Tomek", "Ola"]
        var speaker: String?
        var isEnglish = false
        var namesNobodyElse = false

        var testDescription: String { quote }
    }

    static let everybody: [Everybody] = [
        // Everybody the quote names is a recipient.
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę", namesNobodyElse: true),
        Everybody(quote: "Dobrze, wyślę Tomkowi i Oli ofertę. Dodam też cennik.", namesNobodyElse: true),
        Everybody(
            quote: "Jasne. Okej, prześlę Tomkowi i Oli ofertę! OK. Ja też napiszę.", namesNobodyElse: true),
        Everybody(
            quote: "I'll send the offer to Tom and Kate on Friday.", speakers: ["Tom", "Kate"],
            recipients: ["Tom", "Kate"], isEnglish: true, namesNobodyElse: true),
        // A word that is no name and is not on the closed list: the doubt is enough.
        Everybody(
            quote: "Send it to Tom and Kate.", speakers: ["Tom", "Kate"], recipients: ["Tom", "Kate"],
            isEnglish: true),
        Everybody(quote: "Jutro wyślę Tomkowi i Oli ofertę"),
        // Somebody who opens a sentence and looks like a listed word, a task's noun or a verb.
        Everybody(
            quote: "Alę też dopiszę, wyślę Markowi i Kubie ofertę", speakers: ["Marek", "Kuba"],
            recipients: ["Marek", "Kuba"]),
        Everybody(
            quote: "Wyślę Markowi i Kubie ofertę. Bugajskiemu też", speakers: ["Marek", "Kuba"],
            recipients: ["Marek", "Kuba"]),
        Everybody(
            quote: "Sprawka też ją dostanie, wyślę Markowi i Kubie ofertę", speakers: ["Marek", "Kuba"],
            recipients: ["Marek", "Kuba"]),
        Everybody(
            quote: "Jobs gets it too, I'll send the offer to Tom and Kate.", speakers: ["Tom", "Kate"],
            recipients: ["Tom", "Kate"], isEnglish: true),
        // The user and whoever speaks are nobody else.
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę od Marty", namesNobodyElse: true),
        Everybody(
            quote: "Wyślę Tomkowi i Oli ofertę od Kuby", speakers: ["Tomek", "Ola", "Kuba"], speaker: "Kuba",
            namesNobodyElse: true),
        // Somebody more, in the meeting or not.
        Everybody(
            quote: "Wyślę Markowi, Kubie i Magdzie ofertę", speakers: ["Ola", "Marek", "Kuba"],
            recipients: ["Marek", "Kuba"]),
        Everybody(
            quote: "I'll send the offer to Tom, Kate and Priya.", speakers: ["Tom", "Kate"],
            recipients: ["Tom", "Kate"], isEnglish: true),
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę, a Kubie cennik", speakers: ["Tomek", "Ola", "Kuba"]),
        // A name that opens a sentence.
        Everybody(quote: "Magdzie też wyślę. Tomkowi i Oli również."),
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę. Magda też ją dostanie."),
        Everybody(quote: "Maja dostanie to samo co Tomek i Ola."),
        Everybody(
            quote: "Kim gets the offer too, like Tom and Kate.", speakers: ["Tom", "Kate"],
            recipients: ["Tom", "Kate"], isEnglish: true),
        Everybody(
            quote: "Will gets it, and Tom and Kate.", speakers: ["Tom", "Kate"], recipients: ["Tom", "Kate"],
            isEnglish: true),
        // Another person without a name.
        Everybody(quote: "Tobie też wyślę, jak Tomkowi i Oli."),
        // A company, a town, a surname that is a day.
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę dla Allegro"),
        Everybody(quote: "Wyślę Tomkowi i Oli plan wyjazdu do Krakowa"),
        Everybody(quote: "Wyślę Tomkowi, Oli i Piątkowi ofertę"),
        // Two people answer to the word, and a case that may be a woman's name.
        Everybody(
            quote: "Wyślę Tomkowi i Oli ofertę", speakers: ["Tomek", "Ola Nowak", "Ola Lis"],
            recipients: ["Tomek", "Ola Nowak"]),
        Everybody(
            quote: "Daniela też to dostanie, i Tomek.", speakers: ["Tomek", "Daniel"],
            recipients: ["Tomek", "Daniel"]),
        // Nobody is known to be a recipient.
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę", recipients: []),
        Everybody(quote: "Wyślę Tomkowi i Oli ofertę", recipients: ["Tomek", ""]),
    ]

    @Test(arguments: everybody)
    func theQuoteNamesNobodyElseOnlyWhereThatIsCertain(_ words: Everybody) {
        let people = ActionQuotedPeople(
            speakers: words.speakers, guests: [], written: words.recipients, user: ["Marta"],
            isEnglish: words.isEnglish)
        #expect(
            people.namesNobodyElse(words.quote, recipients: words.recipients, speaker: words.speaker)
                == words.namesNobodyElse)
    }

    struct Opening: Sendable, CustomTestStringConvertible {
        var sentences: [String]
        var speakers: [String]
        var stranger: String
        var isEnglish = false

        var testDescription: String { stranger }
    }

    private static let polish = [
        "Wyślę Tomkowi i Oli ofertę.", "Dodam też cennik.", "Napiszę jeszcze dzisiaj.",
    ]
    private static let english = [
        "I'll send the offer to Tom and Kate.", "We'll add the prices.", "I will call on Friday.",
    ]

    static let openings: [Opening] =
        ["Alę", "Ala", "Magda", "Bugajski", "Sprawka", "Temat", "Maja", "Ola Lis"].map {
            Opening(sentences: polish, speakers: ["Tomek", "Ola"], stranger: $0)
        }
        + ["Priya", "Jobs", "May", "Will", "Bill", "Kim", "Sunday", "Page"].map {
            Opening(sentences: english, speakers: ["Tom", "Kate"], stranger: $0, isEnglish: true)
        }

    /// A name nobody here has, at the start of each sentence in turn.
    @Test(arguments: openings)
    func aStrangerWhoOpensAnySentenceIsNeverOverlooked(_ opening: Opening) {
        let people = ActionQuotedPeople(
            speakers: opening.speakers, guests: [], written: opening.speakers, user: ["Marta"],
            isEnglish: opening.isEnglish)
        func isNobodyElse(_ sentences: [String]) -> Bool {
            people.namesNobodyElse(sentences.joined(separator: " "), recipients: opening.speakers, speaker: nil)
        }
        #expect(isNobodyElse(opening.sentences))
        for place in opening.sentences.indices {
            var sentences = opening.sentences
            sentences[place] = "\(opening.stranger) \(opening.isEnglish ? "too" : "też"). " + sentences[place]
            #expect(!isNobodyElse(sentences), "\(sentences)")
            sentences = opening.sentences
            sentences[place] = "\(opening.stranger), " + sentences[place]
            #expect(!isNobodyElse(sentences), "\(sentences)")
        }
    }

    struct Card: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var line: Line
        var namesNobodyElse: Bool
    }

    static let cardsWithEverybodyInTo: [Card] = [
        Card(
            testDescription: "the whole list, Polish",
            line: .mail("Wyślę Tomkowi i Oli ofertę.", ["Tomek", "Ola"]), namesNobodyElse: true),
        Card(
            testDescription: "the whole list, English",
            line: .mail("I'll send the offer to Tom and Kate.", ["Tom", "Kate"], title: "Offer"),
            namesNobodyElse: true),
        Card(
            testDescription: "one more in the words, Polish",
            line: .mail("Wyślę Tomkowi, Oli i Magdzie ofertę.", ["Tomek", "Ola"]), namesNobodyElse: false),
        Card(
            testDescription: "one more in the words, English",
            line: .mail("I'll send the offer to Tom, Kate and Priya.", ["Tom", "Kate"], title: "Offer"),
            namesNobodyElse: false),
    ]

    /// The card as it comes out of the detection: it asks about two matters in every layout, with both in "To".
    @Test(arguments: cardsWithEverybodyInTo)
    func theCardSaysWhetherItsQuoteNamesNobodyElse(_ layout: Card) throws {
        let cards = try Self.shown([layout.line])
        let questions = cards.map { card in card.questions.first { $0.kind == .maybeTwoMatters } }
        #expect(questions.map { $0?.quoteNamesNobodyElse } == [layout.namesNobodyElse])
        #expect(questions.map { $0?.names.count } == [2])
        #expect(cards.map(\.state) == [.needsYou])
    }

    struct Words: Sendable, CustomTestStringConvertible {
        var quote: String
        var speakers: [String] = ["Tomek", "Ola"]
        var listed: [String] = ["Tomek", "Ola"]
        var onCard: [String] = ["Tomek"]
        var isNamed = false

        var testDescription: String { quote }
    }

    static let words: [Words] = [
        Words(quote: "Wyślę Tomkowi i Oli ofertę", isNamed: true),
        Words(quote: "Wyślę Tomkowi ofertę. Ola ją widziała", isNamed: true),
        Words(quote: "Wyślę Tomkowi ofertę"),
        // Where a sentence begins, a capital says nothing, so only the name as it is counts.
        Words(quote: "Oli jednak nie wyślę, tylko Tomkowi"),
        Words(quote: "wyślę tomkowi i oli ofertę"),
        // Not one of the names the question shows, and somebody who is on the card under another form.
        Words(quote: "Wyślę Tomkowi i Oli ofertę", listed: ["Tomek"]),
        Words(quote: "Wyślę Tomkowi i Oli ofertę", onCard: ["Tomek", "Ola"]),
        // Two people answer to the word.
        Words(
            quote: "Wyślę Tomkowi i Oli ofertę", speakers: ["Tomek", "Ola Nowak", "Ola Lis"],
            listed: ["Tomek", "Ola Nowak", "Ola Lis"]),
        // A name that is a word too.
        Words(
            quote: "I will send it to Tom, Will", speakers: ["Tom", "Will"], listed: ["Tom", "Will"],
            onCard: ["Tom"]),
        // Alike by letters only, which is enough to ask and not to say.
        Words(
            quote: "Wyślę ofertę Wincentemu", speakers: ["Tomek", "Wincenty"], listed: ["Tomek", "Wincenty"]),
    ]

    @Test(arguments: words)
    func aWordThatIsNotSurelyANameIsNotSaidToBeOne(_ words: Words) {
        let people = ActionQuotedPeople(
            speakers: words.speakers, guests: [], written: words.listed + words.onCard, user: ["Marta"],
            isEnglish: false)
        #expect(
            people.namesSomebodyElse(words.quote, listed: words.listed, onCard: words.onCard) == words.isNamed)
    }
}
