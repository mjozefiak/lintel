import Foundation
import Testing

@testable import MeetingsPlugin

/// The date tables of `scripts/actions-eval/test_actions_eval.py` (`DateTests`), ported one test per Python case, plus
/// the two weekday-arithmetic examples of the spike (§4.1–4.2) and the injected time zone of the `Date` initializer.
@Suite struct ActionDateResolverTests {
    private let wednesday = ActionTestFixtures.day(2026, 11, 18)

    private func resolve(_ phrase: String, _ base: ActionDay) -> Set<ActionDay> {
        ActionDateResolver(meetingDay: base).resolve(phrase)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionTestFixtures.day(year, month, day)
    }

    /// Python `DateTests.test_relative_words`.
    @Test func relativeWords() {
        #expect(resolve("do jutra", wednesday) == [day(2026, 11, 19)])
        #expect(resolve("pojutrze", day(2026, 11, 23)) == [day(2026, 11, 25)])
        #expect(resolve("dziś wieczorem", wednesday) == [wednesday])
        #expect(resolve("by end of day", wednesday) == [wednesday])
    }

    /// Python `DateTests.test_weekdays`.
    @Test func weekdays() {
        #expect(resolve("do piątku", wednesday) == [day(2026, 11, 20)])
        #expect(resolve("w przyszły wtorek", wednesday) == [day(2026, 11, 24), day(2026, 12, 1)])
        #expect(resolve("next Friday", wednesday) == [day(2026, 11, 20), day(2026, 11, 27)])
        #expect(resolve("środowe demo", day(2026, 11, 26)) == [day(2026, 12, 2)])
        #expect(resolve("środowisko testowe", wednesday) == [])
    }

    /// Python `DateTests.test_explicit_days`.
    @Test func explicitDays() {
        #expect(resolve("na trzeciego grudnia", day(2026, 11, 23)) == [day(2026, 12, 3)])
        #expect(resolve("termin trzydziesty listopada", day(2026, 11, 25)) == [day(2026, 11, 30)])
        #expect(resolve("for December first at ten", day(2026, 11, 23)) == [day(2026, 12, 1)])
        #expect(resolve("do 1.12", day(2026, 11, 23)) == [day(2026, 12, 1)])
    }

    /// Python `DateTests.test_weekday_in_a_later_week`.
    @Test func weekdayInALaterWeek() {
        let tuesday = day(2026, 11, 24)
        #expect(resolve("za dwa tygodnie w poniedziałek", tuesday).contains(day(2026, 12, 7)))
        #expect(resolve("za tydzień w środę", tuesday).contains(day(2026, 12, 2)))
        #expect(
            resolve("two weeks from now on Monday", tuesday).union(resolve("in two weeks on Monday", tuesday))
                .contains(day(2026, 12, 7)))
    }

    /// Python `DateTests.test_end_of_week`.
    @Test func endOfWeek() {
        #expect(resolve("do końca tygodnia", day(2026, 11, 23)) == [day(2026, 11, 27), day(2026, 11, 29)])
    }

    /// The end of next week is as open as the end of this one: its Friday or its Sunday, whatever day the meeting is.
    @Test func endOfNextWeek() {
        let expected: Set = [day(2026, 12, 4), day(2026, 12, 6)]
        for base in [day(2026, 11, 23), day(2026, 11, 27), day(2026, 11, 29)] {
            for phrase in [
                "do końca przyszłego tygodnia", "do końca następnego tygodnia", "by the end of next week",
                "end of the following week",
            ] {
                #expect(resolve(phrase, base) == expected, "\(phrase), \(base)")
            }
        }
        #expect(resolve("do końca przyszłego miesiąca", day(2026, 11, 23)) == [])
    }

    /// "Dziesiąty grudnia, osiemnasta" is one day and an hour. Two days said as days stay two.
    @Test func anHourAfterADateIsNoSecondDay() {
        let base = day(2026, 11, 30)
        for phrase in [
            "dziesiąty grudnia, osiemnasta", "dziesiątego grudnia osiemnasta trzydzieści",
            "dziesiątego grudnia, dwudziesta pierwsza",
        ] {
            #expect(resolve(phrase, base) == [day(2026, 12, 10)], "\(phrase)")
        }
        #expect(ActionDateResolver.clock("dziesiąty grudnia, osiemnasta") == [18 * 60])
        for phrase in ["grudnia trzeciego lub czwartego", "December third or fourth"] {
            #expect(resolve(phrase, base) == [day(2026, 12, 3), day(2026, 12, 4)], "\(phrase)")
        }
        #expect(resolve("December twenty first", base) == [day(2026, 12, 21)])
    }

    /// Spike §4.1: "w przyszły wtorek" on a Wednesday has two readings; a Friday said on a Wednesday has one.
    @Test func weekdayArithmeticOfTheSpike() {
        #expect(
            resolve("Zrobię nam retro w przyszły wtorek o czternastej", wednesday) == [
                day(2026, 11, 24), day(2026, 12, 1),
            ])
        #expect(resolve("wyślę zarządowi raport w piątek", day(2026, 11, 25)) == [day(2026, 11, 27)])
    }

    /// Spike §4.2: "za dwa tygodnie w poniedziałek" has three readings, so the guard cannot pick one.
    @Test func aPhraseWithMoreThanOneReadingStaysAmbiguous() {
        let readings = resolve("wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek", day(2026, 11, 24))
        #expect(readings == [day(2026, 11, 30), day(2026, 12, 7), day(2026, 12, 8)])
    }

    /// Each day that is said counts, and a word that moves or denies a day leaves it open.
    @Test func qualifiersAreNotDropped() {
        let tomorrow = day(2026, 11, 19)
        let dayAfter = day(2026, 11, 20)
        for phrase in [
            "tomorrow or the day after tomorrow", "the day after tomorrow or tomorrow", "tomorrow or the day after",
            "jutro lub pojutrze", "jutro albo dzień później",
        ] {
            #expect(resolve(phrase, wednesday) == [tomorrow, dayAfter], "\(phrase)")
        }
        #expect(resolve("the day after tomorrow", wednesday) == [dayAfter])
        #expect(resolve("today or tomorrow", wednesday) == [wednesday, tomorrow])
        #expect(resolve("Friday or Monday", wednesday) == [dayAfter, day(2026, 11, 23)])
        for phrase in [
            "after Friday", "before tomorrow", "po piątku", "przed 3 grudnia", "before December 3rd", "nie w piątek",
            "not on Friday", "every Friday", "co poniedziałek", "last Friday", "w zeszły piątek",
            "the Friday after next",
            "first Friday of December", "w pierwszy poniedziałek grudnia", "the day after Friday",
            "in three weeks on Monday",
            "za trzy tygodnie w piątek", "three weeks from Friday", "za rok 3 grudnia",
        ] {
            #expect(resolve(phrase, wednesday) == [], "\(phrase)")
        }
    }

    /// The year that is said wins over the nearest one.
    @Test func anExplicitYearWins() {
        for phrase in [
            "3 December 2027", "December 3rd, 2027", "December 3 2027", "the third of December 2027", "3 grudnia 2027",
            "trzeciego grudnia 2027 roku", "trzeciego grudnia przyszłego roku", "December 3rd next year", "3.12.2027",
            "trzeciego grudnia dwa tysiące dwudziestego siódmego", "December third, twenty twenty-seven",
            "December third two thousand twenty seven", "2027-12-03",
        ] {
            #expect(resolve(phrase, wednesday) == [day(2027, 12, 3)], "\(phrase)")
        }
        #expect(resolve("3 December 2026", wednesday) == [day(2026, 12, 3)])
        #expect(resolve("3 grudnia tego roku", wednesday) == [day(2026, 12, 3)])
        #expect(resolve("29 lutego 2027", wednesday) == [])
        // Not a year near the meeting, so nothing says which year it is.
        #expect(resolve("2000 osób 3 grudnia", wednesday) == [])
    }

    /// Several days of one month are several days.
    @Test func daysOfOneMonth() {
        let third = day(2026, 12, 3)
        for phrase in ["3 or 5 December", "December 3 or 5", "3 lub 5 grudnia", "od trzeciego do piątego grudnia"] {
            #expect(resolve(phrase, wednesday) == [third, day(2026, 12, 5)], "\(phrase)")
        }
        #expect(resolve("1.12 3.12", wednesday) == [day(2026, 12, 1), third])
        #expect(resolve("3rd of December", wednesday) == [third])
        #expect(resolve("3 December 10 am", wednesday) == [third])
        #expect(resolve("trzeciego grudnia o dziewiątej", wednesday) == [third])
        #expect(resolve("December twenty first", wednesday) == [day(2026, 12, 21)])
    }

    /// The meeting's local day comes from the injected time zone, never from the process's.
    @Test func theMeetingDayUsesTheInjectedTimeZone() {
        let instant = Date(timeIntervalSince1970: 1_794_967_200)  // 2026-11-18 02:00 UTC
        let utc = ActionDateResolver(meetingDate: instant, timeZone: TimeZone(identifier: "UTC") ?? .current)
        #expect(utc.meetingDay == day(2026, 11, 18))
        let newYork = ActionDateResolver(
            meetingDate: instant, timeZone: TimeZone(identifier: "America/New_York") ?? .current)
        #expect(newYork.meetingDay == day(2026, 11, 17))
    }

    // MARK: Days

    @Test func onlyRealDaysExist() {
        #expect(ActionDay(year: 0, month: 12, day: 1) == nil)
        #expect(ActionDay(year: 10_000, month: 1, day: 1) == nil)
        #expect(ActionDay(year: .max, month: .min, day: .max) == nil)
        #expect(ActionDay(year: 2026, month: 2, day: 29) == nil)
        #expect(ActionDay(year: 2028, month: 2, day: 29) != nil)
        #expect(ActionDay(year: 1900, month: 2, day: 29) == nil)
        #expect(ActionDay(year: 2000, month: 2, day: 29) != nil)
        #expect(ActionDay(serial: .max) == day(9999, 12, 31))
        #expect(ActionDay(serial: .min) == day(1, 1, 1))
        #expect(day(9999, 12, 31).adding(days: 40) == day(9999, 12, 31))
        // Past what an `Int` holds, on both sides of the algorithm's own zero.
        #expect(day(2026, 11, 18).adding(days: .max) == day(9999, 12, 31))
        #expect(day(2026, 11, 18).adding(days: .min) == day(1, 1, 1))
        #expect(day(1, 1, 1).adding(days: .min) == day(1, 1, 1))
        #expect(day(1, 1, 1).adding(days: .max) == day(9999, 12, 31))
        #expect(day(2026, 12, 31).adding(days: 1) == day(2027, 1, 1))
        #expect(day(2028, 2, 28).adding(days: 1) == day(2028, 2, 29))
    }

    @Test func explicitDatesMustExist() {
        #expect(resolve("1.12.0000", wednesday) == [])
        #expect(resolve("30.02.2027", wednesday) == [])
        #expect(resolve("1.12.2026", wednesday) == [day(2026, 12, 1)])
        #expect(resolve("2026-11-24", wednesday) == [day(2026, 11, 24)])
        #expect(resolve("do 2026-11-24.", wednesday) == [day(2026, 11, 24)])
        #expect(resolve("2026-02-30", wednesday) == [])
        #expect(resolve("٣ grudnia", wednesday) == [day(2026, 12, 3)])
    }

    /// A day up to 31 days back is this year's; an older one is next year's.
    @Test func theYearTurns() {
        #expect(resolve("3 stycznia", day(2026, 12, 28)) == [day(2027, 1, 3)])
        #expect(resolve("28 grudnia", day(2027, 1, 4)) == [day(2027, 12, 28)])
        #expect(resolve("18 października", wednesday) == [day(2026, 10, 18)])
        #expect(resolve("17 października", wednesday) == [day(2027, 10, 17)])
        #expect(resolve("29 lutego", day(2027, 11, 18)) == [day(2028, 2, 29)])
        #expect(resolve("do końca miesiąca", day(2028, 2, 3)) == [day(2028, 2, 29)])
    }

    // MARK: Times

    /// Minutes after midnight the phrase can mean.
    static let clockPhrases: [(String, [Int])] = [
        ("o czternastej", [840]), ("o dwudziestej pierwszej trzydzieści", [1290]), ("14:30", [870]), ("14.30", [870]),
        ("09:00", [540]), ("w południe", [720]), ("at noon", [720]), ("3 pm", [900]), ("3pm", [900]),
        ("at 3:30 p.m.", [930]), ("o trzeciej po południu", [900]), ("o dziewiątej rano", [540]),
        ("o ósmej wieczorem", [1200]), ("at ten thirty in the morning", [630]), ("wpół do trzeciej", [150, 870]),
        ("half past ten", [630, 1350]), ("kwadrans po trzeciej", [195, 915]), ("za kwadrans czwarta", [225, 945]),
        ("quarter to four", [225, 945]), ("za pięć dziesiąta", [595, 1315]), ("ten to four", [230, 950]),
        ("na dziesiątą trzydzieści", [630, 1350]), ("o dwunastej wieczorem", [0, 720]), ("o 9", [540, 1260]),
        ("od dziewiątej do dwunastej", [540, 1260]), ("od 14 do 15", [840]), ("ten o'clock", [600, 1320]),
        ("o trzeciej, czyli 15:00", [900]),
        // "Am" and "pm" belong to the hour before them, also when it is written with a zero.
        ("09:00 pm", [1260]), ("09:00 p.m.", [1260]), ("at 09:30pm", [1290]), ("09:00 am", [540]), ("12 am", [0]),
        ("12:30 pm", [750]), ("from 9 am to 2 pm", [540]), ("from 1 pm to 3 pm", [780]), ("around 3 pm", [900]),
    ]

    @Test(arguments: clockPhrases)
    func aClockPhrase(_ phrase: String, _ minutes: [Int]) {
        #expect(ActionDateResolver.clock(phrase).sorted() == minutes, "\(phrase)")
    }

    /// No time, several times and times no clock shows.
    @Test(arguments: [
        "w piątek", "w czwartek", "w ten piątek", "o 25", "25:00", "14:75", "o dziesiątej albo o jedenastej",
        "14:00 16:00",
        "dwadzieścia pięć osób", "", "drugi etap", "do południa", "one ticket", "300",
        // What contradicts itself, and what is only a limit or a denial.
        "14:00 rano", "14:00 am", "00:30 pm", "po czternastej", "before 3 pm", "after 14:00", "nie o 14", "not at 3 pm",
        "o 14 albo o 15",
    ])
    func noClockPhrase(_ phrase: String) {
        #expect(ActionDateResolver.clock(phrase).isEmpty, "\(phrase)")
    }

    // MARK: Corpus

    struct GoldDate: Sendable, CustomTestStringConvertible {
        var id: String
        var meeting: String
        var evidence: String
        var days: [String]
        var testDescription: String { id }
    }

    /// Python `CorpusTests.test_gold_dates_follow_from_the_transcript`: every gold date of the spike corpus is one the
    /// resolver reads from its evidence.
    @Test(arguments: goldDates)
    func goldDatesFollowFromTheTranscript(_ gold: GoldDate) throws {
        func parsed(_ text: String) throws -> ActionDay {
            let fields = text.split(separator: "-").compactMap { Int($0) }
            return try #require(ActionDay(year: fields[0], month: fields[1], day: fields[2]))
        }
        let readings = resolve(gold.evidence, try parsed(gold.meeting))
        #expect(!readings.isDisjoint(with: try gold.days.map(parsed)))
    }

    static let goldDates = [
        GoldDate(
            id: "en01-product a1", meeting: "2026-11-18",
            evidence: "Sam, could you file a ticket for that and give it to Leo? Ideally done by next Friday. . "
                + "Sure, I'll file the dark mode contrast ticket for Leo, due next Friday.",
            days: ["2026-11-20", "2026-11-27"]),
        GoldDate(
            id: "en01-product a2", meeting: "2026-11-18",
            evidence: "Also, I'll email Grace at Northwind the beta build link tomorrow. She's our design "
                + "partner for this release.",
            days: ["2026-11-19"]),
        GoldDate(
            id: "en02-client a1", meeting: "2026-11-23",
            evidence: "That's closer to what we can do. Can you send it over in writing? . Yes, I'll send you "
                + "the revised quote by end of day.",
            days: ["2026-11-23"]),
        GoldDate(
            id: "en02-client a2", meeting: "2026-11-23",
            evidence: "Understood. If legal signs off by Wednesday, I'll schedule the kickoff for December "
                + "first at ten, with you and Ivy. . That timing works if they sign off.",
            days: ["2026-12-01"]),
        GoldDate(
            id: "en04-in-person a1", meeting: "2026-11-25",
            evidence: "I'll put the design review on the calendar for Monday at two, with Nora and Tim.",
            days: ["2026-11-30"]),
        GoldDate(
            id: "en04-in-person a2", meeting: "2026-11-25",
            evidence: "Also, can you send the budget sheet to finance? They're waiting for it. . Yeah, I'll "
                + "send it to Omar tomorrow.",
            days: ["2026-11-26"]),
        GoldDate(
            id: "pl01-sprint a1", meeting: "2026-11-18",
            evidence: "Marta, możesz założyć na to ticket? I najlepiej dać go Oli, bo ona już w tym siedzi. . "
                + "Jasne, założę ticket na eksport CSV z polskimi znakami i przypiszę Oli. Termin do "
                + "piątku, bo w poniedziałek wychodzi wydanie.",
            days: ["2026-11-20"]),
        GoldDate(
            id: "pl01-sprint a2", meeting: "2026-11-18",
            evidence: "Zrobię nam retro w przyszły wtorek o czternastej, wyślę zaproszenie wam obojgu. Godzina "
                + "wystarczy.",
            days: ["2026-11-24"]),
        GoldDate(
            id: "pl02-sales a1", meeting: "2026-11-19",
            evidence: "Dwanaście procent brzmi dobrze. Proszę to przesłać na piśmie, żebym mogła pokazać "
                + "zarządowi. . Oczywiście. Wyślę pani ofertę z rabatem dwanaście procent na czterdzieści "
                + "pięć stanowisk do jutra.",
            days: ["2026-11-20"]),
        GoldDate(
            id: "pl03-one-on-one a1", meeting: "2026-11-17",
            evidence: "Właśnie, możesz mi wysłać te swoje notatki z konferencji? Chcę je dołączyć do raportu. . "
                + "Jasne, wyślę ci je dziś wieczorem.",
            days: ["2026-11-17"]),
        GoldDate(
            id: "pl04-dates a1", meeting: "2026-11-23",
            evidence: "Dobrze. Umówię nas z dostawcą na pojutrze, na dziesiątą trzydzieści. Robert, będziesz? . "
                + "Będę. . Nie, zostajemy przy środzie, dostawca w piątek nie może. Ty nie musisz być, "
                + "Zosiu.",
            days: ["2026-11-25"]),
        GoldDate(
            id: "pl04-dates a2", meeting: "2026-11-23",
            evidence: "Kasia, jeszcze jedno: wyślij proszę Halinie z księgowości zestawienie faktur za "
                + "październik do końca tygodnia, bo zamykają miesiąc. . Dobra, wyślę Halinie do końca "
                + "tygodnia.",
            days: ["2026-11-27", "2026-11-29"]),
        GoldDate(
            id: "pl04-dates a3", meeting: "2026-11-23",
            evidence: "Wpiszę przegląd kwartalny na trzeciego grudnia o dziewiątej, dla całej naszej trójki.",
            days: ["2026-12-03"]),
        GoldDate(
            id: "pl05-triage a1", meeting: "2026-11-19",
            evidence: "Najgorszy jest crash na iOS w wersji 17.4. Dotyka około trzech procent użytkowników, "
                + "wszystko przy otwieraniu koszyka. . To jest priorytet wysoki. Zakładam ticket na crash "
                + "koszyka na iOS 17.4 i daję go Igorowi. Igor, do wtorku? . Do wtorku zdążę.",
            days: ["2026-11-24"]),
        GoldDate(
            id: "pl06-recruiting a1", meeting: "2026-11-17",
            evidence: "To umówię rozmowę z panem Kowalem na piątek o jedenastej. Ty też będziesz, prawda? . "
                + "Tak, wpisz mnie. Jego mail to adam.kowal@przyklad.pl, jakbyś potrzebowała.",
            days: ["2026-11-20"]),
        GoldDate(
            id: "pl07-in-person a1", meeting: "2026-11-24",
            evidence: "Słuchaj, potrzebuję tych makiet ekranu logowania, klient pyta. . Iwona, wyślę ci je "
                + "jutro rano, muszę jeszcze poprawić dwa ekrany.",
            days: ["2026-11-25"]),
        GoldDate(
            id: "pl07-in-person a2", meeting: "2026-11-24",
            evidence: "Zarezerwuję salę na warsztat w poniedziałek od dziewiątej do dwunastej.",
            days: ["2026-11-30"]),
        GoldDate(
            id: "pl08-status a1", meeting: "2026-11-25",
            evidence: "Głównie środowisko testowe, chodziło całe noce. Łukasz, wyślesz zarządowi raport z "
                + "kosztów chmury? Oni o to pytali. . Tak, wyślę zarządowi raport w piątek.",
            days: ["2026-11-27"]),
        GoldDate(
            id: "pl08-status a2", meeting: "2026-11-25",
            evidence: "Dobra, zakładam ticket na odnowienie certyfikatu SSL na stagingu, przypisuję Wiktorowi, "
                + "termin trzydziesty listopada. . Przyjąłem.",
            days: ["2026-11-30"]),
        GoldDate(
            id: "pl08-status a3", meeting: "2026-11-25",
            evidence: "Umówię spotkanie z zespołem mobilnym w czwartek, a nie, przepraszam, w piątek o "
                + "trzynastej. W czwartek mam audyt.",
            days: ["2026-11-27"]),
        GoldDate(
            id: "pl09-support a1", meeting: "2026-11-16",
            evidence: "Rozumiem. Prześlę panu instrukcję ręcznego resetu hasła jeszcze dziś, na adres z umowy.",
            days: ["2026-11-16"]),
        GoldDate(
            id: "pl09-support a3", meeting: "2026-11-16",
            evidence: "Trudno. To zadzwońmy w czwartek o szesnastej i sprawdzimy, czy logowanie działa. . "
                + "Dobrze, czwartek szesnasta, zadzwonię do pana.",
            days: ["2026-11-19"]),
        GoldDate(
            id: "pl10-listener a1", meeting: "2026-11-26",
            evidence: "Filip, zaproś proszę Kamila na środowe demo o piętnastej, on robił integrację z "
                + "płatnościami. . Ok, wyślę mu zaproszenie.",
            days: ["2026-12-02"]),
        GoldDate(
            id: "pl11-long-roadmap a2", meeting: "2026-11-20",
            evidence: "Marek wyślesz jej tę roadmapę bo ja w poniedziałek mam cały dzień warsztaty . dobra "
                + "wyślę Beacie roadmapę w poniedziałek . i jeszcze o Beacie słyszałem że ona w "
                + "poniedziałek jest na urlopie . aha to wyślę jej roadmapę we wtorek jak wróci",
            days: ["2026-11-24"]),
        GoldDate(
            id: "pl11-long-roadmap a3", meeting: "2026-11-20",
            evidence: "umówię nas z Vortexem na środę dwudziestego piątego o jedenastej Ania ty będziesz "
                + "potrzebna . pasuje mi",
            days: ["2026-11-25"]),
        GoldDate(
            id: "pl12-long-agency a1", meeting: "2026-11-24",
            evidence: "no to umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej . ja ty i "
                + "Weronika jak da radę . Weronika da radę pytałem ją rano",
            days: ["2026-11-26"]),
        GoldDate(
            id: "pl12-long-agency a2", meeting: "2026-11-24",
            evidence: "wyszło czterdzieści dwa tysiące netto za całą kampanię wyślesz mu ją . tak wyślę "
                + "Oskarowi wycenę jutro do południa",
            days: ["2026-11-25"]),
        GoldDate(
            id: "pl12-long-agency a4", meeting: "2026-11-24",
            evidence: "dobra wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek o dziesiątej dla całej "
                + "czwórki",
            days: ["2026-12-07"]),
    ]
}
