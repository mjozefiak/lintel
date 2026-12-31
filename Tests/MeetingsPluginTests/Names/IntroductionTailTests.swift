import Testing

@testable import MeetingsPlugin

/// Invented lines, Polish and English, through the guard and the resolver. A segment ends at `|`.
/// The first group of each language is somebody introducing themselves as people do when a meeting starts; the
/// second has the words of an introduction, or the name a second time, and may only be asked about.
@Suite struct IntroductionTailTests {
    /// `line` as segments of one voice (one starting with "2:" is another's), the name the model gives, where the
    /// line has more than the introduction what the model quotes, and what is expected: "!" the name is given, "?"
    /// it is asked about, "-" nothing.
    struct Line: CustomTestStringConvertible, Sendable {
        var line: String
        var name: String
        var quote: String?
        var expected: String

        var testDescription: String { line }
    }

    static func named(_ line: String, _ name: String, _ quote: String? = nil) -> Line {
        Line(line: line, name: name, quote: quote, expected: "!")
    }

    static func asked(_ line: String, _ name: String, _ quote: String? = nil) -> Line {
        Line(line: line, name: name, quote: quote, expected: "?")
    }

    static func nothing(_ line: String, _ name: String) -> Line {
        Line(line: line, name: name, quote: nil, expected: "-")
    }

    static func outcome(_ line: Line) -> String {
        let parts = line.line.split(separator: "|").map { part in
            part.hasPrefix("2:") ? (voice: 2, text: String(part.dropFirst(2))) : (voice: 1, text: String(part))
        }
        let segments = parts.enumerated().map { index, part in
            NameSegment(
                speaker: "Mówca \(part.voice)", startMs: index * 10_000, endMs: index * 10_000 + 9_000,
                text: part.text)
        }
        let accepted = NameEvidenceGuard(segments: segments).check([
            NameProposal(
                speaker: "Mówca 1", name: line.name, kind: .introduction,
                quote: line.quote ?? parts.map(\.text).joined(separator: " "), confidence: .high)
        ]).accepted
        let results = SpeakerNameResolver.resolve(
            SpeakerNameRequest(
                mode: .diarized,
                clusters: [1, 2].map {
                    SpeakerNameCluster(
                        id: $0, channel: .system, isSelf: false, label: "Mówca \($0)", source: .default,
                        status: .suggested)
                },
                evidence: accepted, knownNames: [],
                segmentClusters: Dictionary(
                    uniqueKeysWithValues: parts.enumerated().map { ($0.offset, $0.element.voice) })
            ))
        guard let resolution = results.first(where: { $0.cluster == 1 }) else { return "-" }
        if resolution.status == .applied { return "!" }
        return resolution.suggestedName == nil ? "-" : "?"
    }

    static let polishOwn: [Line] = [
        named("Cześć, jestem Anna.", "Anna"),
        named("Dzień dobry, nazywam się Marek Nowak.", "Marek Nowak"),
        named("Hej, tu Ola z marketingu.", "Ola"),
        named("Dzień dobry wszystkim, jestem Piotr, jestem programistą.", "Piotr"),
        named("Cześć, tu Kasia, słyszycie mnie?", "Kasia"),
        named("Jestem Tomek i pracuję w dziale IT.", "Tomek"),
        named("Dzień dobry, Kowalski z tej strony.", "Kowalski"),
        named("Nazywam się Ewa Lis i odpowiadam za sprzedaż.", "Ewa Lis"),
        named("Cześć, jestem Bartek z firmy Acme.", "Bartek"),
        named("Witam, z tej strony Monika.", "Monika"),
        named("Jestem Julia, będę dziś prowadzić spotkanie.", "Julia"),
        named("Ja jestem Michał, od strony klienta.", "Michał"),
        named("Siema, tu Kuba.", "Kuba"),
        named("Dzień dobry, jestem Dorota z księgowości.", "Dorota"),
        named("Mam na imię Igor.", "Igor"),
        named("Cześć wszystkim, jestem Natalia, product manager.", "Natalia"),
        named("Dzień dobry, mówi Wiktor Baran z działu prawnego.", "Wiktor Baran"),
        named("Jestem Artur, zajmuję się wdrożeniami.", "Artur"),
        named("To ja może zacznę, jestem Paweł.", "Paweł"),
        named("Nazywam się Zofia i jestem tu nowa.", "Zofia"),
        named("Hej, jestem Magda, dołączyłam w zeszłym tygodniu.", "Magda"),
        asked("Tu Grzegorz z działu sprzedaży, miło mi.", "Grzegorz"),
        named("Dzień dobry państwu, nazywam się Robert Wilk, reprezentuję spółdzielnię.", "Robert Wilk"),
        named("Cześć, jestem Ola i będę notować.", "Ola"),
        named("Jestem Szymon.", "Szymon"),
        asked("Cześć, tu Adam, trochę się spóźniłem.", "Adam"),
    ]

    static let polishOther: [Line] = [
        asked("Halo, tu Ewa, prawda?", "Ewa"),
        asked("Tu Ewa z finansów, ona wam pokaże.", "Ewa"),
        asked("Tu Tomek z marketingu, on zaraz wszystko wyjaśni.", "Tomek"),
        asked("To jest Anna.", "Anna"),
        asked("Tu Marek, nasz nowy grafik.", "Marek"),
        asked("Tu Kasia ma rację.", "Kasia"),
        nothing("Jestem u Marka.", "Marek"),
        nothing("Jestem Anny zastępcą.", "Anna"),
        asked("Tu Adam, prawda?", "Adam"),
        asked("Tu Jan, który opowie o kosztach.", "Jan"),
        asked("A tu Ola pokaże slajdy.", "Ola"),
        asked("Z tej strony Marek i jego ludzie, a po drugiej my.", "Marek"),
        asked("Tu Piotr z działu IT dziś zaprezentuje.", "Piotr"),
        asked("Tu Zosia, przedstaw się państwu.", "Zosia"),
        asked("Tu Bartek, będzie mówił o testach.", "Bartek"),
        asked("Tu Iza, chyba?", "Iza"),
        asked("Mówi Wojtek, prezes.", "Wojtek"),
        asked("Tu Kamil, możesz zaczynać.", "Kamil"),
        asked("Tu Olek z serwisu, zaraz wam wszystko pokaże.", "Olek"),
        asked("Tu Basia, a tu Kuba.", "Basia", "Tu Basia"),
        asked("Proszę, pani Ewo. Dzień dobry, nazywam się Ewa Lis.", "Ewa Lis", "nazywam się Ewa Lis"),
        asked("Nazywam się Ewa Lis.|Dziękuję, pani Ewo, zaczynamy.", "Ewa Lis", "Nazywam się Ewa Lis"),
        asked("Dziękujemy panu Kowalskiemu. Nazywam się Kowalski.", "Kowalski", "Nazywam się Kowalski"),
        asked("Jestem Krawiec.|Pana Krawca prosimy o głos.", "Krawiec", "Jestem Krawiec"),
        asked("Moniko, twoja kolej. Jestem Monika.", "Monika", "Jestem Monika"),
        asked("Kacpra poproszę.|Jestem Kacper.", "Kacper", "Jestem Kacper"),
        asked("Tu Ewa. Ona poprowadzi dalej.", "Ewa", "Tu Ewa"),
        asked("Tu Darek. On dołączył do nas w maju.", "Darek", "Tu Darek"),
        asked("Powiedz po prostu: jestem Wojtek z serwisu.", "Wojtek"),
        named("Mówi Kowalski.", "Kowalski"),
    ]

    static let englishOwn: [Line] = [
        named("Hi, I'm Anna.", "Anna"),
        named("Hello everyone, my name is Mark Turner.", "Mark Turner"),
        named("Hey, this is Olivia from sales.", "Olivia"),
        named("I'm Ethan, I work on the design team.", "Ethan"),
        named("Hi all, it's Ruby.", "Ruby"),
        named("Good morning, Patel here from finance.", "Patel"),
        named("Tom speaking.", "Tom"),
        named("I'm Jacob and I look after the servers.", "Jacob"),
        named("Hi, I'm Chloe, I'm the project manager.", "Chloe"),
        named("My name's Ellie and I work on support.", "Ellie"),
        named("Morning, Leo here.", "Leo"),
        named("So, I'm Harry and I'm new here.", "Harry"),
        named("Hello, this is Isabel, can you hear me?", "Isabel"),
        named("I am Noah, from the product team.", "Noah"),
        named("Hi, I'm Lucy, nice to meet you.", "Lucy"),
        asked("Hey everyone, Sam here, I'll be taking notes.", "Sam"),
        named("I'm Grace and I'll be running today's meeting.", "Grace"),
        asked("This is James from Acme.", "James"),
        named("Hi, I'm Emma, I lead marketing.", "Emma"),
        named("Hello, I'm Daniel with the London office.", "Daniel"),
        asked("Yeah, this is Priya, sorry I'm late.", "Priya"),
        named("Hi, my name is Omar and I'm a developer.", "Omar"),
        named("I'm Sophie, head of HR.", "Sophie"),
        named("Good afternoon, it's Ben from engineering.", "Ben"),
        named("Hi there, I'm Kate.", "Kate"),
        named("Thanks for having me, I'm Hubert.", "Hubert"),
    ]

    static let englishOther: [Line] = [
        asked("It's Tom, isn't it?", "Tom"),
        asked("Hello, this is Tom, right?", "Tom"),
        asked("This is Tom from design, he will show you the mockups.", "Tom"),
        asked("This is Tom, the new designer.", "Tom"),
        asked("Tom here from design will walk you through it.", "Tom"),
        asked("Anna here with me has the numbers.", "Anna"),
        asked("It's Anna from finance next.", "Anna"),
        asked("This is Tom. He joins us from the London office.", "Tom", "This is Tom"),
        asked("This is Tom's screen.", "Tom"),
        asked("I'm with Anna on this one.", "Anna"),
        asked("I'm Tom's manager.", "Tom"),
        asked("This is Sarah who runs support.", "Sarah"),
        asked("This is Ben, our new hire.", "Ben"),
        asked("This is Anna and she will present.", "Anna"),
        asked("Anna speaking next, after the break.", "Anna"),
        asked("It's Tom, I think.", "Tom"),
        asked("This is Priya, I'll let her introduce herself.", "Priya"),
        asked("Noah here will take the next one.", "Noah"),
        asked("This is Grace from marketing, you've met.", "Grace"),
        asked("This is Kate with the report.", "Kate"),
        asked("Thank you, Mr Patel. My name is Patel.", "Patel", "My name is Patel"),
        asked("My name is Patel.|Thanks, Patel, go on.", "Patel", "My name is Patel"),
        asked("This is Omar. She is not here yet.", "Omar", "This is Omar"),
        asked("This is Liam, sitting next to me.", "Liam"),
        named("The script goes: hello, my name is Laura.", "Laura"),
        named("This is Tom.", "Tom"),
    ]

    /// Sentences that say "I" themselves: they go on freely.
    static let saidOfThemselves: [Line] = [
        named("Jestem Michał, kieruję zespołem wdrożeń.", "Michał"),
        named("Jestem Krzysztof i zajmuję się testami.", "Krzysztof"),
        named("Cześć, jestem Marta, od niedawna w firmie.", "Marta"),
        named("Dzień dobry, nazywam się Paweł Zając, reprezentuję dostawcę.", "Paweł Zając"),
        named("Mam na imię Kinga i będę dziś notować.", "Kinga"),
        named("Hej, jestem Olek, ten nowy od analityki.", "Olek"),
        named("Jestem Beata, słyszycie mnie?", "Beata"),
        named("Nazywam się Dawid, jestem po stronie klienta od marca.", "Dawid"),
        named("I'm Rachel, I lead the data team.", "Rachel"),
        named("I'm Lucas, the new intern.", "Lucas"),
        named("Hi, I am Nora, I handle procurement.", "Nora"),
        named("My name is Victor Hale and I run operations.", "Victor Hale"),
        named("I'm Dana, can you hear me?", "Dana"),
        named("Hello, I'm Marcus, joining from the Berlin office.", "Marcus"),
        named("My name's Tessa, I've been here two weeks.", "Tessa"),
        named("I'm Owen, nice to meet you all.", "Owen"),
        asked("Jestem Tomek, prawda?", "Tomek"),
        asked("Nie jestem Marek, on będzie później.", "Marek"),
        asked("Załóżmy, powiedzmy: jestem Adam.", "Adam"),
        nothing("Jestem Anny zastępcą.", "Anna"),
        asked("Klient powiedział: jestem Robert i chcę zwrotu.", "Robert"),
        asked("Jestem Kasia, powiedziała wczoraj przez telefon.", "Kasia"),
        asked("Proszę, pani Ewo. Jestem Ewa.", "Ewa", "Jestem Ewa"),
        asked("I'm Tom's manager, for what it's worth.", "Tom"),
        asked("I'm not Peter, Peter is out today.", "Peter"),
        asked("If, say, I'm Anna, what do I click?", "Anna"),
        asked("I'm Chris, right?", "Chris"),
        asked("He said: I'm George and I want a refund.", "George"),
        asked("I am Liam's replacement until June.", "Liam"),
        asked("My name is Patel.|Thanks, Patel, go on.", "Patel", "My name is Patel"),
    ]

    /// Sentences that may speak of somebody else: almost nothing may follow the name.
    static let mayBeAboutAnother: [Line] = [
        named("Cześć, tu Ola z marketingu.", "Ola"),
        named("Hej, tu Kuba.", "Kuba"),
        named("Dzień dobry, Nowicka z tej strony.", "Nowicka"),
        named("Z tej strony Paweł z działu IT.", "Paweł"),
        named("Dzień dobry, mówi Baran z firmy Orbis.", "Baran"),
        named("Tu Ania, słychać mnie?", "Ania"),
        asked("Cześć, tu Darek, jestem z finansów.", "Darek"),
        named("Halo, tu Monika z księgowości, czy mnie słychać?", "Monika"),
        named("Hi, this is Dave from sales.", "Dave"),
        named("Hello, it's Nina.", "Nina"),
        named("Megan here.", "Megan"),
        named("Oliver speaking.", "Oliver"),
        named("This is Ruth from the support team.", "Ruth"),
        named("Hey, it's Carl, can you hear me?", "Carl"),
        named("Morning, Jess here, from legal.", "Jess"),
        asked("Hi, this is Amy, I look after the budget.", "Amy"),
        asked("Tu Marek z Kasią.", "Marek"),
        asked("Tu Basia z Wigilii.", "Basia"),
        asked("Tu Ewa i ja, siedzimy razem w salce.", "Ewa"),
        asked("Tu Adam, prawda?", "Adam"),
        asked("Tu Kamil, z którym jutro pracujecie.", "Kamil"),
        asked("A tu Zosia z marketingu.", "Zosia"),
        asked("Tu Piotr z działu IT dziś nie dotrze.", "Piotr"),
        asked("It's Tom from Friday.", "Tom"),
        asked("Ben speaking with Anna.", "Ben"),
        asked("It's Tom and I on the call today.", "Tom"),
        asked("This is Tom, and I'm Kate.", "Tom"),
        asked("This is Sam with the data.", "Sam"),
        asked("It's Tom, I'll put you through.", "Tom"),
        asked("This is Hana. She starts Monday.", "Hana", "This is Hana"),
    ]

    /// One or two lines for each condition of the rules.
    static let conditions: [Line] = [
        // Point 4: "which" asks about no person.
        named("Which one? This is Sarah.", "Sarah"),
        // Words said only of themselves go on to anybody, but not to a thing of theirs or to somebody's words.
        named("I'm Tom. He is our manager.", "Tom", "I'm Tom"),
        named("Jestem Ewa, a on prowadzi.", "Ewa"),
        asked("I'm Anna Smith's assistant.", "Anna"),
        named("I'm Tom, so it's Anna next.", "Tom"),
        asked("I'm George, he said.", "George"),
        asked("Gdyby co, jestem Adam.", "Adam"),
        asked("Powiedz mu, jestem Adam.", "Adam"),
        asked("Nie jestem Tomek.", "Tomek"),
        asked("I'm not Tom.", "Tom"),
        // A check of the sound, as a whole and after punctuation; any other question asks.
        named("Jestem Ola z marketingu, czy mnie słychać?", "Ola"),
        asked("Jestem Ola, czy mnie ktoś słyszy?", "Ola"),
        asked("Jestem Ola, słyszycie mnie dobrze?", "Ola"),
        asked("Tu Ola słychać mnie?", "Ola"),
        asked("This is Tom, can you hear him?", "Tom"),
        named("Jestem Ola, czy mnie słyszycie?", "Ola"),
        named("Jestem Ola, słyszysz mnie?", "Ola"),
        named("I'm Sam, can everyone hear me?", "Sam"),
        named("I'm Sam, I just want to say hello.", "Sam"),
        named("Tu Ewa z agencji Beta.", "Ewa"),
        asked("Gdybym, przyjmijmy, jestem Adam.", "Adam"),
        asked("Jeśli, przyjmijmy, jestem Adam.", "Adam"),
        asked("Jakby, przyjmijmy, jestem Adam.", "Adam"),
        asked("Jeżeli, przyjmijmy, jestem Adam.", "Adam"),
        asked("Powiedzcie jej, jestem Adam.", "Adam"),
        asked("Suppose, for a moment, I'm Adam.", "Adam"),
        asked("Imagine, for a moment, I'm Adam.", "Adam"),
        // A department or a company after "z" or "from".
        named("Tu Ewa, z finansów.", "Ewa"),
        named("Cześć, tu Ewa z firmy Nowak Design.", "Ewa"),
        asked("This is Tom from the.", "Tom"),
        asked("This is Tom from Acme team.", "Tom"),
        asked("This is Tom from team, Acme.", "Tom"),
        asked("This is Tom from team upstairs.", "Tom"),
        asked("This is Tom from, sales.", "Tom"),
        asked("This is Tom with marketing.", "Tom"),
        asked("This is Tom here now.", "Tom"),
        // The voice's next sentence.
        asked("This is Tom. And he joins us in May.", "Tom", "This is Tom"),
        asked("This is Tom. She joins us in May.", "Tom", "This is Tom"),
        named("This is Tom.|2:He joins us in May.", "Tom", "This is Tom"),
        // A question, and somebody else later in the sentence.
        asked("Jestem Anna, z finansów?", "Anna"),
        asked("This is Tom, I'll let him explain.", "Tom"),
        asked("Tu Ewa, jestem jej zastępczynią.", "Ewa"),
        // A first person.
        named("Jestem Anna i ja dzisiaj prowadzę.", "Anna"),
        asked("This is Tom and I will start.", "Tom"),
        asked("Tu Ewa, jestem z finansów.", "Ewa"),
        asked("Tu Ola, będę notować.", "Ola"),
        asked("Tu Ola i będę notować.", "Ola"),
        asked("Hey, it's Sam, I'm on support.", "Sam"),
        asked("Hey, it's Sam, I'll start.", "Sam"),
        asked("Tu Ewa i.", "Ewa"),
        // The speaker's own forms after the name.
        named("It's Anna here.", "Anna"),
        named("Tu Marek z tej strony.", "Marek"),
        // A department or a company.
        named("This is Tom from design.", "Tom"),
        named("This is Anna from the sales team.", "Anna"),
        named("Cześć, tu Ola ze spółki Acme.", "Ola"),
        asked("This is Tom from sales I'll start.", "Tom"),
        asked("This is Tom about marketing.", "Tom"),
        asked("This is Tom from upstairs.", "Tom"),
        asked("This is Tom from, design.", "Tom"),
        asked("This is Tom from design, Anna.", "Tom"),
        asked("Tu Ewa z, jestem pewna.", "Ewa"),
        // The name said again: the next segment, and only the same voice's.
        named("Nazywam się Ewa Lis.|2:Dziękuję, pani Ewo.", "Ewa Lis", "Nazywam się Ewa Lis"),
        named("Nazywam się Ewa Lis.|…", "Ewa Lis", "Nazywam się Ewa Lis"),
        named("…|Nazywam się Ewa Lis.", "Ewa Lis", "Nazywam się Ewa Lis"),
        // A segment without words takes no other one's place in what is read.
        asked("Nazywam się Ewa Lis. Dziękuję, pani Ewo.|…", "Ewa Lis", "Nazywam się Ewa Lis"),
        named("2:Dzień dobry, pani Ewo.|…|Nazywam się Ewa Lis.", "Ewa Lis", "Nazywam się Ewa Lis"),
        // Another word of the same name, a lowercase word, a name of two letters.
        named("Jestem Jan Janowski.", "Jan Janowski"),
        named("Jestem Marta. Wracam w marzec.", "Marta", "Jestem Marta"),
        named("Jestem Jo. Jobs are next.", "Jo", "Jestem Jo"),
        asked("Mikrofon dajemy Marcie. Jestem Marek.", "Marek", "Jestem Marek"),
        // The vocative of a three-letter name, and words that are none.
        asked("Jestem Ewa. Ewo, słuchamy.", "Ewa", "Jestem Ewa"),
        asked("Jestem Ola. Olu, masz głos.", "Ola", "Jestem Ola"),
        asked("Jestem Ala. Ale pięknie.", "Ala", "Jestem Ala"),
        named("Jestem Anna. Ano właśnie.", "Anna", "Jestem Anna"),
        named("I'm Tom. Too bad.", "Tom", "I'm Tom"),
        named("Jestem Ewa. Ewentualnie później.", "Ewa", "Jestem Ewa"),
        named("Jestem Ewa. Oto plan.", "Ewa", "Jestem Ewa"),
        named("Jestem Ula. Ulm to ładne miasto.", "Ula", "Jestem Ula"),
    ]

    @Test(arguments: polishOwn + englishOwn)
    func somebodyWhoIntroducesThemselvesIsNamedOrAsked(line: Line) {
        #expect(Self.outcome(line) == line.expected)
    }

    @Test(arguments: polishOther + englishOther)
    func wordsAboutSomebodyElseAreAskedAbout(line: Line) {
        #expect(Self.outcome(line) == line.expected)
    }

    /// Four things that make an introduction only a question, each with one that still names.
    static let onlyAsked: [Line] = [
        // The voice's next sentence says who it is.
        asked("Tu Tomek. Jestem Kasia.", "Tomek", "Tu Tomek"),
        asked("Jestem Marek. Nazywam się Ewa.", "Marek", "Jestem Marek"),
        named("Tu Ola. Jestem z marketingu.", "Ola", "Tu Ola"),
        asked("This is Tom. I'm Kate.", "Tom", "This is Tom"),
        asked("This is Tom. I'm Mrs Baker.", "Tom", "This is Tom"),
        named("I'm Rachel. I'm new here.", "Rachel", "I'm Rachel"),
        named("This is Tom.|2:I'm Kate.", "Tom", "This is Tom"),
        asked("Tu Tomek. Jestem pan Nowak.", "Tomek", "Tu Tomek"),
        // Somebody's thing.
        asked("Jestem Mike'a zastępcą.", "Mike"),
        asked("Jestem Kasia i Mike'a mama.", "Kasia"),
        named("Jestem Kasia, Leona mama.", "Kasia"),
        asked("I'm James' manager, so send it to me.", "James"),
        asked("I'm Kate and Leo's mum.", "Kate"),
        asked("I'm Kate and Leo Smith's mum.", "Kate"),
        named("I'm Kate, Leo's mum.", "Kate"),
        named("I'm Kate and I'm new.", "Kate"),
        named("I'm Kate from Leo's team.", "Kate"),
        // A team named after somebody.
        asked("Jestem Team Ola, jej wersja jest lepsza.", "Ola"),
        asked("Jestem zespół Anna w tym sporze.", "Anna"),
        named("Tu nasz zespół, jestem Anna.", "Anna"),
        asked("I'm Team Anna on this one.", "Anna"),
        asked("I am team Tom here.", "Tom"),
        named("From the design team, I'm Anna.", "Anna"),
        // A supposed case or a rehearsed scene.
        asked("Wyobraźcie sobie, jestem Kasia, kupuję pierwszy raz.", "Kasia"),
        asked("Zróbmy scenkę. Jestem Marek, zły klient.", "Marek", "Jestem Marek"),
        named("Jestem Marek, zajmuję się sceną i światłem.", "Marek"),
        asked("Let's rehearse the call. I'm Tom, the angry customer.", "Tom", "I'm Tom"),
        asked("I'm Tom in this example, and you are the bank.", "Tom"),
        named("I'm Anna, I run the examples team.", "Anna"),
        named("2:Zróbmy scenkę.|Jestem Marek.", "Marek", "Jestem Marek"),
    ]

    /// Every word of the list of supposed cases.
    static let staged: [Line] = [
        asked("I'm Tom, let us pretend.", "Tom"), asked("I'm Tom, imagine that.", "Tom"),
        asked("I'm Tom for this role-play.", "Tom"), asked("I'm Tom for the example.", "Tom"),
        asked("Jestem Jan, wyobraź sobie.", "Jan"), asked("Przyjmijmy taki układ, jestem Jan.", "Jan"),
        asked("Jestem Jan, załóżmy.", "Jan"), asked("To taka scenka, jestem Jan.", "Jan"),
        asked("Na przykład jestem Jan.", "Jan"),
    ]

    @Test(arguments: onlyAsked + staged)
    func somethingBesideTheWordsMakesItAQuestion(line: Line) {
        #expect(Self.outcome(line) == line.expected)
    }

    @Test(arguments: saidOfThemselves + mayBeAboutAnother)
    func theTwoKindsOfWords(line: Line) {
        #expect(Self.outcome(line) == line.expected)
    }

    /// Whoever says "this is Tom, and I'm Kate" is at most Kate.
    @Test func aPresentationThenTheSpeakersOwnName() {
        #expect(Self.outcome(Self.asked("This is Tom, and I'm Kate.", "Tom")) == "?")
        #expect(Self.outcome(Self.named("This is Tom, and I'm Kate.", "Kate")) == "!")
    }

    @Test(arguments: conditions)
    func eachConditionHolds(line: Line) {
        #expect(Self.outcome(line) == line.expected)
    }

    /// No introduction is lost, at most four in ten only ask, and the only names given without asking to somebody
    /// else are the bare words and the quote, which read as an introduction does.
    @Test func theCountsStayInBounds() {
        let own = Self.polishOwn + Self.englishOwn
        let ownMarks = own.map(Self.outcome)
        #expect(!ownMarks.contains("-"))
        #expect(ownMarks.filter { $0 == "?" }.count * 10 <= own.count * 4)
        let named = (Self.polishOther + Self.englishOther).filter { Self.outcome($0) == "!" }.map(\.line)
        #expect(named == ["Mówi Kowalski.", "The script goes: hello, my name is Laura.", "This is Tom."])
    }
}
