import Foundation
import LintelCore
import Testing

@testable import MeetingsPlugin

/// The other ordinary ways of giving somebody the floor, Polish and English, also when the model reads the line as a
/// vocative or as a self-introduction and when the sentence is cut in two segments; and the lines that only look
/// like one, which keep their name. Every conversation is invented; the corpus format is that of
/// `AnnouncedNameConversationTests`.
@Suite struct FloorFormConversationTests {
    /// Lines that give the floor: the chair's segments, and the name. A second voice in a line is written "2|…".
    static let forms: [(lines: [String], name: String)] = [
        (["Pan radny Kowalski, bardzo proszę."], "Kowalski"),
        (["Pani radna Nowak, proszę uprzejmie."], "Nowak"),
        (["Uprzejmie proszę, pani radna Nowak."], "Nowak"),
        (["Pani Nowak, bardzo proszę o zabranie głosu."], "Nowak"),
        (["Anna Nowak, proszę o zabranie głosu."], "Anna"),
        (["Jeszcze pan radny Kowalski."], "Kowalski"),
        (["Tak, jeszcze pan radny Kowalski."], "Kowalski"),
        (["Dobrze, to jeszcze pani radna Lis."], "Lis"),
        (["Głos zabierze pan Kowalski."], "Kowalski"),
        (["Głos teraz zabierze Anna Nowak."], "Anna"),
        (["W tym punkcie głos otrzymuje radny Wilk."], "Wilk"),
        (["Proszę o zabranie głosu pana radnego Nowaka."], "Nowak"),
        (["Mrs Baker, please go ahead."], "Baker"),
        (["Anna, please, go ahead."], "Anna"),
        (["Pan radny Kowalski z klubu Razem, proszę."], "Kowalski"),
        (["Pani Nowak, przewodnicząca komisji oświaty, bardzo proszę."], "Nowak"),
        (["Anna Nowak z wydziału finansów, bardzo proszę."], "Anna"),
        (["Councillor Smith from the east ward, please."], "Smith"),
        (["Pan radny Kowalski, bardzo proszę, tylko krótko."], "Kowalski"),
        (["Pan radny Kowalski, proszę i przypominam o limicie czasu."], "Kowalski"),
        (["Pani radna Nowak, proszę, czas do trzech minut."], "Nowak"),
        (["Pan dyrektor Lis, proszę zabrać głos."], "Lis"),
        (["Councillor Smith, please, and briefly."], "Smith"),
        (["Otwieram kolejny punkt obrad. Pan radny Kowalski, bardzo proszę."], "Kowalski"),
        (["Pan radny Kowalski, proszę bardzo. Przypominam o limicie czasu."], "Kowalski"),
        (["Pan radny Kowalski z klubu Razem.", "Proszę."], "Kowalski"),
        (["Anna Nowak.", "Bardzo proszę."], "Anna"),
        (["Pan radny Kowalski,", "bardzo proszę."], "Kowalski"),
        (["Pani Nowak z klubu Razem,", "2|bardzo proszę. Dziękuję, mam pytanie."], "Nowak"),
        (["Głos zabierze.", "Anna Nowak."], "Anna"),
        (["Mrs Baker, please go ahead with your question."], "Baker"),
        (["Kowalski z klubu Razem, proszę."], "Kowalski"),
        (["Jako następny głos zabierze Wilk."], "Wilk"),
        (["Proszę panią Nowak o zabranie głosu."], "Nowak"),
        (["Pani radna Nowak, proszę o głos."], "Nowak"),
    ]

    /// Lines that give the floor in shapes `FloorAnnouncement` does not read, so the model's kind stays.
    static let openForms: [(line: String, name: String)] = [
        ("Pan mecenas Zawadzki podnosił rękę, słuchamy.", "Zawadzki"), ("Michał, twój ruch.", "Michał"),
        ("Bartek, lecisz.", "Bartek"), ("Oliwia, jedziesz z tematem.", "Oliwia"),
        ("Sprzedaż referuje Paweł.", "Paweł"), ("Julka, mikrofon jest twój.", "Julka"),
        ("No to Wiktor.", "Wiktor"), ("Ostatni na liście pan Czarnecki.", "Czarnecki"),
        ("W imieniu komisji sprawozdanie przedstawi radny Baran.", "Baran"),
        ("Pan starosta Duda chciał się odnieść, oddajemy mikrofon.", "Duda"), ("Igor, co u ciebie.", "Igor"),
        ("Dorota, śmiało.", "Dorota"), ("Łukasz, twoje pięć minut.", "Łukasz"), ("Monika, startuj.", "Monika"),
        ("Następne pytanie zada Sebastian.", "Sebastian"), ("Koreferat wygłosi doktor Rutkowska.", "Rutkowska"),
        ("Pani skarbnik Michalska, słuchamy wyjaśnień.", "Michalska"),
        ("Może teraz Kacper opowie o testach.", "Kacper"),
        ("Natalia, do ciebie należy ostatnie słowo.", "Natalia"), ("Radek, pokaż, co masz.", "Radek"),
        ("O sprawie opowie Joanna.", "Joanna"), ("Pan Szymański, mikrofon przy panu.", "Szymański"),
        ("Daj znać, Artur, jak będziesz gotowy.", "Artur"),
        ("Prelegentka, Alicja Borkowska, już czeka.", "Alicja"), ("Maja, tobie oddaję.", "Maja"),
        ("To jest pytanie do ciebie, Nikodem.", "Nikodem"), ("Mówi pan Kowalczyk.", "Kowalczyk"),
        ("Councillor Ward, the microphone is yours.", "Ward"), ("Lucy, take us through it.", "Lucy"),
        ("Ethan, you're first.", "Ethan"), ("Right, Chloe, off you go.", "Chloe"),
        ("Next we have Dr Patel on the budget.", "Patel"), ("Marcus, walk us through the numbers.", "Marcus"),
        ("Nathan will report on hiring.", "Nathan"), ("I can see your hand, Ruby.", "Ruby"),
        ("Ellie wanted to come in on this.", "Ellie"),
        ("Our treasurer, Mrs Cooper, with the accounts.", "Cooper"), ("Let's move to Jacob.", "Jacob"),
        ("Leo, fire away.", "Leo"), ("And finally, Isabel.", "Isabel"),
        ("Mr Turner, your two minutes start now.", "Turner"), ("Harry, do you want to kick us off.", "Harry"),
        ("I'd like to invite Ms Bennett to respond.", "Bennett"),
        ("Question from the floor, Mr Ellis, the microphone please.", "Ellis"),
        ("Abigail, it's all yours.", "Abigail"), ("This is for you, Scarlett.", "Scarlett"),
        ("This is Councillor Reid.", "Reid"), ("It's over to Amelia.", "Amelia"),
        ("A tu już Hubert przejmuje.", "Hubert"), ("Tu pan radny Lewandowski.", "Lewandowski"),
    ]

    /// Lines that hold the words of an introduction and speak of somebody else.
    static let aboutSomebodyElse: [(line: String, name: String)] = [
        ("Jestem za tym, co mówi Kowalski.", "Kowalski"), ("Tu się zgadzam z Anną.", "Anna"),
        ("Mówi pan Kowalski, proszę.", "Kowalski"), ("This is what Tom said.", "Tom"),
        ("Jestem po rozmowie z Markiem.", "Marek"), ("Tak jak mówi Nowak.", "Nowak"),
        ("Tu Kowalski miał rację.", "Kowalski"), ("I'm with Anna on that.", "Anna"),
        ("It's Tom who decides.", "Tom"), ("This is Grace's budget.", "Grace"), ("Nie jestem Tomek.", "Tomek"),
        ("Is Anna here?", "Anna"), ("Tom here has a point.", "Tom"), ("Kto to zrobił, tu nie Marek.", "Marek"),
        ("This is Daniel, our new designer.", "Daniel"), ("Jestem, Kasia, możemy zaczynać.", "Kasia"),
        ("Mówi Borkowski, że termin jest zły.", "Borkowski"), ("To mówi Lis.", "Lis"),
        ("He said, I'm Victor.", "Victor"), ("Tu Marek?", "Marek"), ("I'm frank with you.", "Frank"),
        ("I'm Tom's manager.", "Tom"), ("Who broke it? It's Tom.", "Tom"), ("Dalej tu Kowalski.", "Kowalski"),
        ("Proszę, tu Kowalski.", "Kowalski"), ("Tu, Kowalski.", "Kowalski"),
        ("Jestem z, Anną Nowak.", "Nowak"), ("This is Tom who decides.", "Tom"),
        ("Pani radna Lis, proszę. Nazywam się Lis.", "Lis"),
    ]

    /// Somebody saying who they are; `applied` is whether the words name them without asking.
    static let selfIntroductions: [(line: String, name: String, applied: Bool)] = [
        ("Dzień dobry, nazywam się Zawadzki.", "Zawadzki", true), ("Cześć, jestem Bartek.", "Bartek", true),
        ("Hej, tu Oliwia.", "Oliwia", true), ("Z tej strony Paweł Czarnecki.", "Paweł", true),
        ("Julka z tej strony.", "Julka", true), ("Mówi Wiktor Baran, dział prawny.", "Wiktor", false),
        ("Moje nazwisko Duda, jestem nowy w zespole.", "Duda", true), ("Mam na imię Igor.", "Igor", true),
        ("Dzień dobry państwu, jestem Dorota z księgowości.", "Dorota", true),
        ("Witam wszystkich, tu Łukasz.", "Łukasz", true),
        ("Jestem Monika i odpowiadam za wdrożenia.", "Monika", true),
        ("Ja jestem Sebastian, od strony klienta.", "Sebastian", true),
        ("Dzień dobry, Rutkowska z tej strony.", "Rutkowska", true),
        ("Nazywam się Alicja Borkowska i reprezentuję rodziców.", "Alicja", true),
        ("Siema, tu Kacper.", "Kacper", true), ("Dzięki za zaproszenie, nazywam się Joanna.", "Joanna", true),
        ("Moje imię to Radek.", "Radek", true), ("Jestem pan Szymański, mieszkam obok szkoły.", "Szymański", true),
        ("Miło mi, jestem Artur.", "Artur", true), ("Hi, I'm Lucy.", "Lucy", true),
        ("Hello everyone, I am Ethan from design.", "Ethan", true), ("My name is Chloe.", "Chloe", true),
        ("Good morning, this is Patel from finance.", "Patel", true), ("Marcus here.", "Marcus", true),
        ("Nathan speaking.", "Nathan", true), ("Hey, it's Ruby.", "Ruby", true),
        ("Hi all, my name's Ellie and I work on support.", "Ellie", true),
        ("Mrs Cooper speaking.", "Cooper", true), ("I'm Jacob, I look after the servers.", "Jacob", true),
        ("Morning, Leo here, from sales.", "Leo", true), ("This is Isabel speaking.", "Isabel", true),
        ("Hello, I'm Mr Turner.", "Turner", true), ("So, I'm Harry and I'm new here.", "Harry", true),
        ("Thanks for having me, I'm Hubert.", "Hubert", true),
        ("Dzień dobry, Bennett, klub niezależnych.", "Bennett", false), ("Ellis, wydział zieleni.", "Ellis", false),
        ("Abigail from the parks team.", "Abigail", false),
        ("Maja Kowalczyk, radna z okręgu drugiego.", "Maja", false),
        ("Nikodem Adamczyk, mieszkaniec ulicy Polnej.", "Nikodem", false),
        ("Scarlett, head of marketing.", "Scarlett", false), ("Amelia, dział zakupów.", "Amelia", false),
        ("Oscar Reid, east ward residents.", "Oscar", false),
        ("Dzień dobry wszystkim, Adrian, prowadzę ten projekt.", "Adrian", false),
        ("Cześć, z tej strony jak zwykle Gabriela.", "Gabriela", false),
        ("Mówi pani Natalia ze świetlicy.", "Natalia", false),
        ("Anyway, Olivia from legal joining late.", "Olivia", false),
        // A given name before the surname, a double surname, a greeting that needs both its words, a question
        // that asks for this very answer.
        ("Tu Jan Kowalski.", "Kowalski", true), ("Jestem Nowak-Lis.", "Nowak", true),
        ("Proszę państwa, tu Ewa.", "Ewa", true), ("Kto mówi? Tu Marek.", "Marek", true),
        ("Which one? This is Sarah, the notice period.", "Sarah", false),
        // The ordinary Polish word order.
        ("Ja się nazywam Olek.", "Olek", true), ("Dzień dobry, się nazywam Olek.", "Olek", true),
        // "a", "i", "no", "and", "so" carry on presenting before the words that also speak of somebody else.
        ("And this is Tom.", "Tom", false), ("So this is Tom.", "Tom", false), ("And it's Ruby.", "Ruby", false),
        ("I tu Ewa, zaczynaj.", "Ewa", false), ("A tu Ewa.", "Ewa", false), ("No tu Marek.", "Marek", false),
        ("A mówi Kowalski.", "Kowalski", false),
        // The same words before the others, and before "z tej strony".
        ("A nazywam się Ewa.", "Ewa", true), ("I jestem Ewa.", "Ewa", true), ("No, my name is Chloe.", "Chloe", true),
        ("And I'm Tom.", "Tom", true), ("No z tej strony Paweł.", "Paweł", true),
    ]

    /// The chair's words and the called person's first ones in one voice, in one segment and in two, also in forms
    /// `FloorAnnouncement` does not read: the name stands twice, so whose voice it is gets asked.
    static let glued: [(lines: [String], name: String, quote: String)] = [
        (
            ["I kolejna osoba na liście to pan radny Mazur. Dzień dobry, nazywam się Mazur."], "Mazur",
            "nazywam się Mazur"
        ),
        (["Na mównicę wchodzi pani radna Sikora.", "Dzień dobry, jestem Sikora."], "Sikora", "jestem Sikora"),
        (["Next we have Dr Patel on the budget. Good morning, my name is Patel."], "Patel", "my name is Patel"),
        (["The microphone is yours, Councillor Ward.", "Thank you. I'm Ward."], "Ward", "I'm Ward"),
        // The surname alone from the chair, the whole name from the model.
        (
            ["Ostatni na liście pan Czarnecki. Dzień dobry, nazywam się Adam Czarnecki."], "Adam Czarnecki",
            "nazywam się Adam Czarnecki"
        ),
        // A quote that runs from the chair's segment into the next one.
        (
            ["Ostatni na liście pan Czarnecki.", "Dzień dobry, nazywam się Czarnecki."], "Czarnecki",
            "Ostatni na liście pan Czarnecki. Dzień dobry, nazywam się Czarnecki"
        ),
        // The dative of a name in -a.
        (["Mikrofon dajemy Marcie. Jestem Marta."], "Marta", "Jestem Marta"),
        (["Mikrofon dajemy panu Dudzie.", "Nazywam się Duda."], "Duda", "Nazywam się Duda"),
        (["Pytanie należy się Barbarze. Tu Barbara."], "Barbara", "Tu Barbara"),
        (["Pięć minut dla Sroce. Jestem Sroka."], "Sroka", "Jestem Sroka"),
        (["Kartka trafia ku Nodze. Jestem Noga."], "Noga", "Jestem Noga"),
        (["Ukłon ku pani Musze. Jestem Mucha."], "Mucha", "Jestem Mucha"),
    ]

    private static func segments(_ lines: [String]) -> [NameSegment] {
        let parts = lines.map { line -> (Int, String) in
            line.hasPrefix("2|") ? (2, String(line.dropFirst(2))) : (1, line)
        }
        return (parts + [(3, "Dobrze, zaczynamy.")]).enumerated().map { index, part in
            NameSegment(speaker: "Mówca \(part.0)", startMs: index * 10, endMs: index * 10 + 9, text: part.1)
        }
    }

    /// What the guard and the resolver make of one answer of the model about `lines`, quoting the line with the name.
    static func named(_ lines: [String], name: String, kind: NameEvidenceKind, quoting: String? = nil) -> [String] {
        let segments = segments(lines)
        let given = NotesText.words(name)[0]
        let quote =
            quoting ?? segments.map(\.text).first { NotesText.words($0).contains { NotesText.namesMatch($0, given) } }
            ?? ""
        // Without the name in a line the guard would refuse the answer whatever the rule says.
        #expect(!quote.isEmpty, "\(lines) does not hold \(name)")
        let proposal = NameProposal(speaker: "Mówca 1", name: name, kind: kind, quote: quote, confidence: .high)
        let accepted = NameEvidenceGuard(segments: segments).check([proposal]).accepted
        return SpeakerNameResolver.resolve(
            SpeakerNameRequest(
                mode: .diarized,
                clusters: [1, 2, 3].map {
                    SpeakerNameCluster(
                        id: $0, channel: .system, isSelf: false, label: "Mówca \($0)", source: .default,
                        status: .suggested)
                },
                evidence: accepted,
                segmentClusters: Dictionary(
                    uniqueKeysWithValues: segments.enumerated().map {
                        ($0.offset, Int($0.element.speaker.suffix(1)) ?? 0)
                    }))
        ).compactMap { resolution in
            guard let name = resolution.status == .applied ? resolution.name : resolution.suggestedName else {
                return nil
            }
            return "\(resolution.cluster)=\(name)\(resolution.status == .applied ? "!" : "?")"
        }
    }

    @Test(arguments: forms.indices, [NameEvidenceKind.addressed, .introduction])
    func aLineThatGivesTheFloorNamesNobody(form: Int, kind: NameEvidenceKind) {
        let (lines, name) = Self.forms[form]
        #expect(Self.named(lines, name: name, kind: kind) == [], "\(lines)")
    }

    /// Somebody who asks for the floor may say who they are; the chair uses the same words, so it is asked.
    @Test(arguments: [
        ("Marek Nowak, proszę o głos w sprawie dróg.", "Marek"),
        ("Radny Kowalski, proszę o głos w sprawie budżetu.", "Kowalski"),
        ("Pani przewodnicząca, Nowak, proszę o głos w tej sprawie.", "Nowak"),
        ("Anna Nowak, chciałabym zabrać głos.", "Anna"),
        ("Radny Wilk, chciałbym zabrać głos w tej sprawie.", "Wilk"),
        ("Marek Nowak, bardzo proszę o udzielenie głosu.", "Marek"),
    ])
    func askingForTheFloorIsOnlyAsked(line: String, name: String) {
        #expect(Self.named([line], name: name, kind: .introduction) == ["1=\(name)?"])
    }

    /// A request to the person named is no floor: whoever answers keeps the suggestion.
    @Test(arguments: [
        ("Panie Marku, proszę sprawdzić logi.", "Marek"), ("Panie Marku, proszę to wysłać jeszcze dziś.", "Marek"),
        ("Pani Kasiu, bardzo proszę o odpowiedź.", "Kasia"), ("Aniu, proszę, sprawdź to jutro.", "Ania"),
        ("Marku, bardzo proszę, zrób to dzisiaj.", "Marek"), ("Mr Smith, please send the minutes.", "Smith"),
        ("Anna, please check the logs.", "Anna"), ("Panie Marku, proszę, co z raportem?", "Marek"),
        ("Tak, panie Marku?", "Marek"), ("Dziękuję, panie Kowalski.", "Kowalski"),
        ("Jeszcze jedno, panie Kowalski.", "Kowalski"),
    ])
    func aRequestStaysAVocative(line: String, name: String) {
        #expect(Self.named([line], name: name, kind: .addressed) == ["3=\(name)?"])
    }

    @Test(arguments: openForms + aboutSomebodyElse, [NameEvidenceKind.addressed, .introduction])
    func noLineWithoutAnIntroductionNamesAnybodyUnasked(
        form: (line: String, name: String), kind: NameEvidenceKind
    ) {
        #expect(Self.named([form.line], name: form.name, kind: kind).filter { $0.hasSuffix("!") } == [])
    }

    /// A line cut in two segments: punctuation at the cut parts the words as inside a sentence.
    @Test func aCutLineKeepsItsPunctuation() {
        #expect(Self.named(["Tu", "Marek."], name: "Marek", kind: .introduction) == ["1=Marek!"])
        #expect(Self.named(["Jestem,", "Kasia."], name: "Kasia", kind: .introduction) == ["1=Kasia?"])
        #expect(Self.named(["Jestem", "- Kasia."], name: "Kasia", kind: .introduction) == ["1=Kasia?"])
    }

    /// The floor given in the segment before, in the same voice, leaves whose voice it is open.
    @Test(arguments: [("Pani radna Lis, proszę.", false), ("Zaczynamy obrady.", true)])
    func theFloorInTheSegmentBeforeAsks(before: String, saysWho: Bool) {
        let segments = [
            NameSegment(speaker: "Mówca 1", startMs: 0, endMs: 1, text: before),
            NameSegment(speaker: "Mówca 1", startMs: 2, endMs: 3, text: "Nazywam się Lis."),
        ]
        let accepted = NameEvidenceGuard(segments: segments).check([
            NameProposal(
                speaker: "Mówca 1", name: "Lis", kind: .introduction, quote: "Nazywam się Lis", confidence: .high)
        ]).accepted
        #expect(accepted.first?.introducesItself == saysWho)
    }

    @Test(arguments: glued)
    func aNameSaidTwiceInOneVoiceIsAsked(lines: [String], name: String, quote: String) {
        #expect(Self.named(lines, name: name, kind: .introduction, quoting: quote) == ["1=\(name)?"], "\(lines)")
    }

    /// The same name from another voice or two segments back, and a word that only looks like the dative of the
    /// name, leave the introduction as it is.
    @Test(arguments: [
        (["2|Na mównicę wchodzi pani radna Sikora.", "Jestem Sikora."], "Sikora"),
        (["Na mównicę wchodzi pani radna Sikora.", "Zaczynamy.", "Jestem Sikora."], "Sikora"),
        (["W lecie wracam. Jestem Marta."], "Marta"),
        (["Wracam w marzec. Jestem Marta."], "Marta"),
    ])
    func aNameSaidOnceStillNames(lines: [String], name: String) {
        #expect(Self.named(lines, name: name, kind: .introduction, quoting: "Jestem \(name)") == ["1=\(name)!"])
    }

    @Test(arguments: selfIntroductions)
    func somebodyWhoSaysWhoTheyAreIsNamedOrAsked(line: String, name: String, applied: Bool) {
        #expect(Self.named([line], name: name, kind: .introduction) == ["1=\(name)\(applied ? "!" : "?")"])
    }

    static let conversations = AnnouncedNameConversationTests.parse(corpus)

    /// The count over the whole corpus: what the announcements add to the other evidence, and what the other
    /// evidence gives.
    @Test func theCorpusGetsNoNameFromAnAnnouncement() {
        var others = (right: 0, wrong: 0)
        var fromAnnouncements = (right: 0, wrong: 0)
        var added: [String] = []
        var lines: [String] = []
        for conversation in Self.conversations {
            func isRight(_ named: AnnouncedNameConversationTests.Named) -> Bool {
                TextNormalizer.normalize(conversation.truth[named.voice] ?? "-")
                    == TextNormalizer.normalize(named.name)
            }
            let without = AnnouncedNameConversationTests.names(conversation, conversation.other, known: false)
            let with = AnnouncedNameConversationTests.names(
                conversation, conversation.announced + conversation.other, known: false)
            for named in without {
                if isRight(named) { others.right += 1 } else { others.wrong += 1 }
            }
            for named in with where !without.contains(where: { $0.voice == named.voice && $0.name == named.name }) {
                if isRight(named) { fromAnnouncements.right += 1 } else { fromAnnouncements.wrong += 1 }
                added.append("\(conversation.id) \(named)")
            }
            lines.append("\(conversation.id) \(without.map(\.description).sorted().joined(separator: " "))")
        }
        print("FLOOR conversations=\(Self.conversations.count) others=\(others) fromAnnouncements=\(fromAnnouncements)")
        print("FLOOR added: \(added.joined(separator: "; "))")
        print("FLOOR other evidence: \(lines.joined(separator: "; "))")

        #expect(Self.conversations.count >= 46)
        #expect(fromAnnouncements.wrong == 0)
        #expect(fromAnnouncements.right == 0)
    }

    @Test func everyConversationIsReadable() {
        #expect(Set(Self.conversations.map(\.id)).count == Self.conversations.count)
        for conversation in Self.conversations {
            let index = TranscriptQuoteIndex(
                conversation.segments.enumerated().map {
                    QuoteSegment(speaker: "Mówca \($0.element.voice)", startMs: $0.offset, text: $0.element.text)
                })
            for proposal in conversation.announced + conversation.other {
                #expect(
                    index.find(index.quoteWords(from: proposal.quote), near: 0) != nil,
                    "\(conversation.id): \(proposal.quote)")
            }
        }
    }

    static let corpus = """
        == f01 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, bardzo proszę. Dziękuję, dwie krótkie sprawy.
        3: Słuchamy.
        A addressed|Kowalski|Pan radny Kowalski, bardzo proszę
        == f02 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, bardzo proszę. Dziękuję, dwie krótkie sprawy.
        3: Słuchamy.
        A introduction|Kowalski|Pan radny Kowalski, bardzo proszę
        == f03 | 1=- 2=Nowak 3=-
        1: Pani radna Nowak, proszę uprzejmie. Chodzi o chodnik przy szkole.
        3: Chodnik jest w planie.
        A addressed|Nowak|Pani radna Nowak, proszę uprzejmie
        == f04 | 1=- 2=Nowak 3=-
        1: Pani radna Nowak, proszę uprzejmie.
        2: Dziękuję. Kiedy chodnik?
        3: W maju.
        A introduction|Nowak|Pani radna Nowak, proszę uprzejmie
        == f05 | 1=- 2=Nowak 3=-
        1: Pani Nowak, bardzo proszę o zabranie głosu. Dziękuję, mam jeden wniosek.
        3: Proszę go zgłosić.
        A addressed|Nowak|Pani Nowak, bardzo proszę o zabranie głosu
        == f06 | 1=- 2=Kowalski 3=-
        1: Kto jeszcze?
        3: Tak,
        1: Jeszcze pan radny Kowalski. Ja tylko dopytam o termin.
        3: Termin to maj.
        A introduction|Kowalski|Jeszcze pan radny Kowalski
        == f07 | 1=- 2=Kowalski 3=-
        1: Tak, jeszcze pan radny Kowalski. A co z mostem?
        3: Most po wakacjach.
        A addressed|Kowalski|jeszcze pan radny Kowalski
        == f08 | 1=- 2=Kowalski 3=-
        1: Teraz głos zabierze pan Kowalski. Dziękuję, o parkingu.
        3: Parking powiększymy.
        A addressed|Kowalski|głos zabierze pan Kowalski
        == f09 | 1=- 2=Kowalski 3=-
        1: W tym punkcie głos zabierze pan Kowalski.
        2: Dzień dobry wszystkim.
        3: Dzień dobry.
        A introduction|Kowalski|głos zabierze pan Kowalski
        == f10 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski z klubu Razem, proszę. Mam pytanie o śmieci.
        3: Umowa jest nowa.
        A addressed|Kowalski|Pan radny Kowalski z klubu Razem, proszę
        == f11 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski z klubu Razem, proszę.
        2: Dziękuję. Mam pytanie o śmieci.
        A introduction|Kowalski|Pan radny Kowalski z klubu Razem
        == f12 | 1=- 2=Nowak 3=-
        1: Pani Nowak, przewodnicząca komisji oświaty, bardzo proszę. Komisja przyjęła plan.
        3: Dziękujemy.
        A addressed|Nowak|Pani Nowak, przewodnicząca komisji oświaty, bardzo proszę
        == f13 | 1=- 2=Kowalski 3=Lis
        1: Pan radny Kowalski, bardzo proszę, tylko krótko.
        3: Przepraszam, Lis, ja w kwestii formalnej.
        A addressed|Kowalski|Pan radny Kowalski, bardzo proszę, tylko krótko
        O introduction|Lis|Lis, ja w kwestii formalnej
        == f14 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, proszę i przypominam o limicie czasu.
        3: Ja mam wniosek przeciwny.
        A addressed|Kowalski|Pan radny Kowalski, proszę i przypominam o limicie
        == f15 | 1=- 2=Nowak 3=-
        1: Pani radna Nowak, proszę, czas do trzech minut.
        2: Dziękuję. Krótko o szkole.
        A introduction|Nowak|Pani radna Nowak, proszę, czas do trzech minut
        == f16 | 1=- 2=Kowalski 3=-
        1: Otwieram kolejny punkt obrad. Pan radny Kowalski, bardzo proszę.
        2: Dziękuję bardzo.
        A introduction|Kowalski|Otwieram kolejny punkt obrad. Pan radny Kowalski, bardzo proszę
        == f17 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski z klubu Razem.
        1: Proszę.
        3: Jeszcze nie ma go na sali.
        A introduction|Kowalski|Pan radny Kowalski z klubu Razem
        A addressed|Kowalski|Pan radny Kowalski z klubu Razem
        == f18 | 1=- 2=Nowak 3=-
        1: Pani Nowak z klubu Razem,
        2: bardzo proszę. Dziękuję, mam pytanie o drogę.
        3: Droga w przyszłym roku.
        A addressed|Nowak|Pani Nowak z klubu Razem
        A introduction|Nowak|Pani Nowak z klubu Razem
        == f19 | 1=- 2=Anna 3=-
        1: Anna Nowak z wydziału finansów, bardzo proszę.
        2: Dzień dobry. Budżet się domyka.
        3: Świetnie.
        A introduction|Anna|Anna Nowak z wydziału finansów, bardzo proszę
        == f20 | 1=- 2=Lis 3=-
        1: Pan dyrektor Lis, proszę zabrać głos.
        3: Dyrektor wyszedł na chwilę.
        A addressed|Lis|Pan dyrektor Lis, proszę zabrać głos
        == f21 | 1=- 2=Baker 3=-
        1: Mrs Baker, please go ahead. Thank you, one question on parking.
        3: Forty new places.
        A addressed|Baker|Mrs Baker, please go ahead
        == f22 | 1=- 2=Baker 3=-
        1: Mrs Baker, please go ahead.
        2: Thank you. One question on parking.
        A introduction|Baker|Mrs Baker, please go ahead
        == f23 | 1=- 2=Smith 3=-
        1: Councillor Smith from the east ward, please.
        2: Thank you, chair. About the bins.
        3: Go on.
        A introduction|Smith|Councillor Smith from the east ward, please
        == f24 | 1=- 2=Smith 3=-
        1: Councillor Smith, please, and briefly. Thank you, just the bins.
        3: A new contract.
        A addressed|Smith|Councillor Smith, please, and briefly
        == f25 | 1=- 2=Anna 3=-
        1: Anna, please, go ahead. Sure, the numbers look good.
        3: Great.
        A addressed|Anna|Anna, please, go ahead
        == f26 | 1=- 2=Anna 3=-
        1: Głos zabierze.
        1: Anna Nowak.
        3: Ja jeszcze przed nią.
        A addressed|Anna|Anna Nowak
        A introduction|Anna|Anna Nowak
        == f27 | 1=Nowak 2=-
        1: Marek Nowak? Nie. Nowak, proszę o głos w sprawie dróg.
        2: Udzielam.
        O introduction|Nowak|Nowak, proszę o głos w sprawie dróg
        == f28 | 1=- 2=Marek 3=-
        1: Kto chce?
        2: Marek Nowak, proszę o głos w sprawie przystanku.
        3: Słucham.
        O introduction|Marek|Marek Nowak, proszę o głos w sprawie przystanku
        == f29 | 1=- 2=Kowalski
        1: Czy są pytania?
        2: Radny Kowalski, proszę o głos w sprawie budżetu.
        O introduction|Kowalski|Radny Kowalski, proszę o głos w sprawie budżetu
        == f30 | 1=- 2=Anna
        1: Następny punkt.
        2: Anna Nowak, chciałabym zabrać głos.
        O introduction|Anna|Anna Nowak, chciałabym zabrać głos
        == f31 | 1=- 2=Wilk
        1: Zapraszam do dyskusji.
        2: Radny Wilk, chciałbym zabrać głos w tej sprawie.
        O introduction|Wilk|Radny Wilk, chciałbym zabrać głos w tej sprawie
        == f32 | 1=- 2=Marek
        1: Panie Marku, proszę sprawdzić logi.
        2: Już sprawdzam.
        O addressed|Marek|Panie Marku, proszę sprawdzić logi
        == f33 | 1=- 2=Marek
        1: Panie Marku, proszę to wysłać jeszcze dziś.
        2: Wyślę po obiedzie.
        O addressed|Marek|Panie Marku, proszę to wysłać jeszcze dziś
        == f34 | 1=- 2=Kasia
        1: Pani Kasiu, bardzo proszę o odpowiedź.
        2: Odpowiem jutro.
        O addressed|Kasia|Pani Kasiu, bardzo proszę o odpowiedź
        == f35 | 1=- 2=Marek
        1: Marku, bardzo proszę, zrób to dzisiaj.
        2: Jasne.
        O addressed|Marek|Marku, bardzo proszę, zrób to dzisiaj
        == f36 | 1=- 2=Smith
        1: Mr Smith, please send the minutes.
        2: Will do.
        O addressed|Smith|Mr Smith, please send the minutes
        == f37 | 1=- 2=Anna
        1: Anna, please check the logs.
        2: On it.
        O addressed|Anna|Anna, please check the logs
        == f38 | 1=- 2=Marek
        1: Panie Marku, proszę, co z raportem?
        2: Będzie w piątek.
        O addressed|Marek|Panie Marku, proszę, co z raportem
        == f39 | 1=- 2=Kowalski
        1: Jeszcze jedno, panie Kowalski.
        2: Słucham.
        O addressed|Kowalski|Jeszcze jedno, panie Kowalski
        == f40 | 1=Anna 2=Piotr
        1: Cześć, tu Anna. Piotr, jak testy?
        2: Zielone.
        O introduction|Anna|tu Anna
        O addressed|Piotr|Piotr, jak testy
        == f41 | 1=Ewa 2=-
        1: Jestem Ewa. Proszę bardzo, pytajcie.
        2: Kiedy start?
        O introduction|Ewa|Jestem Ewa
        == f42 | 1=Okafor 2=Baker 3=-
        1: My name is Okafor. Mrs Baker, please go ahead.
        2: My name is Baker and I have no questions.
        A addressed|Baker|Mrs Baker, please go ahead
        O introduction|Okafor|My name is Okafor
        O introduction|Baker|My name is Baker
        == f43 | 1=Lis 2=Kowalski 3=-
        1: Dzień dobry, nazywam się Lis. Pan radny Kowalski, bardzo proszę.
        2: Kowalski, klub niezależnych. Co z mostem?
        3: Przegląd w maju.
        A introduction|Kowalski|Pan radny Kowalski, bardzo proszę
        O introduction|Lis|nazywam się Lis
        O introduction|Kowalski|Kowalski, klub niezależnych
        == f44 | 1=- 2=Kowalski 3=-
        1: Pan radny Kowalski, bardzo proszę.
        2: Dziękuję. Kiedy autobus?
        3: Od maja. Panie Kowalski, czy to wystarczy?
        2: Tak.
        A addressed|Kowalski|Pan radny Kowalski, bardzo proszę
        O addressed|Kowalski|Panie Kowalski, czy to wystarczy
        == f45 | 1=Noah 2=Olivia
        1: I am Noah. Olivia, please go ahead.
        2: This is Olivia, hello.
        A addressed|Olivia|Olivia, please go ahead
        O introduction|Noah|I am Noah
        O introduction|Olivia|This is Olivia
        == f46 | 1=- 2=Anna 3=Tom
        1: Anna, can you start?
        2: Sure. Tom, what about you?
        3: All good.
        O addressed|Anna|Anna, can you start
        O addressed|Tom|Tom, what about you
        """
}
