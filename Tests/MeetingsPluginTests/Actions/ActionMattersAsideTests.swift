import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A word of correction said in passing, in the sentence about another matter (review of "one title, two matters",
/// 2026-12-29). It counts only beside the person who comes in; elsewhere both cards stay and ask. Every sentence is
/// made up.
struct ActionMattersAsideTests {
    private typealias Line = ActionMattersTests.Line
    private typealias Card = ActionMattersTests.Card
    private typealias Fixture = PipelineFixtures

    enum Kind: Sendable { case mail, event, task }

    /// `frame`: the sentence that carries the second promise, `{}` where the promise stands.
    struct Aside: Sendable, CustomTestStringConvertible {
        var isEnglish: Bool
        var kind: Kind
        var before: [String]
        var frame: String

        var testDescription: String { "\(before.joined(separator: " ")) | \(frame) (\(kind))" }
    }

    private static func en(_ kind: Kind, _ frame: String, _ before: String...) -> Aside {
        Aside(isEnglish: true, kind: kind, before: before, frame: frame)
    }

    private static func pl(_ kind: Kind, _ frame: String, _ before: String...) -> Aside {
        Aside(isEnglish: false, kind: kind, before: before, frame: frame)
    }

    private static let friday = ("2026-12-11", "w piątek")
    private static let monday = ("2026-12-14", "w poniedziałek")
    private static let enFriday = ("2026-12-11", "on Friday")
    private static let enMonday = ("2026-12-14", "on Monday")

    private static func first(_ kind: Kind, isEnglish: Bool) -> Line {
        switch (kind, isEnglish) {
        case (.mail, false): return .mail("Wyślę ofertę Tomkowi.", ["Tomek"])
        case (.mail, true): return .mail("I'll send the offer to Tom.", ["Tom"], title: "Offer")
        case (.event, false):
            var line = Line.demo("Umówię demo z Tomkiem w piątek o 10.", ["Tomek"], day: friday, hour: "10:00")
            line.hourPhrase = "o 10"
            return line
        case (.event, true):
            var line = Line.demo(
                "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], day: enFriday, hour: "10:00")
            line.hourPhrase = "at 10 am"
            return line
        case (.task, false):
            return .task("Przypiszę eksport Tomkowi do piątku.", ["Tomek"], day: ("2026-12-11", "do piątku"))
        case (.task, true):
            return .task(
                "I'll assign the export to Tom by Friday.", ["Tom"], title: "Export", day: ("2026-12-11", "by Friday"))
        }
    }

    private static func promise(_ kind: Kind, isEnglish: Bool) -> String {
        switch (kind, isEnglish) {
        case (.mail, false): "wyślę ofertę Oli"
        case (.mail, true): "I'll send the offer to Anna"
        case (.event, false): "umówię demo z Olą w poniedziałek o 14"
        case (.event, true): "I'll set up a demo with Anna on Monday at 2 pm"
        case (.task, false): "przypiszę eksport Oli do poniedziałku"
        case (.task, true): "I'll assign the export to Anna by Monday"
        }
    }

    /// The second line, quoted as the sentence with the promise, or as the whole line.
    private static func second(_ aside: Aside, isWholeLine: Bool = false) -> Line {
        var said = promise(aside.kind, isEnglish: aside.isEnglish)
        if aside.frame.hasPrefix("{}") || aside.frame.contains(". {}") {
            said = said.prefix(1).uppercased() + said.dropFirst()
        }
        let text = aside.frame.replacingOccurrences(of: "{}", with: said)
        var line: Line
        switch aside.kind {
        case .mail:
            line =
                aside.isEnglish ? .mail(text, ["Anna"], title: "Offer") : .mail(text, ["Ola"])
        case .event:
            line = .demo(
                text, [aside.isEnglish ? "Anna" : "Ola"], day: aside.isEnglish ? enMonday : monday, hour: "14:00")
            line.hourPhrase = aside.isEnglish ? "at 2 pm" : "o 14"
        case .task:
            line = .task(
                text, [aside.isEnglish ? "Anna" : "Ola"], title: aside.isEnglish ? "Export" : "Eksport",
                day: aside.isEnglish ? ("2026-12-14", "by Monday") : ("2026-12-14", "do poniedziałku"))
        }
        let sentences = text.dropLast().components(separatedBy: ". ")
        if !isWholeLine { line.quote = sentences.first { $0.contains(said) } }
        return line
    }

    private static func lines(_ aside: Aside, isWholeLine: Bool = false) -> [Line] {
        [first(aside.kind, isEnglish: aside.isEnglish)] + aside.before.map(Line.said)
            + [second(aside, isWholeLine: isWholeLine)]
    }

    static let asides: [Aside] = [
        en(.mail, "Anna actually asked me about it yesterday, so {}.", "Great, thanks."),
        en(.event, "She actually did, {}.", "Did Anna ask for one?"),
        en(.task, "Anna actually knows the importer best, {}.", "Fine with me."),
        en(.mail, "Sorry, I was on mute, {}.", "Marta, you are on mute."),
        en(.event, "{}.", "Can I just say something?", "Sorry, go ahead."),
        en(.task, "Sorry, my connection dropped. {}.", "Marta, are you there?"),
        en(.mail, "Anna can't wait to see it, so {}.", "Thanks."),
        en(.event, "They can't wait until January, so {}.", "And the finance team?"),
        en(.task, "The importer can't wait, so {}.", "Okay."),
        en(.mail, "Anna would rather read it at home, so {}.", "Is Anna joining?"),
        en(.event, "Anna would rather see it live, so {}.", "And Anna?"),
        en(.task, "The importer is rather urgent, so {}.", "Sure."),
        en(.mail, "Instead of calling her back, {}.", "Anna missed the call today."),
        en(.event, "Instead of writing long mails, {}.", "I have a few questions too."),
        en(.task, "Kate is on leave, so Anna covers for her instead, {}.", "Who takes the importer?"),
        en(.mail, "Anna needs the numbers for her board, I mean the finance one, {}.", "Good."),
        en(.event, "That would mean a lot to them, so {}.", "Anna's team is growing."),
        en(.task, "I meant to bring this up earlier, {}.", "Okay."),
        en(.mail, "Yes, she moved there in May, {}.", "Anna is in Berlin now."),
        en(.event, "She is on the late shift, so {}.", "Anna works afternoons."),
        en(.task, "We are moving the data in January, so {}.", "Good."),
        en(.mail, "No, that's all. {}.", "Anything else for Tom?"),
        en(.event, "No, all good. {}.", "Any objections?"),
        en(.task, "No, not at all. {}.", "Is that a problem?"),
        en(.mail, "True. {}.", "We can't decide without Tom."),
        en(.event, "Right, that was Anna. {}.", "It was not Tom who asked about the reports, right?"),
        en(.event, "Okay, {}.", "Friday is off for my team."),
        en(.mail, "I did, she actually likes the new prices, and {}.", "Did you talk to Anna?"),
        en(.mail, "Oh, sorry, one more point. {}.", "Perfect."),
        en(.mail, "Noted. {}.", "Tom is not here next week."),
        en(.event, "Okay, {}.", "We rather prefer mornings, but Monday is fine."),
        en(.event, "Good, and {}.", "I'll wait for the invite."),
        en(.event, "I know, so {}.", "Marketing pushed their launch."),
        en(.task, "Nobody yet, {}.", "Wait, who has the importer?"),
        en(.task, "Great, and {}.", "No, that works."),
        pl(.mail, "Ola jednak prosiła mnie o to wczoraj, więc {}.", "Dzięki."),
        pl(.event, "Ola jednak wraca z urlopu w niedzielę, więc {}.", "A Ola?"),
        pl(.task, "Import jednak najlepiej zna Ola, więc {}.", "Pasuje."),
        pl(.mail, "Im szybciej, tym lepiej, {}.", "Kiedy to pójdzie?"),
        pl(.event, "Czuje się już lepiej, więc {}.", "Ola pisała, że jest chora."),
        pl(.task, "Ola lepiej zna import, więc {}.", "Dobra."),
        pl(.mail, "Raczej nie dołączy, więc {}.", "Ola będzie dziś?"),
        pl(.event, "Ola pracuje raczej po południu, więc {}.", "A Ola kiedy może?"),
        pl(.task, "Import to raczej osobna historia, {}.", "Okej."),
        pl(.mail, "Zamiast dzwonić, {}.", "Zadzwonisz do Oli?"),
        pl(.event, "Zamiast pisać długie maile, {}.", "Mam jeszcze kilka pytań."),
        pl(.task, "Wiem, Ola jest zamiast niego, {}.", "Kuba ma w styczniu urlop."),
        pl(.mail, "Tak, przeniosła się w maju, {}.", "Ola jest teraz w Gdańsku."),
        pl(.event, "Szkolenie jej przełożyli, więc {}.", "Ola miała być na szkoleniu."),
        pl(.task, "W styczniu przenosimy dane, więc {}.", "Dobrze."),
        pl(.mail, "Poprawka do umowy już jest, więc {}.", "Co z umową?"),
        pl(.task, "Poprawka importu weszła wczoraj, więc {}.", "Jasne."),
        pl(.mail, "Nie, to wszystko. {}.", "Coś jeszcze dla Tomka?"),
        pl(.event, "Nie, jest dobrze. {}.", "Są jakieś uwagi?"),
        pl(.task, "Nie, żaden. {}.", "To jakiś problem?"),
        pl(.mail, "Racja. {}.", "Bez Tomka nic nie ustalimy."),
        pl(.event, "Tak, Piotr. {}.", "O raport pytał nie Tomek, tylko Piotr, prawda?"),
        pl(.event, "Dobrze, {}.", "U mnie piątek odpada."),
        pl(.mail, "Tak, jednak cennika jeszcze nie widziała, więc {}.", "Rozmawiałaś z Olą?"),
        pl(.mail, "Czekajcie, bo zapomnę, {}.", "Super."),
        pl(.mail, "Wiem. {}.", "Tomka nie ma w przyszłym tygodniu."),
        pl(.event, "Dobrze, {}.", "My raczej wolimy popołudnia."),
        pl(.event, "Słyszałam, więc {}.", "Marketing przesunął premierę."),
        pl(.event, "Świetnie, a {}.", "Nie, pasuje mi."),
        pl(.task, "Na razie nikt, a lepiej, żeby ktoś miał, więc {}.", "Kto ma teraz import?"),
        pl(.task, "Jasne, {}.", "Zamiast tego biorę urlop w styczniu."),
    ]

    private func expectBothAsking(_ lines: [Line], _ isEnglish: Bool) throws {
        let found = try ActionMattersTests.cards(lines)
        // Two cards, neither with the other's person; a task may also leave its person for the user to fill in.
        let (old, new) = isEnglish ? ("Tom", "Anna") : ("Tomek", "Ola")
        #expect(found.count == 2, "\(lines.map(\.text)): \(found)")
        #expect(found.first?.people == [old], "\(lines.map(\.text)): \(found)")
        #expect(found.last?.people.isSubset(of: [new]) == true, "\(lines.map(\.text)): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(lines.map(\.text)): \(found)")
    }

    @Test(arguments: asides) func anAsideAboutAnotherMatterLosesNothing(_ aside: Aside) throws {
        try expectBothAsking(Self.lines(aside), aside.isEnglish)
    }

    /// The same where the writer quotes the whole line, both sentences of it.
    @Test(arguments: asides.filter { $0.frame.contains(". ") })
    func anAsideInTheQuoteLosesNothingEither(_ aside: Aside) throws {
        try expectBothAsking(Self.lines(aside, isWholeLine: true), aside.isEnglish)
    }

    // MARK: A correction beside the new person

    static let corrections: [Aside] = [
        en(.mail, "Actually, {}."),
        en(.event, "Actually, {}."),
        en(.task, "Actually, {}."),
        en(.mail, "Actually no, {}."),
        en(.mail, "Sorry, I mean {}."),
        en(.event, "Okay, {} instead."),
        en(.event, "Okay, {}.", "Not Tom, Anna runs that."),
        en(.task, "Okay, {} and not to Tom."),
        pl(.mail, "Nie, {}."),
        pl(.mail, "Czekaj, jednak {}."),
        pl(.event, "Jednak {}."),
        pl(.event, "Albo nie, lepiej {}."),
        pl(.event, "Okej, {}.", "Nie Tomek, tylko Ola to prowadzi."),
        pl(.event, "To {} zamiast z Tomkiem."),
    ]

    @Test(arguments: corrections) func aCorrectionBesideTheNewPersonKeepsOneCard(_ aside: Aside) throws {
        let found = try ActionMattersTests.cards(Self.lines(aside))
        // One card, with nobody in the field: the two mentions have nobody in common (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(aside): \(found)")
        #expect(found.first?.asks == true, "\(aside): \(found)")
    }

    @Test(
        arguments: [
            [
                ActionMattersTests.Line.mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Ofertę wyślę jednak do Oli.", ["Ola"]),
            ],
            [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Zamiast Tomka Ola dostanie ofertę.", ["Ola"]),
            ],
        ])
    func thePlainCorrectionsOfTheLead(_ lines: [ActionMattersTests.Line]) throws {
        let found = try ActionMattersTests.cards(lines)
        // Nobody is in both mentions, so nobody is in the field (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
        #expect(found.first?.asks == true, "\(found)")
    }

    /// The cost of the rule: a word that corrects in a sentence of its own, before the one with the new person, no
    /// longer joins the two.
    @Test(
        arguments: [
            en(.mail, "Wait, no. {}."), en(.event, "Actually. {}."),
            pl(.mail, "Jednak nie. {}."), pl(.task, "Jednak. {}."),
        ])
    func aCorrectionInAnEarlierSentenceAsks(_ aside: Aside) throws {
        try expectBothAsking(Self.lines(aside), aside.isEnglish)
        // Also where the writer quotes both sentences.
        try expectBothAsking(Self.lines(aside, isWholeLine: true), aside.isEnglish)
    }

    /// The sentence of the promise itself puts aside, also where it does not name who comes in.
    @Test func theSentenceOfThePromisePutsAsideWithoutNamingWhoComes() throws {
        var second = Line.mail("Ola przejmuje klienta. Ofertę wyślę jej, nie Tomkowi.", ["Ola"])
        second.quote = "Ofertę wyślę jej, nie Tomkowi"
        let found = try ActionMattersTests.cards([.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), second])
        // Nobody is in both mentions, so nobody is in the field (decision of 2026-12-29).
        #expect(found == [.asking([])])
    }

    /// Somebody added to a mail is the new person, not the one it had: a word beside that one does not count.
    @Test func theWordStandsBesideTheOneWhoComesIn() throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
            .mail("Ofertę wyślę Oli, jednak i Tomkowi.", ["Tomek", "Ola"]),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Tomek", "Ola"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// A matter with nobody on it: a person who comes with another day is a new person too.
    @Test func aPersonWhereThereWasNoneNeedsTheWordBesideThem() throws {
        let first = Line.demo("Umówię demo w piątek.", [], day: Self.friday)
        let aside = try ActionMattersTests.cards([
            first, .said("Jednak nie."), .demo("Umówię demo z Olą w poniedziałek.", ["Ola"], day: Self.monday),
        ])
        #expect(aside.map(\.people) == [[], ["Ola"]], "\(aside)")
        #expect(aside.allSatisfy { !$0.isReady && $0.asks }, "\(aside)")
        let beside = try ActionMattersTests.cards([
            first, .demo("Jednak umówię demo z Olą w poniedziałek.", ["Ola"], day: Self.monday),
        ])
        #expect(beside.map(\.people) == [["Ola"]], "\(beside)")
        #expect(beside.first?.asks == true, "\(beside)")
    }

    /// Somebody named later for the same day, or for none, is the same matter told more fully (lead, 2026-12-29).
    @Test(arguments: [("Umówię demo z Olą w piątek.", true), ("Umówię demo z Olą.", false)])
    func aPersonAddedAtTheSameTimeIsTheSameMatter(_ text: String, _ saysDay: Bool) throws {
        let found = try ActionMattersTests.cards([
            .demo("Umówię demo w piątek.", [], day: Self.friday),
            .demo(text, ["Ola"], day: saysDay ? Self.friday : nil),
        ])
        #expect(found.map(\.people) == [["Ola"]], "\(found)")
        #expect(found.first?.asks == false, "\(found)")
    }

    /// And a day put aside in between still leaves such a card asking, also in a sentence that names nobody.
    @Test func aDayPutAsideBeforeAPersonIsAddedStillAsks() throws {
        let found = try ActionMattersTests.cards([
            .demo("Umówię demo w piątek.", [], day: Self.friday), .said("Piątek odpada."),
            .demo("Umówię demo z Olą.", ["Ola"]),
        ])
        #expect(found.map(\.people) == [["Ola"]], "\(found)")
        #expect(found.first?.isReady == false && found.first?.asks == true, "\(found)")
    }

    // MARK: A short remark before the next promise

    /// The owner does both tasks, or meets the same person twice, so nobody comes in: only the day differs.
    struct Remark: Sendable, CustomTestStringConvertible {
        var kind: Kind
        var isEnglish: Bool
        var said: String
        var testDescription: String { "\(said) (\(kind))" }
    }

    static let remarks: [Remark] = [Kind.task, .event].flatMap { kind in
        ["Sorry, przerwało mi.", "Nie, dzięki.", "Jednak pada.", "Już mi lepiej."]
            .map { Remark(kind: kind, isEnglish: false, said: $0) }
            + ["Sorry, one second.", "No, thanks.", "Wait, I'm typing.", "That's rather cheap."]
            .map { Remark(kind: kind, isEnglish: true, said: $0) }
    }

    private static func pair(_ kind: Kind, isEnglish: Bool) -> (Line, Line) {
        switch (kind, isEnglish) {
        case (.task, false):
            return (
                .task(
                    "Zamówię laptop dla Filipa do piątku.", ["Marta"], title: "Zamówić laptop",
                    day: ("2026-12-11", "do piątku")),
                .task(
                    "Laptop dla Natalii zamówię do poniedziałku.", ["Marta"], title: "Zamówić laptop",
                    day: ("2026-12-14", "do poniedziałku"))
            )
        case (.task, true):
            return (
                .task(
                    "I'll order a laptop for Philip by Friday.", ["Marta"], title: "Order a laptop",
                    day: ("2026-12-11", "by Friday")),
                .task(
                    "I'll order a laptop for Natalie by Monday.", ["Marta"], title: "Order a laptop",
                    day: ("2026-12-14", "by Monday"))
            )
        case (_, false):
            return (
                .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: friday),
                .demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: monday)
            )
        case (_, true):
            return (
                .demo("I'll set up a demo with Tom on Friday.", ["Tom"], day: enFriday),
                .demo("I'll set up a demo with Tom on Monday.", ["Tom"], day: enMonday)
            )
        }
    }

    @Test(arguments: remarks) func aShortRemarkTakesNothingBack(_ remark: Remark) throws {
        let (first, second) = Self.pair(remark.kind, isEnglish: remark.isEnglish)
        var together = second
        together.text = remark.said + " " + second.text
        together.quote = String(second.text.dropLast())
        for lines in [[first, .said(remark.said), second], [first, together]] {
            let found = try ActionMattersTests.cards(lines)
            #expect(found.count == 2, "\(lines.map(\.text)): \(found)")
            #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(lines.map(\.text)): \(found)")
        }
    }

    static let quotedRemarks: [Remark] = [Kind.task, .event].flatMap { kind in
        ["Sorry, spadł mi długopis.", "Jednak strasznie leje."].map { Remark(kind: kind, isEnglish: false, said: $0) }
            + ["Sorry, I dropped my pen.", "That's rather loud."].map { Remark(kind: kind, isEnglish: true, said: $0) }
    }

    /// The writer quotes `text`, every sentence of it: the matter before it stays, and both cards ask.
    private func expectNothingLost(_ first: Line, _ second: Line, _ text: String) throws {
        var line = second
        line.text = text
        line.quote = String(text.dropLast())
        let found = try ActionMattersTests.cards([first, line])
        #expect(found.count == 2, "\(text): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(text): \(found)")
    }

    /// A remark in the quote before the promise, after it or on both sides, also with a word of thanks at the end. Its
    /// words of correction take nothing back, also when the writer's day is one nobody reads.
    @Test(arguments: quotedRemarks) func aQuotedRemarkTakesNothingBack(_ remark: Remark) throws {
        let (first, readable) = Self.pair(remark.kind, isEnglish: remark.isEnglish)
        var unread = readable
        unread.date = "2026-12-28"
        unread.phrase = remark.isEnglish ? "after Christmas" : "po świętach"
        unread.text = readable.text.replacingOccurrences(of: readable.phrase ?? "", with: unread.phrase ?? "")
        let thanks = remark.isEnglish ? "Thanks." : "Dzięki."
        for second in [readable, unread] {
            let around = [(remark.said, ""), ("", remark.said), (remark.said, remark.said)]
            for (before, after) in around {
                for last in ["", thanks] {
                    let text = [before, second.text, after, last].filter { !$0.isEmpty }.joined(separator: " ")
                    try expectNothingLost(first, second, text)
                }
            }
        }
    }

    /// A bare "Sorry." before the promise still takes it back (left so on purpose); after it, it takes nothing.
    @Test(arguments: [Kind.task, .event], [false, true])
    func aBareSorryAfterThePromiseTakesNothingBack(_ kind: Kind, _ isEnglish: Bool) throws {
        let (first, second) = Self.pair(kind, isEnglish: isEnglish)
        try expectNothingLost(first, second, "\(second.text) Sorry.")
    }

    /// The remark itself names the new day beside its word of correction: the sentence with a word of the title is the
    /// promise.
    @Test(arguments: [Kind.task, .event], [false, true])
    func aRemarkThatNamesTheDayTakesNothingBack(_ kind: Kind, _ isEnglish: Bool) throws {
        let (first, second) = Self.pair(kind, isEnglish: isEnglish)
        let said = isEnglish ? "Actually, Monday is a holiday there." : "Sorry, w poniedziałek mnie nie ma."
        try expectNothingLost(first, second, "\(second.text) \(said)")
    }

    /// Where no sentence has a word of the title, the last one that says the day is the promise.
    @Test(arguments: [
        (false, "Sorry, w poniedziałek leje. Dobra. Zrobię to w poniedziałek."),
        (true, "Sorry, Monday looks busy. Okay. I'll do it on Monday."),
    ])
    func theLastSentenceWithTheDayIsThePromise(_ isEnglish: Bool, _ text: String) throws {
        let (first, second) = Self.pair(.task, isEnglish: isEnglish)
        var line = second
        line.phrase = isEnglish ? "on Monday" : "w poniedziałek"
        try expectNothingLost(first, line, text)
    }

    /// Of two sentences with the day and a word of the title, the last one is the promise.
    @Test(arguments: [
        (false, "Sorry, w poniedziałek laptopów brak. Dobra. Laptop zamówię w poniedziałek."),
        (true, "Sorry, no laptop arrives on Monday. Okay. I'll order the laptop on Monday."),
    ])
    func theLastSentenceWithTheTitleIsThePromise(_ isEnglish: Bool, _ text: String) throws {
        let (first, second) = Self.pair(.task, isEnglish: isEnglish)
        var line = second
        line.phrase = isEnglish ? "on Monday" : "w poniedziałek"
        try expectNothingLost(first, line, text)
    }

    /// The same day at another hour: the hour says which sentence is the promise.
    @Test(arguments: [
        (false, "Umówię demo z Tomkiem w piątek o 12. Sorry, spadł mi długopis."),
        (true, "I'll set up a demo with Tom on Friday at 12. Sorry, I dropped my pen."),
        // The day of the matter before, said again in the remark, marks nothing.
        (false, "Spotkamy się w piątek o 12. Sorry, w piątek leje."),
        (true, "We will meet on Friday at 12. Sorry, Friday looks rainy."),
    ])
    func theNewHourMarksThePromise(_ isEnglish: Bool, _ text: String) throws {
        var (first, _) = Self.pair(.event, isEnglish: isEnglish)
        first.time = "10:00"
        first.hourPhrase = isEnglish ? "at 10" : "o 10"
        first.text = String(first.text.dropLast()) + (isEnglish ? " at 10." : " o 10.")
        var second = first
        second.time = "12:00"
        second.hourPhrase = isEnglish ? "at 12" : "o 12"
        try expectNothingLost(first, second, text)
    }

    /// The writer's day was said a line earlier, in no sentence of the quote: the last one is the promise.
    @Test(arguments: [false, true]) func withoutTheDayTheLastSentenceIsThePromise(_ isEnglish: Bool) throws {
        let (first, second) = Self.pair(.task, isEnglish: isEnglish)
        var line = second
        line.phrase = isEnglish ? "after Christmas" : "po świętach"
        line.date = "2026-12-28"
        line.text =
            isEnglish
            ? "Sorry, I dropped my pen. I'll order a laptop for Natalie." : "Sorry, spadł mi długopis. Zamówię go."
        line.quote = String(line.text.dropLast())
        let said = isEnglish ? "Things calm down after Christmas." : "Po świętach będzie spokój."
        let found = try ActionMattersTests.cards([first, .said(said), line])
        #expect(found.count == 2, "\(line.text): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(line.text): \(found)")
    }

    /// The same quote over several sentences where an earlier one really corrects: one card with the new day, also with
    /// a word of thanks after the promise.
    @Test(
        arguments: [
            (Kind.task, false, "Jednak w czwartek. Zamówię go w czwartek.", "w czwartek"),
            (.event, false, "Jednak w czwartek. Umówię je w czwartek.", "w czwartek"),
            (.task, false, "Jednak przełóżmy. Zamówię go w czwartek.", "w czwartek"),
            (.task, true, "Actually, on Thursday. I'll order it on Thursday.", "on Thursday"),
            (.event, true, "Actually, on Thursday. I'll set it up on Thursday.", "on Thursday"),
            (.event, true, "Let's move it. I'll set it up on Thursday.", "on Thursday"),
        ])
    func aCorrectionInsideTheQuoteKeepsOneCard(
        _ kind: Kind, _ isEnglish: Bool, _ said: String, _ phrase: String
    ) throws {
        var (first, second) = Self.pair(kind, isEnglish: isEnglish)
        second.date = "2026-12-10"
        second.phrase = phrase
        for text in [said, said + (isEnglish ? " Thanks." : " Dzięki.")] {
            second.text = text
            second.quote = String(text.dropLast())
            let found = try ActionMattersTests.cards([first, second])
            let alone = try ActionMattersTests.cards([second])
            #expect(found.count == 1, "\(text): \(found)")
            #expect(found.first?.when == alone.first?.when, "\(text): \(found)")
            #expect(found.first?.asks == true, "\(text): \(found)")
        }
    }

    /// The sentence before corrects when it says the new day, moves in a few words or is words of correction alone.
    @Test(
        arguments: [
            // The new day.
            (Kind.task, false, "Jednak w poniedziałek."), (.event, false, "Jednak w poniedziałek."),
            (.event, false, "Jednak nie, w poniedziałek."),
            (.event, true, "Actually, on Monday."), (.task, true, "Monday would be better, actually."),
            // A few words that move it.
            (.event, false, "Przełóżmy to."), (.task, false, "Przesuńmy to jednak."),
            (.event, true, "Let's move it."),
            // Words of correction alone.
            (.event, false, "Jednak nie."), (.task, false, "Jednak nie."), (.event, true, "Actually no."),
            (.task, true, "No, wait."),
        ])
    func theSentenceBeforeCorrects(_ kind: Kind, _ isEnglish: Bool, _ said: String) throws {
        let (first, second) = Self.pair(kind, isEnglish: isEnglish)
        var together = second
        together.text = said + " " + second.text
        together.quote = String(second.text.dropLast())
        for lines in [[first, .said(said), second], [first, together]] {
            let found = try ActionMattersTests.cards(lines)
            #expect(found.count == 1, "\(lines.map(\.text)): \(found)")
            #expect(found.first?.asks == true, "\(lines.map(\.text)): \(found)")
        }
    }

    /// The new hour counts like the new day; the old day said again, or a longer sentence that moves something else,
    /// does not.
    @Test(
        arguments: [
            ("Jednak o 12.", "12:00", "o 12", 1), ("Lepiej o 12:30.", "12:30", "o 12:30", 1),
            ("W piątek jednak pada.", "12:00", "o 12", 2),
        ])
    func theNewHourCorrectsAndTheOldDayDoesNot(_ said: String, _ hour: String, _ phrase: String, _ count: Int) throws {
        var first = Line.demo("Umówię demo z Tomkiem w piątek o 10.", ["Tomek"], day: Self.friday, hour: "10:00")
        first.hourPhrase = "o 10"
        var second = Line.demo(
            "Umówię demo z Tomkiem w piątek \(phrase).", ["Tomek"], day: Self.friday, hour: hour)
        second.hourPhrase = phrase
        let found = try ActionMattersTests.cards([first, .said(said), second])
        #expect(found.count == count, "\(found)")
        #expect(found.allSatisfy { $0.asks }, "\(found)")
    }

    @Test(arguments: [false, true]) func aLongSentenceThatMovesSomethingElseTakesNothingBack(_ isEnglish: Bool) throws {
        let (first, second) = Self.pair(.event, isEnglish: isEnglish)
        let said = isEnglish ? "We moved the old data in January." : "Przełożyli nam wczoraj całe duże szkolenie."
        let found = try ActionMattersTests.cards([first, .said(said), second])
        #expect(found.count == 2, "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    // MARK: What the words decide

    private func demo(_ text: String, _ hour: String, _ phrase: String, day: (String, String)) -> Line {
        var line = Line.demo(text, [text.contains("Tom on") ? "Tom" : "Tomek"], day: day, hour: hour)
        line.hourPhrase = phrase
        return line
    }

    @Test func anotherHourIsAnotherMatter() throws {
        for lines in [
            [
                demo("Umówię demo z Tomkiem w piątek o 10.", "10:00", "o 10", day: Self.friday),
                demo("Umówię demo z Tomkiem w piątek o 12.", "12:00", "o 12", day: Self.friday),
            ],
            [
                demo("I will set up a demo with Tom on Friday at 10.", "10:00", "at 10", day: Self.enFriday),
                demo("I will set up a demo with Tom on Friday at 12.", "12:00", "at 12", day: Self.enFriday),
            ],
        ] {
            let found = try ActionMattersTests.cards(lines)
            #expect(found.count == 2, "\(found)")
            #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
        }
    }

    /// What is put aside counts five lines before the mention, and not six.
    @Test(arguments: [(4, 1), (5, 2)])
    func whatIsPutAsideReachesFiveLines(_ between: Int, _ count: Int) throws {
        let fillers = Array(repeating: Line.said("Omówmy resztę planu."), count: between)
        let person = try ActionMattersTests.cards(
            [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .said("Nie Tomek, tylko Ola to prowadzi.")] + fillers
                + [.mail("Wyślę ofertę Oli.", ["Ola"])])
        #expect(person.count == count, "\(person)")
        let day = try ActionMattersTests.cards(
            [.demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: Self.friday), .said("Piątek odpada.")]
                + fillers + [.demo("Umówię demo z Tomkiem w poniedziałek.", ["Tomek"], day: Self.monday)])
        #expect(day.count == count, "\(day)")
    }

    /// Corrected while there are two matters: nobody can say it was the last one, so that card asks.
    @Test func aCorrectionBesideAnotherMatterAsks() throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Osobno wyślę ofertę Oli.", ["Ola"]),
            .mail("Jednak wyślę ofertę Kubie.", ["Kuba"]),
        ])
        // The corrected card has mentions of Ola and of Kuba: nobody in its field (decision of 2026-12-29).
        #expect(found == [.asking(["Tomek"]), .asking([])])
    }

    /// A card that may be another's matter and has something else to ask keeps that note.
    @Test func aCardOfTwoMattersAsksBesidesAboutWhatItCannotRead() throws {
        // The words say Friday and the writer Monday: that card has its day to ask about too.
        let lines: [Line] = [
            .demo("Umówię demo z Tomkiem.", ["Tomek"]),
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: ("2026-12-14", "w piątek")),
        ]
        let document = Fixture.document(
            lines.map { (Fixture.marta, $0.text) }, speakers: ActionMattersTests.speakers)
        let outcome = try Fixture.pipeline(document).detect([Fixture.answer(lines.compactMap(\.action))])
        #expect(outcome.actions.map(\.content.flags.withdrawalReported) == [true, true])
        #expect(outcome.actions.map(\.content.flags.asksBesides) == [false, true])
    }

    /// The one withdrawal of a meeting is not quoted on a card that asks whether it is another card's matter.
    @Test func noCardOfTwoMattersQuotesAWithdrawalThatDoesNotNameIt() throws {
        let lines: [Line] = [
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę Oli.", ["Ola"]),
            .said("Raportu nie wyślę."),
        ]
        let document = Fixture.document(
            lines.map { (Fixture.marta, $0.text) }, speakers: ActionMattersTests.speakers)
        let outcome = try Fixture.pipeline(document).detect([
            Fixture.answer(
                lines.compactMap(\.action),
                withdrawals: [Fixture.withdrawal("mail", "Raport", "Raportu nie wyślę")])
        ])
        #expect(outcome.actions.count == 2)
        #expect(outcome.actions.allSatisfy { $0.content.flags.said == nil })
    }

    @Test func aMailToSomebodyMoreIsAnotherMail() throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
        ])
        #expect(found == [.asking(["Tomek"]), .asking(["Tomek", "Ola"])])
    }

    /// "Nie" corrects only where it stands by itself.
    @Test(
        arguments: [
            "Jeśli nie macie nic przeciwko, umówię demo z Tomkiem w poniedziałek.",
            "Jeśli nie macie nic przeciwko, umówię demo z Olą w poniedziałek.",
        ])
    func aNoInsideASentenceCorrectsNothing(_ text: String) throws {
        let found = try ActionMattersTests.cards([
            .demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], day: Self.friday),
            .demo(text, [text.contains("Olą") ? "Ola" : "Tomek"], day: Self.monday),
        ])
        #expect(found.count == 2, "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// What was put aside before the matter's latest mention was said does not put that mention aside.
    @Test func onlyWhatWasSaidLaterPutsAside() throws {
        let found = try ActionMattersTests.cards([
            .said("Raport wyślę nie Tomkowi, tylko Oli."), .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
            .mail("Wyślę ofertę Oli.", ["Ola"]),
        ])
        #expect(found == [.asking(["Tomek"]), .asking(["Ola"])])
    }

    /// A day Lintel only suggests was not said: it makes no second matter.
    @Test func aSuggestedDayIsNoOtherDay() throws {
        let found = try ActionMattersTests.cards([
            .task("Przypiszę eksport Tomkowi do końca tygodnia.", ["Tomek"], day: ("2026-12-11", "do końca tygodnia")),
            .task("Przypiszę eksport Tomkowi do poniedziałku.", ["Tomek"], day: ("2026-12-14", "do poniedziałku")),
        ])
        #expect(found.map(\.people) == [["Tomek"]], "\(found)")
        #expect(found.first?.asks == true, "\(found)")
    }
}
