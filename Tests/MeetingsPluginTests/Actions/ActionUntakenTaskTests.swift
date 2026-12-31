import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A ticket the writer gives to whoever says its quote is ready only where the quote itself has their promise and
/// gives the task to nobody else (LIN-54). Marta is the user. No name or sentence is real.
struct ActionUntakenTaskTests {
    private typealias Fixture = PipelineFixtures

    private static let speakers: [MeetingDocument.Speaker] = [
        .init(id: 1, label: "Marta", isSelf: true, channel: .mic),
        .init(id: 2, label: "Tomek", isSelf: false, channel: .system),
        .init(id: 3, label: "Ewa", isSelf: false, channel: .system),
    ]
    private static let targets = [Fixture.jira, Fixture.hubspot]

    /// Four lines in the language of `line`; `english` says it where the guess from the line would not.
    private static func before(_ line: String, english: Bool? = nil) -> [String] {
        let guessed =
            line.contains("I'll") || line.hasPrefix("Sure") || line.hasPrefix("We need") || line.hasPrefix("The ")
        return english ?? guessed
            ? [
                "Hi there, thanks for joining the call.", "The office was quiet this morning and the coffee was fine.",
                "We have a few things to go through before lunch.", "That works for me, the agenda looks short.",
            ]
            : [
                "Cześć, dzięki, że jesteście.", "W biurze było dziś spokojnie, a kawa dobra.",
                "Mamy kilka spraw przed obiadem.", "Pasuje, plan wygląda na krótki.",
            ]
    }

    /// The card of a ticket the writer gives to the one who says `line`, after four lines of somebody else.
    private func card(
        _ line: String, voice: Int64 = 1, assignee: String? = nil, target: String = "jira",
        speakers: [MeetingDocument.Speaker] = speakers, after: [String] = [], trusts: Bool = true,
        english: Bool? = nil
    ) throws -> DetectedAction {
        let label = speakers.first { $0.id == voice }?.label ?? ""
        let task = Fixture.action(
            "task", target, String(line.dropLast()), speaker: label, title: "Zadanie",
            ["assignee": assignee ?? label])
        let other: Int64 = voice == 2 ? 3 : 2
        let lines: [(Int64?, String)] =
            Self.before(line, english: english).map { (other, $0) } + [(voice, line)] + after.map { (other, $0) }
        let document = Fixture.document(lines, speakers: speakers)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: trusts)
        return try #require(try pipeline.detect([Fixture.answer([task])]).actions.first, "\(line)")
    }

    @Test(arguments: [
        "Jutro rano przejrzę logi z serwera.", "Ja się tym zajmę, poprawię formularz.",
        "Założę ticket na ten eksport.", "I'll update the onboarding checklist on Friday.",
        "I'll take it, I'll fix the form.", "I'll file a ticket for the export.",
    ])
    func theSpeakersOwnPromiseStays(_ line: String) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice)
            #expect(card.names("assignee") == [voice == 1 ? "Marta" : "Tomek"], "\(line) \(voice)")
            #expect(card.content.readiness == .ready, "\(line) \(voice)")
        }
    }

    @Test(arguments: [
        // No promise in the quote.
        "Tak, jasne, nie ma sprawy.", "Sure, no problem.", "Trzeba przejrzeć te logi.",
        "Zespół backendu przejrzy te logi.", "We need to check these logs.", "The backend team will check the logs.",
        // The quote speaks of the one who gets it.
        "To progi alertów też na niego wpiszę, niech zrobi po teście.", "Dorzucę ci przydział pokoi.",
        "Olek, toalety idą do ciebie, zakładam ci to.", "I'll put it on you.", "I'll write you up a task for it.",
        "I'll add it to her list.",
    ])
    func anythingElseAsksWithNobodyPutForward(_ line: String) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice)
            #expect(card.names("assignee") == [] && card.content.readiness == .needsYou, "\(line) \(voice)")
            #expect(card.content.flags.suggestedPeople == nil, "\(line) \(voice)")
            #expect(card.content.flags.offeredPeople == nil, "\(line) \(voice)")
            #expect(card.content.flags.suggestedOwnerID == nil, "\(line) \(voice)")
        }
    }

    /// A noun that ends like a verb, a pronoun alone, or words that only ask or say are no promise.
    @Test(arguments: [
        ("Trzeba przejrzeć ofertę.", false), ("Zespół backendu przejrzy umowę.", false),
        ("Musimy dostać zgodę od klienta.", false), ("Ktoś powinien odświeżyć stronę.", false),
        ("Trzeba zrobić poprawkę w raporcie.", false), ("Musimy zamówić naprawę.", false),
        ("Przypomnij mi, kto pilnuje faktur.", false), ("Dajcie mi znać po testach.", false),
        ("Zakładam, że backend to sprawdzi.", false), ("Będę na urlopie, backend to sprawdzi.", false),
        ("Dostałem maila, że backend to naprawi.", false),
        ("I think we need to check these logs.", true), ("My guess is the cache needs a reset.", true),
        ("Remind me who owns the billing export.", true), ("Somebody should remind me about the invoice.", true),
        ("We should update the pricing page, in my opinion.", true),
        ("Let me know when the logs are checked.", true), ("I can see the logs are broken.", true),
        ("I can't look at the report this week.", true), ("Give me a second, the backend team owns this.", true),
    ])
    func wordsThatOnlyLookLikeAPromiseAsk(_ line: String, english: Bool) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice, english: english)
            #expect(card.names("assignee") == [] && card.content.readiness == .needsYou, "\(line) \(voice)")
        }
    }

    @Test(arguments: [
        ("Przygotuję ofertę do piątku.", false), ("Jutro wyślę umowę do klienta.", false),
        ("Zamówię nowe monitory w przyszłym tygodniu.", false), ("Potwierdzę termin z dostawcą.", false),
        ("Będę to sprawdzał w poniedziałek.", false),
        ("I'll send the contract tomorrow.", true), ("I will prepare the offer by Friday.", true),
        ("Let me check the invoices this afternoon.", true), ("I'm going to order the new monitors.", true),
        ("I can take the billing export.", true), ("Assign it to me.", true),
        // The negation stands after the verb or in the sentence before.
        ("Wyślę to jutro, nie ma sprawy.", false),
        ("Eksport nie działa od wczoraj. Naprawię to jutro.", false),
        ("The export is not working since Monday. I'll fix it tomorrow.", true),
        ("Wezmę ten eksport na siebie.", false), ("Dostałam zapytanie o kalendarze.", false),
        // For a stranger, but no ticket is filed.
        ("Przygotuję ofertę dla Priyanki.", false), ("I'll prepare the offer for Priyanka.", true),
    ])
    func anOrdinaryPromiseStays(_ line: String, english: Bool) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice, english: english)
            #expect(card.names("assignee") == [voice == 1 ? "Marta" : "Tomek"], "\(line) \(voice)")
            #expect(card.content.readiness == .ready, "\(line) \(voice)")
        }
    }

    private func expectAsks(_ line: String, english: Bool) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice, english: english)
            #expect(card.names("assignee") == [], "\(line) \(voice)")
            #expect(card.content.readiness == .needsYou, "\(line) \(voice)")
        }
    }

    private func expectStays(_ line: String, english: Bool) throws {
        for voice: Int64 in [1, 2] {
            let card = try card(line, voice: voice, english: english)
            #expect(card.names("assignee") == [voice == 1 ? "Marta" : "Tomek"], "\(line) \(voice)")
            #expect(card.content.readiness == .ready, "\(line) \(voice)")
        }
    }

    /// Who speaks of themselves before the comma may be refusing, so "I'll" after it does not start afresh.
    @Test(arguments: [
        "I can't take it this week, I'll put the backend team on it.",
        "It's not my area, I'll send it to the backend team.",
        "That's not mine, I'll open a ticket for the backend team.",
        "I'm not sure I can take it, I'll check my calendar.",
        "It's not for me, I'll send it to the backend team.",
        "I'm not taking it, I'll forward it to the backend team.",
        // The team refuses, or nobody is named.
        "That's not ours, I'll open a ticket for the backend team.",
        "We can't take it this week, I'll put the backend team on it.",
        "It's not our area, I'll send it to the backend team.",
        "It's not for us, I'll forward it to the backend team.",
        "Can't do this one, I'll send it to the backend team.",
        "Cannot take that, I'll send it to the backend team.",
        "Won't work for me, I'll send it to the backend team.",
        "Won't have time, I'll put the backend team on it.",
        "Yeah, can't do this one, I'll send it to the backend team.",
        "Sorry can't do this one, I'll send it to the backend team.",
        "So can't take it, I'll send it to the backend team.",
        "No, won't have time, I'll put the backend team on it.",
        "Don't have time this week, I'll put the backend team on it.",
        "Can not do this one, I'll send it to the backend team.",
        "Not today, I'll put the backend team on it.",
        "It's a busy week, can't do this one, I'll send it to the backend team.",
        // The accepted cost.
        "I haven't started yet, I'll finish it by Friday.", "We're not ready yet, I'll send it tomorrow.",
        "Not today, I'll send it tomorrow.", "Don't have the numbers yet, I'll send them tomorrow.",
    ])
    func whoRefusesBeforeTheCommaAsks(_ line: String) throws {
        try expectAsks(line, english: true)
    }

    @Test(arguments: [
        "Kate will not be there, I'll file the ticket.", "Not a problem, I'll send it tomorrow.",
        "Don't worry, I'll fix it today.", "Yeah, not a problem, I'll send it tomorrow.",
        "Oh don't worry about that, I'll fix it today.", "Kate can't come, I'll file the ticket.",
        "The export can't read old files, I'll fix it today.",
        // The "I" of the sentence before is none of this one.
        "I was away. Nothing is broken, I'll send it tomorrow.",
    ])
    func aFlatPromiseAfterSomebodyElsesNoStays(_ line: String) throws {
        try expectStays(line, english: true)
    }

    @Test(arguments: [
        // Finishing.
        "Skończę slajdy do piątku.", "Dokańczam raport z testów.",
        // Ordering and buying.
        "Domówię brakujące kable.", "Domawiam toner w poniedziałek.",
        "Dokupuję pamięć do serwera.", "Rezerwuję salę na czwartek.", "Opłacam domenę w środę.",
        "Przedłużam certyfikat do piątku.", "W sobotę odnawiam licencje.",
        // Calling and writing back.
        "Dzwonię jutro do dostawcy.", "Przedzwonię do serwisu po obiedzie.", "Po południu obdzwaniam hotele.",
        "Oddzwaniam do klienta o czwartej.", "Odpisuję klientowi jeszcze dzisiaj.",
        // Writing and reading.
        "Opisuję to dzisiaj w dokumentacji.", "Spisuję ustalenia po spotkaniu.",
        "Dokumentuję nowy proces w piątek.", "Przeczytam umowę przed piątkiem.", "Doczytam regulamin wieczorem.",
        "Przetłumaczę instrukcję na angielski.", "Skoryguję błędy w raporcie.", "Publikuję artykuł w poniedziałek.",
        // Counting.
        "Obliczę koszt wyjazdu.", "Obliczam marżę na jutro.", "Wyliczę budżet do środy.",
        "W tym tygodniu wyliczam stawki.", "Po południu przeliczam faktury.", "Podliczę godziny z marca.",
        "Zliczę zamówienia z lutego.", "W piątek rozliczam delegacje.", "Analizuję wyniki testów.",
        "Weryfikuję dane z eksportu.",
        // Filling in.
        "Wypełnię wniosek o dostęp.", "Wypełniam ankietę dostawcy.", "Dorzucę wykres do raportu.",
        "Wystawiam fakturę w poniedziałek.", "Jutro zestawiam liczby do raportu.",
        // Building and keeping in order.
        "Zbuduję nową wersję wieczorem.", "Buduję paczkę jeszcze dzisiaj.", "Przebuduję formularz do środy.",
        "Tworzę szablon oferty.", "Przerabiam prezentację na jutro.", "Implementuję eksport w tym sprincie.",
        "Instaluję aktualizacje w nocy.", "Konfiguruję drukarkę po obiedzie.", "Montuję film z wydarzenia.",
        "Nagrywam instrukcję w piątek.", "Ustawiam alerty na serwerze.", "Ustalam termin z dostawcą.",
        "W piątek usuwam stare konta.", "Czyszczę stare logi.", "Porządkuję dysk zespołu.",
        "Sprzątam backlog w środę.", "Jutro wymieniam baterie w czytnikach.", "Drukuję identyfikatory jutro.",
        // Hanging up and choosing.
        "Rozwieszę plakaty w kuchni.", "Ja rozwiesze plakaty w kuchni.",
        "Wybiorę salę na warsztaty.",
    ])
    func polishVerbsOfOnesOwnWorkStay(_ line: String) throws {
        try expectStays(line, english: false)
    }

    @Test(arguments: [
        "I'll complete the audit by Friday.", "I will finish the slides tonight.", "I'll redo the chart.",
        "I will rewrite the intro.", "I'll revise the plan.", "I'll edit the video.", "I'll correct the typos.",
        "I'll proofread the draft.", "I'll translate the manual.", "I'll calculate the totals tonight.",
        "I'll recalculate the budget.", "I will reconcile the accounts.", "I'll measure the latency.",
        "I'll compile the numbers.", "I'll fill in the form.", "I'll submit the report on Monday.",
        "I'll post the update tonight.", "I'll phone the supplier.", "I will ring the venue.",
        "I'll reorder the cables.", "I'll reschedule the demo.", "I'll rebuild the index.",
    ])
    func englishVerbsOfOnesOwnWorkStay(_ line: String) throws {
        try expectStays(line, english: true)
    }

    /// The verb hands the work on, or says too little about who does it.
    @Test(arguments: [
        ("I'll get the numbers tonight.", true), ("I'll have the backend team look at it.", true),
        ("I'll ask the backend team.", true), ("I'll try to fix it.", true), ("I'll talk to the client.", true),
        ("I'll work on the slides.", true), ("I'll bring it to the backend team.", true),
        ("I'll let the backend team handle it.", true), ("I'll make the slides.", true),
        ("Zapytam dostawcę o termin.", false), ("Poproszę backend o logi.", false),
        ("Porozmawiam z klientem.", false), ("Dam znać klientowi.", false), ("Załatwię to z backendem.", false),
        ("Dopilnuję, żeby backend to sprawdził.", false), ("Przekażę to zespołowi backendu.", false),
        ("Przepiszę to na backend.", false), ("Rozpisuję to na zespół.", false),
        // Said to agree or to run the meeting.
        ("Kupuję to, niech backend to zrobi.", false), ("Przejdę do następnego punktu, backend to sprawdzi.", false),
        ("Zakończę na tym, backend to sprawdzi.", false),
    ])
    func aVerbThatHandsTheWorkOnAsks(_ line: String, english: Bool) throws {
        try expectAsks(line, english: english)
    }

    @Test(arguments: [
        "I'm adding it today.", "I'm putting it in.", "I am writing it up.", "I'm just fixing that.",
        "I'm setting it up this afternoon.", "I'm running it tonight.", "I'm filing it now.",
    ])
    func theThingBeingDoneNowStays(_ line: String) throws {
        try expectStays(line, english: true)
    }

    @Test(arguments: [
        "I'm not adding it.", "I am not putting it in.", "I don't think I'm fixing it.",
        // Not a verb of the list.
        "I'm making it.", "I'm getting it.", "I'm asking them.",
        // Nothing is being done right after the verb.
        "I'm following.", "I'm looking forward to it.", "I'm putting the backend team on it.",
        // For a stranger.
        "I'm adding it for Priyanka.",
    ])
    func wordsInTheIngFormThatPromiseNothingAsk(_ line: String) throws {
        try expectAsks(line, english: true)
    }

    @Test(arguments: [
        ("I'll post it for Priyanka.", true), ("I'll submit it for Priyanka.", true),
        ("Dorzucę to dla Priyanki.", false),
    ])
    func theAddedVerbsOfFilingAskForAStranger(_ line: String, english: Bool) throws {
        try expectAsks(line, english: english)
    }

    @Test(arguments: [
        ("Dorzucę to Ewie.", false), ("Wybiorę do tego Ewę.", false), ("Dzwonię z Ewą do dostawcy.", false),
        ("Zbuduję to dla Ewy.", false), ("Domówię to z Ewą.", false),
        ("I'll post it to Ewa.", true), ("I'll submit it to Ewa.", true), ("I'll complete it with Ewa.", true),
        ("I'll redo it for Ewa.", true), ("I'm adding it for Ewa.", true),
    ])
    func anAddedVerbWithSomebodyOfTheMeetingAsks(_ line: String, english: Bool) throws {
        try expectAsks(line, english: english)
    }

    /// The narrow reading has a verb of its list here and the wide one has none: the card asked and goes on asking.
    @Test(arguments: [
        "Dostałem zgłoszenie od klienta, trzeba to naprawić.",
        "Dostałam ticket od klienta, backend musi to sprawdzić.",
        "Trzeba założyć ticket na eksport, ja w tym czasie oddzwonię do klienta.",
        "Odpowiem krótko: trzeba przejrzeć te logi.",
    ])
    func nothingThatAskedStandsReady(_ line: String) throws {
        try expectAsks(line, english: false)
    }

    /// "Dostałam" takes something up only in a quote of one clause that states no need.
    @Test(arguments: [
        "Dostałem od klienta raport, trzeba go poprawić.", "Dostałam ten raport i trzeba go poprawić.",
        "Dostałem raport który musi wyjść dzisiaj.", "Dostałam fakturę którą powinien sprawdzić backend.",
        "Dostałem raport do którego należy wrócić.", "Dostałam sygnał że eksport nie działa.",
        "Dostałam zapytanie, backend to sprawdzi.",
    ])
    func somethingReceivedThatIsOnlyReportedAsks(_ line: String) throws {
        try expectAsks(line, english: false)
    }

    @Test(arguments: [
        ("To nie ja się tym zajmuję, tylko backend.", false),
        ("Nie sądzę, że to dokończę w tym tygodniu.", false),
        ("W piątek biorę wolne, trzeba przejąć te faktury.", false),
        ("Wezmę urlop w przyszłym tygodniu.", false),
        ("Nie wiem, czy w tym tygodniu będę to sprawdzał.", false),
        // The accepted cost: any "nie" before the verb asks.
        ("Nie ma sprawy, wyślę jutro.", false),
        ("I don't think I can take the billing export.", true),
        ("I'm not sure I can review it this week.", true),
        ("I cannot promise that I'll send it today.", true),
        ("I'm not saying the export will be fixed by me.", true),
        // After a comma only a flat "I'll" or "I will" starts afresh, and only one that is not denied itself.
        ("It's not my area, I can take it.", true), ("It's not done: I'll send it later.", true),
        ("Kate is away, I will not send it.", true),
        ("It's not me, I'll ask the backend team to fix it.", true),
    ])
    func theSpeakerWhoRefusesIsNotPutOnIt(_ line: String, english: Bool) throws {
        try expectAsks(line, english: english)
    }

    /// The comma lets the promise through; its condition still asks, whoever stays on the card.
    @Test func aFlatPromiseOnAConditionStillAsks() throws {
        for voice: Int64 in [1, 2] {
            let card = try card("I'm not sure, I'll take it if nobody else does.", voice: voice, english: true)
            #expect(card.content.readiness == .needsYou, "\(voice)")
        }
    }

    @Test(arguments: [
        ("I'll log one for Priyanka.", true), ("I'll log one for Acme.", true),
        ("I'll file a ticket for Priyanka.", true), ("I'll open a bug for the export for Priyanka.", true),
        ("I will raise it for Priyanka.", true), ("Let me create one for Priyanka.", true),
        ("I'll add a task for Priyanka.", true),
        ("Założę ticket dla Priyanki.", false), ("Dodam zadanie dla Priyanki.", false),
        ("Wpiszę to dla Priyanki.", false), ("Zgłoszę to dla Priyanki.", false),
        ("Zakładam ticket na eksport dla Priyanki.", false),
    ])
    func aTicketFiledForAStrangerAsks(_ line: String, english: Bool) throws {
        try expectAsks(line, english: english)
    }

    @Test func somebodyElseNamedInTheQuoteAsks() throws {
        let card = try card("Przygotuję to z Ewą do piątku.")
        #expect(card.names("assignee") == [] && card.content.readiness == .needsYou)
    }

    /// Words the older hand-off rule already asks about: they go on asking, as before.
    @Test(arguments: ["Założę zadanie i przypiszę je tobie.", "I'll file it and assign it to you."])
    func aHandOffToTheListenerStillAsks(_ line: String) throws {
        let card = try card(line)
        #expect(card.names("assignee") == [] && card.content.readiness == .needsYou, "\(line)")
    }

    @Test func otherAppsAndWritersAreAsBefore() throws {
        #expect(try card("Tak, jasne, nie ma sprawy.", target: "hubspot").names("assignee") == ["Marta"])
        #expect(try card("Tak, jasne, nie ma sprawy.", trusts: false).names("assignee") == ["Marta"])
    }

    /// The writer took the surname from the labels: beside a voice with no name it says no more than the first name.
    @Test(arguments: [("Marek Nowak", "Marek Nowak"), ("Marek N.", "Marek N."), ("Nick Ford", "Nick Ford")])
    func aSurnameNobodySaidIsNoSurname(_ assignee: String, _ label: String) throws {
        let speakers: [MeetingDocument.Speaker] = [
            .init(id: 1, label: "Marta", isSelf: true, channel: .mic),
            .init(id: 2, label: "Mówca 1", isSelf: false, channel: .system),
            .init(id: 3, label: label, isSelf: false, channel: .system),
        ]
        let english = label.hasPrefix("Nick")
        let line = english ? "I'll ask Nick to write the report." : "Poproszę Marka o raport."
        let asked = try card(line, voice: 3, assignee: assignee, speakers: speakers)
        #expect(asked.names("assignee") == [] && asked.content.readiness == .needsYou, "\(assignee)")
        #expect(asked.content.flags.suggestedPeople == nil && asked.content.flags.offeredPeople == nil)
        // The named voice's own promise that says no name keeps the name.
        let own = english ? "I'll write the report by Friday." : "Przygotuję raport do piątku."
        #expect(try card(own, voice: 3, assignee: assignee, speakers: speakers).names("assignee") == [label])
        // Once the surname is said, the full name is the writer's claim as before.
        let surname = english ? "Ford will see it too." : "Nowak też to zobaczy."
        let said = assignee.hasSuffix(".") ? "Marek N. też to zobaczy." : surname
        let borne = try card(own, voice: 3, assignee: assignee, speakers: speakers, after: [said])
        #expect(borne.names("assignee") == [label], "\(said)")
    }
}
