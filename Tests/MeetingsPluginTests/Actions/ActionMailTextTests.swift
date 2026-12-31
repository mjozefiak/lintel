import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A detected mail never stands ready without a subject or a text, and a number said in words does not cost it the
/// text (LIN-54). No name or sentence is real.
@Suite(.ownThread) struct ActionMailTextTests {
    private typealias Fixture = PipelineFixtures

    private func card(_ said: [String], _ text: String) throws -> DetectedAction {
        let quote = "Wyślę Oli listę"
        let document = Fixture.document((said + [quote]).map { (Fixture.marta, $0 + ".") })
        let mail = Fixture.action("mail", "google", quote, title: "Lista", ["to": ["Ola"], "text": text])
        return try #require(try Fixture.pipeline(document).detect([Fixture.answer([mail])]).actions.first)
    }

    @Test(arguments: [
        ("Troje jest na diecie", "Na diecie są 3 osoby."),
        ("Trzej przyjdą później", "Później przyjdzie 3 gości."),
        ("Czworga dzieci nie będzie", "Nie będzie 4 dzieci."),
        ("Mieszka na czwartym piętrze", "Adres: 4. piętro."),
        ("Mieszka na czwartym piętrze", "Winda stoi, a na 4. piętrze mieszka pan o kulach."),
        ("Mówię o drugim etapie", "To 2. etap prac."),
        ("Pracujemy nad trzecim rozdziałem", "Mam już 3. rozdział."),
        ("Po piątym zebraniu", "To będzie 5. zebranie."),
        ("Niech podstawią dziesiątkę", "Proszę o pojemność 10 kubików."),
        ("Bierzemy dwie piętnastki", "Zamawiam 15 sztuk."),
        ("Siedzimy w siódemce", "Mamy 7 miejsc."),
        ("Mieszka na dwudziestym pierwszym piętrze", "To 21. piętro."),
    ])
    func aNumberSaidInWordsKeepsTheText(_ said: String, _ text: String) throws {
        let card = try card([said], text)
        #expect(card.value("body") == .longText(text))
        #expect(card.content.readiness == .ready)
    }

    /// Fridays and Thursdays are no numbers, and a number nobody said is still asked about, with the text kept.
    @Test(arguments: [
        ("Spotkamy się w piątek", "Biorę 5 sztuk."),
        ("W piątki nie pracujemy", "Biorę 5 sztuk."),
        ("Do czwartku zdążę", "Biorę 4 sztuki."),
        ("Troje jest na diecie", "Na diecie: 4."),
        ("Mieszka na dwudziestym pierwszym piętrze", "Piętro 20."),
        ("Niech podstawią dziesiątkę", "Proszę o 12 kontenerów."),
        ("Mówię o drugim etapie", "Chodzi o etap 3."),
    ])
    func aNumberNobodySaidIsAskedAbout(_ said: String, _ text: String) throws {
        let card = try card([said], text)
        #expect(card.value("body") == .longText(text))
        #expect(card.content.flags.uncheckedNumbers?.isEmpty == false)
        #expect(card.content.readiness == .needsYou)
    }

    /// Said as a floor or a flat's number, a form confirms no hour, no date, and no number that counts nothing.
    @Test(arguments: [
        "Czekam do 4.", "Czekam do 16.", "Będę przed 4.", "Będę po 16.", "Będę po 4.", "Między 4 a 5 oddzwonię.",
        "Od 4 jestem wolna.", "Około 16 oddzwonię.", "Zadzwonię koło 4.", "W piątek 4 wysyłam.", "Do piątku 4.",
        "W piątek, 16, wysyłam.", "Termin: 16.", "Na 16 będzie gotowe.", "Będę o godzinie 16.", "Będę o 16-tej.",
        "Spotkanie 4-16.", "Termin 4/12.", "Termin 4.1.", "I will send it by 4.", "See you at 4 pm.", "Call me 4 pm.",
        "Call me 4pm.", "Before 16 please.", "Friday 4.", "16 h.", "Będę o 4:00.", "Będę 4 grudnia.",
        "Umawiamy się na 4.", "Do 4 osób przyjdzie.", "Winda na 4. piętrze, przyjdę o 4.",
        "Przyjdę na 4. Potem zadzwonię.", "Na diecie: 4.",
    ])
    func aFloorSaidConfirmsNoHourAndNoDate(_ text: String) throws {
        let said = ["Mieszka na czwartym piętrze", "To jest szesnastka", "Po piątym zebraniu", "Dwunastka też"]
        let card = try card(said, text)
        #expect(card.value("body") == .longText(text))
        #expect(card.content.flags.uncheckedNumbers?.isEmpty == false)
        #expect(card.content.readiness == .needsYou)
    }

    /// A subject can be emptied too (somebody taken off a card takes the title that names them).
    @Test func aMailWithoutASubjectIsNotReady() throws {
        let content = { (title: String) -> NewActionContent? in
            var proposal = ActionGuard.Proposal(
                kind: .mail, quote: "Wyślę Oli listę", speaker: "Marta", title: title, task: nil, sourceIndex: 1,
                target: ConnectorID(rawValue: "google"))
            proposal.to = [ActionPerson(name: "Ola")]
            proposal.description = "Lista w załatwieniu."
            return ActionCardContent.content(
                of: ActionGuard.Guarded(
                    proposal: proposal, speaker: ActionSpeaker(name: "Marta", role: .other), utterance: 1),
                timeZone: Fixture.warsaw)
        }
        #expect(content("Lista")?.readiness == .ready)
        #expect(content("")?.readiness == .needsYou)
    }

    /// The forms read for what was said give a card no day and no hour: those come from their own readers.
    @Test func aFloorSaidIsNoDayAndNoHour() throws {
        let line = "Mieszka na czwartym piętrze, umówię przegląd"
        let document = Fixture.document([(Fixture.marta, line + ".")])
        let event = Fixture.action(
            "event", "google", "umówię przegląd", title: "Przegląd",
            [
                "date_phrase": "na czwartym", "time": "04:00", "time_phrase": "na czwartym",
                "text": "Przegląd o 4:00.",
            ])
        let card = try #require(try Fixture.pipeline(document).detect([Fixture.answer([event])]).actions.first)
        #expect(card.value("when") == .empty)
        #expect(card.value("description") == .longText("Przegląd o 4:00."))
        #expect(card.content.flags.uncheckedNumbers == ["4:00"])
        #expect(card.content.readiness == .needsYou)
    }

    @Test(arguments: ["", "   "])
    func aMailTheWriterLeftWithoutATextAsks(_ text: String) throws {
        let card = try card([], text)
        #expect(card.value("body") == .empty)
        #expect(card.content.readiness == .needsYou)
    }
}
