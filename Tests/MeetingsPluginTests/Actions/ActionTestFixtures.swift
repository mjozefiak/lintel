import Foundation
import Testing

@testable import MeetingsPlugin

/// Synthetic meetings of `scripts/actions-eval/corpus/` used by the ported tables. Every meeting is fictional.
enum ActionTestFixtures {
    static func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        guard let result = ActionDay(year: year, month: month, day: day) else {
            Issue.record("\(year)-\(month)-\(day) is not a day")
            return ActionDay(serial: 0)
        }
        return result
    }

    static func utterance(_ id: Int, _ speaker: String, _ text: String) -> ActionGuard.Utterance {
        ActionGuard.Utterance(id: id, speakerID: speaker.lowercased(), speaker: speaker, text: text)
    }

    static func speaker(_ id: String, _ label: String, isSelf: Bool = false, channel: AudioChannel = .system)
        -> ActionGuard.Speaker
    {
        ActionGuard.Speaker(id: id, label: label, isSelf: isSelf, channel: channel)
    }

    /// `pl01-sprint` (2026-11-18, the user is Marta).
    static func sprint() -> ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakerMode: .diarized,
            speakers: [
                speaker("marta", "Marta", isSelf: true, channel: .mic),
                speaker("tomek", "Tomek"),
                speaker("ola", "Ola"),
            ],
            utterances: [
                utterance(
                    1, "Marta",
                    "Dobra, zaczynamy. Mamy dziś planowanie sprintu, potem szybko przejdziemy przez błędy z zeszłego"
                        + " tygodnia."),
                utterance(
                    2, "Tomek",
                    "Zanim zaczniemy, ten błąd z eksportem CSV dalej wraca. Klienci z polskimi znakami dostają krzaki"
                        + " w pliku."),
                utterance(
                    3, "Ola",
                    "Tak, widziałam to wczoraj. To jest kodowanie, eksport zapisuje w Windows-1250 zamiast UTF-8."),
                utterance(
                    4, "Tomek", "Marta, możesz założyć na to ticket? I najlepiej dać go Oli, bo ona już w tym siedzi."),
                utterance(
                    5, "Marta",
                    "Jasne, założę ticket na eksport CSV z polskimi znakami i przypiszę Oli. Termin do piątku, bo"
                        + " w poniedziałek wychodzi wydanie."),
                utterance(6, "Ola", "Do piątku dam radę."),
                utterance(
                    7, "Tomek",
                    "Druga sprawa: myślałem, czy nie założyć ticketu na migrację frontu do nowego frameworka. Stary już"
                        + " nam ciąży."),
                utterance(8, "Marta", "Nie, nie w tym kwartale. Mamy za mało ludzi, wrócimy do tego w styczniu."),
                utterance(9, "Tomek", "Okej, rozumiem."),
                utterance(
                    10, "Ola",
                    "A klient z Wrocławia pytał o status poprawek. Ja wyślę mu maila z podsumowaniem po spotkaniu."),
                utterance(11, "Marta", "Super, dzięki. To ja w takim razie nie piszę do niego osobno."),
                utterance(12, "Tomek", "Co z retro? Ostatnie przepadło przez wdrożenie."),
                utterance(
                    13, "Marta",
                    "Zrobię nam retro w przyszły wtorek o czternastej, wyślę zaproszenie wam obojgu. Godzina wystarczy."
                ),
                utterance(14, "Ola", "Pasuje mi."),
                utterance(15, "Tomek", "Mi też. To tyle z mojej strony."),
                utterance(16, "Marta", "Dobra, to dziękuję, kończymy."),
            ])
    }

    /// `pl03-one-on-one` (2026-11-17, the user is Ewa).
    static func oneOnOne() -> ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: day(2026, 11, 17),
            speakerMode: .diarized,
            speakers: [
                speaker("ewa", "Ewa", isSelf: true, channel: .mic),
                speaker("michal", "Michał"),
            ],
            utterances: [
                utterance(1, "Ewa", "Cześć Michał, jak minął tydzień?"),
                utterance(
                    2, "Michał",
                    "Intensywnie. Konferencja w Gdańsku była bardzo dobra, sporo notatek przywiozłem."),
                utterance(3, "Ewa", "Super. Ja też coś notowałam z tych prelekcji o płatnościach."),
                utterance(
                    4, "Michał",
                    "Właśnie, możesz mi wysłać te swoje notatki z konferencji? Chcę je dołączyć do raportu."),
                utterance(5, "Ewa", "Jasne, wyślę ci je dziś wieczorem."),
                utterance(6, "Michał", "Dzięki. A co z modułem płatności? Kod jest coraz trudniejszy do utrzymania."),
                utterance(
                    7, "Ewa",
                    "Wiem. Założę ticket na refaktor modułu płatności, żebyśmy o tym nie zapomnieli. Terminu na razie"
                        + " nie ustalam."),
                utterance(8, "Michał", "Okej. Kto by to robił?"),
                utterance(9, "Ewa", "Zobaczymy przy planowaniu, na razie bez przypisania."),
                utterance(10, "Michał", "Jasne."),
                utterance(
                    11, "Ewa",
                    "Gdyby Darek był w biurze, to bym go zaprosiła na przegląd architektury jeszcze w tym tygodniu."),
                utterance(12, "Michał", "Darek jest na urlopie do stycznia, więc to odpada."),
                utterance(13, "Ewa", "No tak, faktycznie. To przegląd zrobimy po jego powrocie, zobaczymy w styczniu."),
                utterance(14, "Michał", "A jeszcze jedno: kiedyś warto by było uporządkować dokumentację API."),
                utterance(15, "Ewa", "Kiedyś na pewno, teraz nie mamy na to głowy."),
                utterance(16, "Michał", "Rozumiem. To wszystko z mojej strony."),
                utterance(17, "Ewa", "Dzięki, do zobaczenia."),
            ])
    }

    /// `pl12-long-agency` (2026-11-24, one microphone, the user is "Ja").
    static func longAgency() -> ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: day(2026, 11, 24),
            speakerMode: .channels,
            speakers: [
                speaker("ja", "Ja", isSelf: true, channel: .mic),
                speaker("mowca2", "Mówca 2", channel: .system),
                speaker("mowca3", "Mówca 3", channel: .system),
                speaker("mowca4", "Mówca 4", channel: .system),
            ],
            utterances: [
                utterance(1, "Ja", "okej nagrywam to lecimy bo o pierwszej mam kolejne"),
                utterance(2, "Mówca 2", "dobra to ja zacznę od klienta Lavendo oni czekają na prezentację"),
                utterance(3, "Ja", "no to umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej"),
                utterance(4, "Mówca 2", "a kto jedzie"),
                utterance(5, "Ja", "ja ty i Weronika jak da radę"),
                utterance(6, "Mówca 4", "Weronika da radę pytałem ją rano"),
                utterance(7, "Mówca 3", "druga sprawa wycena dla Oskara z firmy Tarta"),
                utterance(8, "Mówca 3", "wyszło czterdzieści dwa tysiące netto za całą kampanię wyślesz mu ją"),
                utterance(9, "Ja", "tak wyślę Oskarowi wycenę jutro do południa"),
                utterance(10, "Mówca 3", "tylko dopisz że druk jest osobno"),
                utterance(11, "Ja", "jasne"),
                utterance(
                    12, "Mówca 2", "a może zrobisz ticket na nowe logo dla Lavendo bo stare jest takie yyy przestarzałe"
                ),
                utterance(13, "Ja", "nie logo zostaje oni są do niego przywiązani nie ruszamy"),
                utterance(14, "Mówca 2", "no dobra"),
                utterance(15, "Mówca 4", "ja wpiszę spotkanie z drukarnią na przyszły tydzień"),
                utterance(16, "Ja", "super"),
                utterance(17, "Mówca 3", "co z wersją angielską strony"),
                utterance(
                    18, "Ja", "jakby klient chciał wersję angielską to bym założył ticket na tłumaczenie"),
                utterance(19, "Mówca 4", "nie chce pytałem wczoraj mówią że na razie tylko polski rynek"),
                utterance(20, "Ja", "aha to nie ma tematu"),
                utterance(21, "Mówca 2", "testy nowej strony są w piątek"),
                utterance(22, "Ja", "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki"),
                utterance(23, "Mówca 4", "oby przeszły"),
                utterance(24, "Mówca 3", "i jeszcze budżet musimy przejrzeć bo kończy się kwartał"),
                utterance(
                    25, "Ja",
                    "dobra wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek o dziesiątej dla całej czwórki"),
                utterance(26, "Mówca 2", "za dwa tygodnie pasuje"),
                utterance(27, "Mówca 3", "a ja bym jeszcze chciał żebyśmy kiedyś zrobili jakieś szkolenie z AI"),
                utterance(28, "Ja", "kiedyś pewnie tak"),
                utterance(29, "Mówca 2", "to tyle"),
                utterance(30, "Ja", "dzięki lecę"),
            ])
    }
}

private typealias ThreadSelfCounts = @convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32

/// The system's count of what this thread has done (`thread_selfcounts`, in no public header).
private let threadSelfCounts = unsafeBitCast(
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts"), to: ThreadSelfCounts?.self)

/// How much this thread has worked: the instructions it retired. The same work takes more than twice the CPU time
/// on an efficiency core, where a loaded Mac may put one size and not the other; the count of instructions is the
/// same on every core. Where the system counts none (some virtual machines), the thread's CPU time.
private func threadWork() -> UInt64 {
    var counts: (instructions: UInt64, cycles: UInt64) = (0, 0)
    if threadSelfCounts?(1, &counts, MemoryLayout.size(ofValue: counts)) == 0, counts.instructions > 0 {
        return counts.instructions
    }
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

/// Compares this thread's work for a shape of `size` and of twice the size, so neither the speed nor the load of
/// the machine sets the limit: linear work costs about 2 times as much, quadratic work about 4 times.
/// The least of several runs counts, taken in turns, and no more are taken once the two are close enough.
func expectLinearTime(
    _ shape: String, _ size: Int, sourceLocation: SourceLocation = #_sourceLocation,
    work: (Int) throws -> () throws -> Void
) throws {
    let runs = [try work(size), try work(2 * size)]
    var least = [UInt64.max, UInt64.max]
    for round in 1...30 {
        for (index, run) in runs.enumerated() {
            let start = threadWork()
            try run()
            least[index] = min(least[index], threadWork() - start)
        }
        if round >= 3, least[1] * 10 < 32 * least[0] { break }
    }
    let ratio = Double(least[1]) / Double(least[0])
    #expect(
        ratio < 3.2, "\(shape): twice the size took \(ratio) times the work", sourceLocation: sourceLocation)
}
