import Foundation
import LintelCore
import Testing

@testable import MeetingsPlugin

/// Invented conversations, Polish and English, with a chair and without, through the guard and the resolver: a name
/// that is only announced never becomes a suggestion, and what the other evidence gives stays.
///
/// A conversation is `== id | voice=person …` (`-`: nobody may be named at that voice), its segments as
/// `voice: text` the way diarization would label them (in several the chair's announcement and the start of the
/// next person's words are one segment), and what the model answers: `A kind|name|quote` for an answer read from an
/// announcement, under whatever kind the model gave it, `O kind|name|quote` for any other.
@Suite struct AnnouncedNameConversationTests {
    struct Conversation {
        var id = ""
        var truth: [Int: String] = [:]
        var segments: [(voice: Int, text: String)] = []
        var announced: [NameProposal] = []
        var other: [NameProposal] = []
    }

    struct Named: Hashable, CustomStringConvertible {
        var voice: Int
        var name: String
        var applied: Bool

        var description: String { "\(voice)=\(name)\(applied ? "!" : "?")" }
    }

    static func parse(_ corpus: String) -> [Conversation] {
        var result: [Conversation] = []
        for line in corpus.split(separator: "\n").map(String.init) {
            if line.hasPrefix("== ") {
                let parts = line.dropFirst(3).split(separator: "|")
                var conversation = Conversation()
                conversation.id = parts[0].trimmingCharacters(in: .whitespaces)
                for pair in parts[1].split(separator: " ") {
                    let sides = pair.split(separator: "=")
                    conversation.truth[Int(sides[0]) ?? 0] = String(sides[1])
                }
                result.append(conversation)
            } else if line.hasPrefix("A ") || line.hasPrefix("O ") {
                let parts = line.dropFirst(2).split(separator: "|").map(String.init)
                let proposal = NameProposal(
                    speaker: "Mówca 1", name: parts[1], kind: NameEvidenceKind(rawValue: parts[0]) ?? .referred,
                    quote: parts[2], confidence: .high)
                if line.hasPrefix("A ") {
                    result[result.count - 1].announced.append(proposal)
                } else {
                    result[result.count - 1].other.append(proposal)
                }
            } else if let colon = line.firstIndex(of: ":"), let voice = Int(line[..<colon]) {
                let text = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                result[result.count - 1].segments.append((voice, text))
            }
        }
        return result
    }

    static func names(_ conversation: Conversation, _ proposals: [NameProposal], known: Bool) -> Set<Named> {
        let segments = conversation.segments.enumerated().map { index, segment in
            NameSegment(
                speaker: "Mówca \(segment.voice)", startMs: index * 10_000, endMs: index * 10_000 + 9_000,
                text: segment.text)
        }
        let accepted = NameEvidenceGuard(segments: segments).check(proposals).accepted
        let voices = Set(conversation.segments.map(\.voice)).union(conversation.truth.keys).sorted()
        let results = SpeakerNameResolver.resolve(
            SpeakerNameRequest(
                mode: .diarized,
                clusters: voices.map {
                    SpeakerNameCluster(
                        id: $0, channel: .system, isSelf: false, label: "Mówca \($0)", source: .default,
                        status: .suggested)
                },
                evidence: accepted,
                knownNames: known ? conversation.truth.values.filter { $0 != "-" }.sorted() : [],
                segmentClusters: Dictionary(
                    uniqueKeysWithValues: conversation.segments.enumerated().map { ($0.offset, $0.element.voice) })))
        return Set(
            results.compactMap { resolution in
                guard let name = resolution.status == .applied ? resolution.name : resolution.suggestedName else {
                    return nil
                }
                return Named(voice: resolution.cluster, name: name, applied: resolution.status == .applied)
            })
    }

    private static func isRight(_ named: Named, in conversation: Conversation) -> Bool {
        TextNormalizer.normalize(conversation.truth[named.voice] ?? "-") == TextNormalizer.normalize(named.name)
    }

    static let conversations = parse(polishChair + "\n" + polishTeam + "\n" + englishChair + "\n" + englishTeam)

    @Test(arguments: [false, true])
    func anAnnouncementAloneNamesNobody(withKnownNames known: Bool) {
        var all = (right: 0, wrong: 0)
        var others = (right: 0, wrong: 0)
        var fromAnnouncements = (right: 0, wrong: 0)
        var lines: [String] = []
        var added: [String] = []
        for conversation in Self.conversations {
            let without = Self.names(conversation, conversation.other, known: known)
            let with = Self.names(conversation, conversation.announced + conversation.other, known: known)
            for named in with {
                if Self.isRight(named, in: conversation) { all.right += 1 } else { all.wrong += 1 }
            }
            for named in without {
                if Self.isRight(named, in: conversation) { others.right += 1 } else { others.wrong += 1 }
            }
            for named in with.filter({ new in !without.contains { $0.voice == new.voice && $0.name == new.name } }) {
                if Self.isRight(named, in: conversation) {
                    fromAnnouncements.right += 1
                } else {
                    fromAnnouncements.wrong += 1
                }
                added.append("\(conversation.id) \(named)")
            }
            lines.append("\(conversation.id) \(without.map(\.description).sorted().joined(separator: " "))")
        }
        print("NAMES known=\(known) conversations=\(Self.conversations.count) all=\(all) others=\(others)")
        print("NAMES known=\(known) fromAnnouncements=\(fromAnnouncements)")
        print("NAMES known=\(known) added: \(added.joined(separator: "; "))")
        print("NAMES known=\(known) other evidence: \(lines.joined(separator: "; "))")

        #expect(Self.conversations.count >= 60)
        #expect(fromAnnouncements.wrong == 0)
        #expect(fromAnnouncements.right == 0)
    }

    /// The kind a name keeps after the guard, for one line the model called a vocative, with the chair's `next`
    /// sentence when there is one.
    private func kind(of line: String, name: String, next: String? = nil) -> NameEvidenceKind? {
        let segments = [
            NameSegment(speaker: "Mówca 1", startMs: 0, endMs: 1, text: next.map { "\(line) \($0)" } ?? line),
            NameSegment(speaker: "Mówca 2", startMs: 2, endMs: 3, text: "Dobrze."),
        ]
        return NameEvidenceGuard(segments: segments).check([
            NameProposal(speaker: "Mówca 1", name: name, kind: .addressed, quote: line, confidence: .high)
        ]).accepted.first?.kind
    }

    @Test(arguments: [
        ("Pan radny Kowalski, proszę", "Kowalski"), ("Panie radny Jan Kowalski, proszę bardzo.", "Kowalski"),
        ("Proszę, pani radna Nowak.", "Nowak"), ("Proszę, Marek.", "Marek"), ("Marku, proszę.", "Marek"),
        ("Proszę, pan Kowalski, ma pan trzy minuty.", "Kowalski"), ("Pan radny Kowalski.", "Kowalski"),
        ("Pan radny Kowalski ma głos.", "Kowalski"), ("Radny Kowalski, ma pan głos.", "Kowalski"),
        ("Zapraszam panią Annę.", "Anna"), ("Poproszę pana dyrektora Nowaka.", "Nowak"),
        ("Teraz pani Anna Nowak.", "Anna"), ("Następny pan radny Kowalski.", "Kowalski"),
        ("Councillor Smith, please.", "Smith"), ("Mrs Baker, go ahead.", "Baker"), ("Go ahead, Mr Smith.", "Smith"),
        ("Over to you, Sarah.", "Sarah"), ("Anna Nowak, over to you.", "Anna"), ("Grace, the floor is yours.", "Grace"),
        ("Please welcome Grace.", "Grace"), ("Tom, you're up.", "Tom"), ("Please, Anna.", "Anna"),
    ])
    func aLineThatGivesTheFloorIsAnAnnouncement(line: String, name: String) {
        #expect(kind(of: line, name: name) == .announced)
    }

    @Test(arguments: [
        ("Marku, proszę, zrób to jeszcze dzisiaj.", "Marek"), ("Proszę, Marku, zrób to jeszcze dzisiaj.", "Marek"),
        ("Anna, możesz to wysłać, proszę?", "Anna"), ("Kasiu, czy faktury poszły?", "Kasia"),
        ("Panie Marku, co z raportem?", "Marek"), ("Pani Kasiu?", "Kasia"), ("Dziękuję, panie Kowalski.", "Kowalski"),
        ("Proszę, panie Marku, co z raportem?", "Marek"), ("Marek, to twoje.", "Marek"),
        ("Tom, please send the report today.", "Tom"),
        ("Anna, can you check the logs, please?", "Anna"), ("Mrs Baker, do you have a follow-up?", "Baker"),
    ])
    func aVocativeStaysAVocative(line: String, name: String) {
        #expect(kind(of: line, name: name) == .addressed)
    }

    /// Each condition of the call by name, on a line that only it decides.
    @Test(arguments: [
        // A capital "Proszę" after the name is no surname.
        ("Kowalski Proszę.", nil, "Kowalski", NameEvidenceKind.announced),
        // Given names between a title and the name, at most two.
        ("Pan Jan Kowalski.", nil, "Kowalski", .announced),
        ("Pan radny Jan Maria Kowalski.", nil, "Kowalski", .announced),
        // Words after the name that are no appositive, or too long a one, are not the chair's call.
        ("Pan Kowalski się spóźni.", "Proszę.", "Kowalski", .addressed),
        ("Pan Kowalski z klubu Razem i przyjaciół miasta.", "Proszę.", "Kowalski", .announced),
        ("Pan Kowalski z klubu Razem i przyjaciół starego miasta.", "Proszę.", "Kowalski", .addressed),
        ("Kowalski, bardzo proszę o głos.", nil, "Kowalski", .announced),
        ("Jan Kowalski, proszę, tylko krótko.", nil, "Jan", .announced),
        // The floor needs both its word and a verb that gives it.
        ("Proszę o głos, Kowalski.", nil, "Kowalski", .addressed),
        ("Udzielam, Kowalski.", nil, "Kowalski", .addressed),
        // The sentence beside the name.
        ("Kowalski z klubu Razem.", "Proszę o zabranie głosu.", "Kowalski", .announced),
        ("Kowalski z klubu Razem.", "Bardzo proszę, dziękuję.", "Kowalski", .announced),
        ("Kowalski z klubu Razem.", "Proszę to wysłać.", "Kowalski", .addressed),
        ("Pan Kowalski, proszę zaczynać już teraz.", nil, "Kowalski", .announced),
        // Every place the name stands in the quote is read, not only the first.
        ("Kowalski przygotował raport. Pan radny Kowalski, bardzo proszę.", nil, "Kowalski", .announced),
    ])
    func eachConditionOfTheFloorDecidesItsLine(line: String, next: String?, name: String, expected: NameEvidenceKind) {
        #expect(kind(of: line, name: name, next: next) == expected)
    }

    /// Words that introduce the speaker are not an announcement, however politely they go on.
    @Test(arguments: [
        ("Nazywam się Marek, proszę państwa.", "Marek"), ("Proszę państwa, tu Ewa.", "Ewa"),
        ("Teraz tu Jan.", "Jan"), ("Please, this is Sarah.", "Sarah"), ("Tu Marek, proszę bardzo.", "Marek"),
        ("Hi, I'm Anna, go ahead.", "Anna"),
    ])
    func anIntroductionStaysAnIntroduction(line: String, name: String) {
        let segments = [NameSegment(speaker: "Mówca 1", startMs: 0, endMs: 1, text: line)]
        let accepted = NameEvidenceGuard(segments: segments).check([
            NameProposal(speaker: "Mówca 1", name: name, kind: .introduction, quote: line, confidence: .high)
        ]).accepted
        #expect(accepted.first?.kind == .introduction)
    }

    /// Every answer of the corpus stands in its transcript, so a count of nothing means a rule, not a typo.
    @Test func everyConversationIsReadable() {
        #expect(Set(Self.conversations.map(\.id)).count == Self.conversations.count)
        for conversation in Self.conversations {
            let segments = conversation.segments.enumerated().map { index, segment in
                NameSegment(speaker: "Mówca \(segment.voice)", startMs: index, endMs: index, text: segment.text)
            }
            let index = TranscriptQuoteIndex(
                segments.map { QuoteSegment(speaker: $0.speaker, startMs: $0.startMs, text: $0.text) })
            for proposal in conversation.announced + conversation.other {
                #expect(
                    index.find(index.quoteWords(from: proposal.quote), near: 0) != nil,
                    "\(conversation.id): \(proposal.quote)")
            }
        }
    }

    // MARK: Polish, with a chair

    static let polishChair = """
        == pc01 | 1=- 2=Kowalski 3=-
        1: Otwieram dyskusję. Pan radny Kowalski, proszę.
        2: Dziękuję, panie przewodniczący. Co z drogą na Polnej?
        3: Remont zaczniemy wiosną.
        A announced|Kowalski|Pan radny Kowalski, proszę
        == pc02 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę. Dziękuję, panie przewodniczący. Co z drogą na Polnej?
        3: Remont zaczniemy wiosną.
        A announced|Kowalski|Pan radny Kowalski, proszę
        == pc03 | 1=- 2=Zielińska 3=-
        1: Pani radna Zielińska, proszę bardzo.
        2: Pani Zielińska nie ma pytań do punktu pierwszego. Chodzi mi o szkołę.
        3: Szkoła dostanie dach w czerwcu.
        A announced|Zielińska|Pani radna Zielińska, proszę bardzo
        == pc04 | 1=- 2=Zielińska 3=-
        2: Pani radna Zielińska, proszę. Mam pytanie o szkołę w Borowej.
        3: Dach będzie gotowy w czerwcu.
        A announced|Zielińska|Pani radna Zielińska, proszę
        == pc05 | 1=- 2=Wiśniewski 3=- 4=Lis
        1: Głos ma pan radny Wiśniewski.
        4: Przepraszam, mam wniosek formalny.
        2: Dziękuję. Pytam o oświetlenie przy przystanku.
        A announced|Wiśniewski|Głos ma pan radny Wiśniewski
        == pc06 | 1=- 2=Wiśniewski 3=-
        1: Głos ma pan radny Wiśniewski. Dziękuję bardzo, ja krótko o oświetleniu.
        3: Lampy zamówiliśmy w maju.
        A announced|Wiśniewski|Głos ma pan radny Wiśniewski
        == pc07 | 1=- 2=Nowak 3=-
        1: Oddaję głos pani dyrektor Nowak.
        2: Dzień dobry. Budżet oświaty wzrósł o pięć procent.
        1: Dziękuję pani dyrektor.
        A announced|Nowak|Oddaję głos pani dyrektor Nowak
        == pc08 | 1=- 2=Kowalski 3=-
        1: Panie radny Kowalski, proszę bardzo. Ja w sprawie kanalizacji na osiedlu.
        3: Przetarg ogłosimy w marcu.
        A addressed|Kowalski|Panie radny Kowalski, proszę bardzo
        == pc09 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę. Ja w sprawie kanalizacji na osiedlu.
        3: Przetarg ogłosimy w marcu.
        A introduction|Kowalski|Pan radny Kowalski, proszę
        == pc10 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski. Panie wójcie, kiedy będzie chodnik?
        3: Chodnik zrobimy we wrześniu.
        A addressed|Kowalski|Pan radny Kowalski
        == pc11 | 1=- 2=Dąbrowska 3=-
        1: Proszę, pani radna Dąbrowska. Czy gmina kupi nowy wóz dla strażaków?
        3: Tak, mamy na to środki.
        A announced|Dąbrowska|Proszę, pani radna Dąbrowska
        A addressed|Dąbrowska|Proszę, pani radna Dąbrowska
        == pc12 | 1=- 2=Dąbrowska 3=-
        1: Zapraszam panią Dąbrowską. Czy gmina kupi nowy wóz dla strażaków?
        3: Tak, mamy na to środki.
        A announced|Dąbrowska|Zapraszam panią Dąbrowską
        A addressed|Dąbrowska|Zapraszam panią Dąbrowską
        == pc13 | 1=- 2=Kowalski 3=-
        1: Poproszę pana radnego Kowalskiego. Mam dwa krótkie pytania.
        3: Słucham uważnie.
        A addressed|Kowalski|Poproszę pana radnego Kowalskiego
        == pc14 | 1=- 2=Kowalski 3=-
        1: Teraz pan radny Kowalski. Dziękuję, chodzi o parking przed urzędem.
        3: Parking będzie większy.
        A announced|Kowalski|Teraz pan radny Kowalski
        A addressed|Kowalski|Teraz pan radny Kowalski
        == pc15 | 1=- 2=Zielińska 3=-
        1: Następna pani radna Zielińska. Mnie interesuje wywóz śmieci.
        3: Nowa umowa rusza od stycznia.
        A announced|Zielińska|Następna pani radna Zielińska
        A addressed|Zielińska|Następna pani radna Zielińska
        == pc16 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski ma głos. Pytam o plac zabaw.
        3: Plac zabaw otworzymy w lipcu.
        A addressed|Kowalski|Pan radny Kowalski ma głos
        == pc17 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę.
        2: Dzień dobry, Kowalski, klub niezależnych. Co z mostem?
        3: Most przejdzie przegląd.
        A announced|Kowalski|Pan radny Kowalski, proszę
        O introduction|Kowalski|Kowalski, klub niezależnych
        == pc18 | 1=- 2=Zielińska 3=-
        1: Pani radna Zielińska, proszę. Nazywam się Zielińska i mam pytanie o żłobek.
        3: Żłobek przyjmie dwadzieścioro dzieci.
        A announced|Zielińska|Pani radna Zielińska, proszę
        O introduction|Zielińska|Nazywam się Zielińska
        == pc19 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę.
        2: Dziękuję. Kiedy ruszy autobus?
        3: Od poniedziałku. Panie radny Kowalski, czy to wystarczy?
        2: Tak, wystarczy.
        A announced|Kowalski|Pan radny Kowalski, proszę
        O addressed|Kowalski|Panie radny Kowalski, czy to wystarczy
        == pc20 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę. Kiedy ruszy autobus?
        3: Od poniedziałku.
        1: Panie radny Kowalski, czy ma pan dopytanie?
        2: Tak, jedno.
        A announced|Kowalski|Pan radny Kowalski, proszę
        O addressed|Kowalski|Panie radny Kowalski, czy ma pan dopytanie
        == pc21 | 1=- 2=Wiśniewski 3=Nowak
        1: Udzielam głosu panu Wiśniewskiemu. Dziękuję, ja o drzewach przy rynku.
        3: Dzień dobry, Nowak, wydział zieleni. Posadzimy nowe jesienią.
        A announced|Wiśniewski|Udzielam głosu panu Wiśniewskiemu
        O introduction|Nowak|Nowak, wydział zieleni
        == pc22 | 1=- 2=Lis 3=-
        1: Pan sołtys Lis, proszę. A co z rowem przy drodze?
        3: Wyczyścimy go w tym tygodniu.
        1: Dziękuję.
        A announced|Lis|Pan sołtys Lis, proszę
        == pc23 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę. Ja ponownie o drodze.
        3: Odpowiadałem już na to.
        1: Jeszcze pan radny Kowalski, proszę. Dopytam o termin.
        3: Termin to maj.
        A announced|Kowalski|Pan radny Kowalski, proszę
        A announced|Kowalski|Jeszcze pan radny Kowalski, proszę
        == pc24 | 1=Lis 2=Kowalski 3=-
        1: Dzień dobry, nazywam się Lis i prowadzę obrady. Kto pierwszy?
        1: Pan radny Kowalski, proszę. Ja o szkole.
        3: Słucham.
        A announced|Kowalski|Pan radny Kowalski, proszę
        O introduction|Lis|nazywam się Lis
        """

    // MARK: Polish, no chair

    static let polishTeam = """
        == pt01 | 1=- 2=Marek
        1: Marku, proszę. Jasne, raport wyślę jutro.
        1: Dobra, to teraz testy.
        2: Testy przeszły.
        A announced|Marek|Marku, proszę
        A addressed|Marek|Marku, proszę
        == pt02 | 1=- 2=Marek
        1: Marek, proszę.
        2: Wysłałem ofertę do klienta.
        A announced|Marek|Marek, proszę
        A addressed|Marek|Marek, proszę
        == pt03 | 1=- 2=Ola 3=-
        1: Teraz Ola. Mam dwie sprawy z zeszłego tygodnia.
        3: Dawaj.
        A announced|Ola|Teraz Ola
        A addressed|Ola|Teraz Ola
        == pt04 | 1=- 2=Tomek
        1: Oddaję głos Tomkowi.
        2: Dzięki. Wdrożenie przesuwamy na piątek.
        A announced|Tomek|Oddaję głos Tomkowi
        == pt05 | 1=- 2=Tomek 3=-
        1: Oddaję głos Tomkowi. Dzięki, ja krótko o wdrożeniu.
        3: A co z kopią zapasową?
        A announced|Tomek|Oddaję głos Tomkowi
        == pt06 | 1=- 2=Kasia
        1: Kasiu, czy faktury poszły?
        2: Tak, w poniedziałek.
        O addressed|Kasia|Kasiu, czy faktury poszły
        == pt07 | 1=Piotr 2=Anna
        1: Cześć, tu Piotr. Anna, jak stoimy z grafiką?
        2: Grafika jest gotowa.
        O introduction|Piotr|tu Piotr
        O addressed|Anna|Anna, jak stoimy z grafiką
        == pt08 | 1=Ewa 2=Jan
        1: Jestem Ewa z działu sprzedaży.
        2: A ja nazywam się Jan, jestem z obsługi.
        O introduction|Ewa|Jestem Ewa
        O introduction|Jan|nazywam się Jan
        == pt09 | 1=- 2=Marek
        1: Marku, proszę, zrób to jeszcze dzisiaj, dobrze?
        2: Zrobię.
        O addressed|Marek|Marku, proszę, zrób to jeszcze dzisiaj
        == pt10 | 1=- 2=Anna
        1: Anna, możesz to wysłać klientowi, proszę, przed piątkiem?
        2: Tak, wyślę.
        O addressed|Anna|Anna, możesz to wysłać klientowi
        == pt11 | 1=Marek 2=-
        1: Nazywam się Marek, proszę państwa, i pokażę plan.
        2: Słuchamy.
        O introduction|Marek|Nazywam się Marek
        == pt12 | 1=Ewa 2=-
        1: Proszę państwa, tu Ewa. Zaczynamy za minutę.
        2: Dobrze.
        O introduction|Ewa|tu Ewa
        == pt13 | 1=- 2=Kasia 3=-
        1: Kasiu, proszę bardzo. No więc mamy opóźnienie o dwa dni.
        3: Z jakiego powodu?
        A addressed|Kasia|Kasiu, proszę bardzo
        == pt14 | 1=- 2=Piotr 3=-
        1: Piotr, zaczynaj, proszę. Okej, serwer już działa.
        1: Piotr, proszę. Jeszcze jedno, logi są czyste.
        3: Super.
        A addressed|Piotr|Piotr, proszę
        == pt15 | 1=Anna 2=Ola
        1: Cześć, mam na imię Anna. Zapraszam Olę.
        2: Hej, ja od strony prawnej nie mam uwag.
        A announced|Ola|Zapraszam Olę
        O introduction|Anna|mam na imię Anna
        == pt16 | 1=- 2=Jan 3=-
        1: Głos ma Jan. Dzięki, kończymy migrację w środę.
        3: Świetnie.
        2: Tu Jan, jeszcze dopowiem o kosztach.
        A announced|Jan|Głos ma Jan
        O introduction|Jan|Tu Jan
        """

    // MARK: English, with a chair

    static let englishChair = """
        == ec01 | 1=- 2=Smith 3=-
        1: We move to questions. Councillor Smith, please.
        2: Thank you, chair. When will the road be fixed?
        3: Work starts in April.
        A announced|Smith|Councillor Smith, please
        == ec02 | 1=- 2=Smith 3=-
        1: Councillor Smith, please. Thank you, chair. When will the road be fixed?
        3: Work starts in April.
        A announced|Smith|Councillor Smith, please
        == ec03 | 1=- 2=Baker 3=-
        1: Mrs Baker, go ahead.
        2: My question is about the school roof.
        3: It will be done in June.
        A announced|Baker|Mrs Baker, go ahead
        A addressed|Baker|Mrs Baker, go ahead
        == ec04 | 1=- 2=Baker 3=-
        2: Mrs Baker, go ahead. My question is about the school roof.
        3: It will be done in June.
        A addressed|Baker|Mrs Baker, go ahead
        == ec05 | 1=- 2=Patel 3=- 4=-
        1: The floor goes to Mr Patel.
        4: Sorry, a point of order first.
        2: Thank you. About the street lights.
        A announced|Patel|The floor goes to Mr Patel
        == ec06 | 1=- 2=Patel 3=-
        1: The floor goes to Mr Patel. Thank you, just briefly on the street lights.
        3: We ordered the lamps in May.
        A announced|Patel|The floor goes to Mr Patel
        == ec07 | 1=- 2=Grace 3=-
        1: Please welcome Grace.
        2: Good morning. I will walk you through the numbers.
        A announced|Grace|Please welcome Grace
        == ec08 | 1=- 2=Grace 3=-
        1: Please welcome Grace. Good morning, I will walk you through the numbers.
        3: Before you do, a short note.
        A announced|Grace|Please welcome Grace
        A introduction|Grace|Please welcome Grace
        == ec09 | 1=- 2=Nguyen 3=-
        1: I give the floor to Ms Nguyen. Thanks, my point is the parking.
        3: The car park gets forty new places.
        A announced|Nguyen|I give the floor to Ms Nguyen
        A addressed|Nguyen|I give the floor to Ms Nguyen
        == ec10 | 1=- 2=Okafor 3=-
        1: Councillor Okafor, you have the floor. Thank you. What about the bins?
        3: A new contract starts in January.
        A addressed|Okafor|Councillor Okafor, you have the floor
        == ec11 | 1=- 2=Okafor 3=-
        1: Next up, Councillor Okafor. Thank you, two short points.
        3: Go on.
        A announced|Okafor|Next up, Councillor Okafor
        A addressed|Okafor|Next up, Councillor Okafor
        == ec12 | 1=- 2=Smith 3=-
        1: Let's hear from Mr Smith. Right, the bridge is my concern.
        3: It will be inspected.
        A announced|Smith|Let's hear from Mr Smith
        == ec13 | 1=- 2=Smith 3=-
        1: Councillor Smith. Chair, can we see the drawings?
        3: They are online.
        A addressed|Smith|Councillor Smith
        == ec14 | 1=- 2=Baker 3=-
        1: Go ahead, Mrs Baker. Thank you, I have one question.
        3: Please ask.
        A addressed|Baker|Go ahead, Mrs Baker
        == ec15 | 1=- 2=Smith 3=-
        1: Councillor Smith, please.
        2: Thank you. My name is Smith and I speak for the east ward.
        3: Noted.
        A announced|Smith|Councillor Smith, please
        O introduction|Smith|My name is Smith
        == ec16 | 1=- 2=Smith 3=-
        1: Councillor Smith, please. When does the bus start?
        3: On Monday.
        1: Councillor Smith, do you have a follow-up?
        2: Yes, one.
        A announced|Smith|Councillor Smith, please
        O addressed|Smith|Councillor Smith, do you have a follow-up
        == ec17 | 1=- 2=Patel 3=Nguyen
        1: Over to Mr Patel. Thanks, a word on the trees.
        3: I'm Nguyen from the parks office. We plant in autumn.
        A announced|Patel|Over to Mr Patel
        O introduction|Nguyen|I'm Nguyen
        == ec18 | 1=- 2=Grace 3=-
        1: Grace, the floor is yours. Thanks, the audit is finished.
        3: Any findings?
        2: This is Grace again, two small ones.
        A addressed|Grace|Grace, the floor is yours
        O introduction|Grace|This is Grace
        == ec19 | 1=- 2=Smith 3=-
        1: Councillor Smith, please. My follow-up is about the date.
        3: The date is May.
        1: Councillor Smith, please. And the cost?
        3: Within budget.
        A announced|Smith|Councillor Smith, please
        A addressed|Smith|Councillor Smith, please
        == ec20 | 1=Okafor 2=Baker 3=-
        1: My name is Okafor and I chair this meeting. Mrs Baker, please.
        2: Thank you. I have no questions.
        A announced|Baker|Mrs Baker, please
        O introduction|Okafor|My name is Okafor
        """

    // MARK: English, no chair

    static let englishTeam = """
        == et01 | 1=- 2=Anna 3=-
        1: Anna, go ahead. Sure, so the numbers look good.
        3: Great, thanks.
        A addressed|Anna|Anna, go ahead
        == et02 | 1=- 2=Anna
        1: Anna, go ahead.
        2: The numbers look good.
        A announced|Anna|Anna, go ahead
        A addressed|Anna|Anna, go ahead
        == et03 | 1=- 2=Tom 3=-
        1: Over to Tom. Thanks, the release is on Friday.
        3: Is the backup ready?
        A announced|Tom|Over to Tom
        == et04 | 1=- 2=Sarah
        1: Over to you, Sarah.
        2: I spoke to the client yesterday.
        A announced|Sarah|Over to you, Sarah
        A addressed|Sarah|Over to you, Sarah
        == et05 | 1=- 2=Sarah 3=-
        1: Sarah, over to you. Right, the client is happy.
        3: Good to hear.
        A addressed|Sarah|Sarah, over to you
        == et06 | 1=- 2=James
        1: James, did the invoices go out?
        2: Yes, on Monday.
        O addressed|James|James, did the invoices go out
        == et07 | 1=Olivia 2=Noah
        1: Hi, I'm Olivia. Noah, how is the design going?
        2: It's done.
        O introduction|Olivia|I'm Olivia
        O addressed|Noah|Noah, how is the design going
        == et08 | 1=Olivia 2=Noah
        1: This is Olivia from sales.
        2: And my name is Noah, I'm on support.
        O introduction|Olivia|This is Olivia
        O introduction|Noah|my name is Noah
        == et09 | 1=- 2=Tom
        1: Tom, please send the report today, will you?
        2: I will.
        O addressed|Tom|Tom, please send the report today
        == et10 | 1=- 2=Anna
        1: Anna, can you check the logs, please?
        2: Checking now.
        O addressed|Anna|Anna, can you check the logs
        == et11 | 1=- 2=James 3=-
        1: James, please. Yes, so the server is up.
        1: James, please. And the logs are clean.
        3: Nice.
        A addressed|James|James, please
        == et12 | 1=- 2=Sarah 3=-
        1: Let's hear from Sarah. So the contract needs one change.
        3: Which one?
        2: This is Sarah, the notice period.
        A announced|Sarah|Let's hear from Sarah
        O introduction|Sarah|This is Sarah
        == et13 | 1=Noah 2=Olivia
        1: I am Noah. Please welcome Olivia.
        2: Hello, happy to be here.
        A announced|Olivia|Please welcome Olivia
        O introduction|Noah|I am Noah
        == et14 | 1=- 2=Tom 3=-
        1: Tom, you're up. Cool, the tests pass now.
        3: All of them?
        A addressed|Tom|Tom, you're up
        == et15 | 1=- 2=Anna 3=-
        1: Next is Anna. Hi all, budget first.
        3: Go.
        A announced|Anna|Next is Anna
        A addressed|Anna|Next is Anna
        """
}
