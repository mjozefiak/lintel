import LintelKit
import Testing

@testable import MeetingsPlugin

/// The safety rules of the guard, attacked: D1 (an address only from the invite), V5 (a link only from the user's own
/// line) and rule 8 (hidden characters and caps), in every field the guard returns. Every name and address is
/// invented.
@Suite struct ActionGuardSafetyTests {
    private static let ownLink = "https://firma.example/Raport?id=Ab1"

    /// The user is Marta; Ola is the other speaker and says an address and a link; Marta says one of each too.
    private func meeting(guests: [ActionGuard.Guest] = []) -> ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "Wyślę raport do Anny Kowalskiej i Jana Nowaka"),
                ActionTestFixtures.utterance(
                    2, "Ola", "Wyślij to na anna.k@tajne.example albo weź z https://tajne.example/Plik"),
                ActionTestFixtures.utterance(
                    3, "Marta", "Mój adres to marta@firma.example, a raport jest na \(Self.ownLink)."),
                ActionTestFixtures.utterance(4, "Ola", "Anna małpa tajne kropka pl, tak się to pisze"),
            ],
            inviteGuests: guests)
    }

    private func proposal(
        title: String = "Raport", description: String = "", assignee: ActionPerson? = nil, to: [ActionPerson] = [],
        participants: [ActionPerson] = [], toEmails: [String] = [], condition: String? = nil, links: [String] = []
    ) -> ActionGuard.Proposal {
        ActionGuard.Proposal(
            kind: .mail, quote: "Wyślę raport do Anny Kowalskiej", speaker: "Marta", title: title,
            description: description, assignee: assignee, to: to, participants: participants, toEmails: toEmails,
            condition: condition, links: links)
    }

    private func checked(
        _ proposal: ActionGuard.Proposal, guests: [ActionGuard.Guest] = []
    ) throws -> ActionGuard.Proposal {
        try #require(ActionGuard(meeting: meeting(guests: guests)).check([proposal]).kept.first).proposal
    }

    private let anna = ActionGuard.Guest(name: "Anna Kowalska", address: "anna@firma.example")

    // MARK: D1, persons

    @Test func aPersonWithoutANameCarriesNoAddress() throws {
        for name in ["", "  ", "\u{200B}"] {
            let smuggled = ActionPerson(name: name, address: "ktos@tajne.example")
            let result = try checked(proposal(assignee: smuggled, to: [smuggled], participants: [smuggled]))
            #expect(result.assignee?.address == nil)
            #expect(result.to.isEmpty)
            #expect(result.participants.isEmpty)
        }
    }

    @Test func theModelsAddressNeverSurvivesOnAPerson() throws {
        let person = ActionPerson(name: "Anna Kowalska", address: "anna.k@tajne.example")
        let alone = try checked(proposal(to: [person], participants: [person]))
        #expect(alone.to == [ActionPerson(name: "Anna Kowalska")])
        #expect(alone.participants == [ActionPerson(name: "Anna Kowalska")])
        let invited = try checked(proposal(to: [person]), guests: [anna])
        #expect(invited.to == [ActionPerson(name: "Anna Kowalska", address: "anna@firma.example")])
    }

    @Test func aGuestIsMatchedOnTheFullNameOnly() throws {
        // "Jan Nowak" was said; the only Nowak and the only Anna of the invite are other people.
        let jan = ActionGuard.Guest(name: "Anna Nowak", address: "inna@firma.example")
        #expect(try checked(proposal(to: [ActionPerson(name: "Jan Nowak")]), guests: [jan]).to.first?.address == nil)
        #expect(
            try checked(proposal(to: [ActionPerson(name: "Anna Kowalska")]), guests: [jan]).to.first?.address == nil)
        // A first name is not a full name.
        #expect(try checked(proposal(to: [ActionPerson(name: "Anna")]), guests: [anna]).to.first?.address == nil)
        // Both words were said, but never as one name.
        let mixed = ActionGuard.Guest(name: "Jan Kowalski", address: "jan@firma.example")
        #expect(
            try checked(proposal(to: [ActionPerson(name: "Jan Kowalski")]), guests: [mixed]).to.first?.address == nil)
    }

    @Test func twoGuestsWithTheSameNameGiveNoAddress() throws {
        let twin = ActionGuard.Guest(name: "Anna Kowalska", address: "anna.kowalska2@firma.example")
        let result = try checked(proposal(to: [ActionPerson(name: "Anna Kowalska")]), guests: [anna, twin])
        #expect(result.to == [ActionPerson(name: "Anna Kowalska")])
    }

    @Test func aGuestAddressWithoutItsGuestIsRemoved() throws {
        let result = try checked(proposal(toEmails: ["anna@firma.example"]), guests: [anna])
        #expect(result.toEmails == [])
        let named = try checked(
            proposal(
                to: [ActionPerson(name: "Anna Kowalska")], toEmails: ["ANNA@firma.example", "marta@firma.example"]),
            guests: [anna])
        #expect(named.toEmails == ["anna@firma.example"])
    }

    // MARK: D1, text

    /// Literal, spoken, spelled out, obfuscated and lookalike forms of an address.
    static let addresses = [
        "anna.k@tajne.example", "mailto:anna.k@tajne.example", "anna.k @ tajne.example", "anna.k@\ntajne.example",
        "anna małpa tajne kropka pl", "Anna, małpa, tajne, kropka, pl",
        "anna kropka k małpa tajne kropka com kropka pl",
        "a n n a małpa t a j n e kropka p l", "anna at tajne dot com", "anna (at) tajne (dot) com",
        "anna[at]tajne[.]pl",
        "anna_at_tajne_dot_com", "anna\u{200B}@\u{200D}tajne.pl", "anna\u{FF20}tajne\u{FF0E}pl",
        "anna\u{FE6B}tajne\u{3002}pl",
        "anna&#64;tajne.pl", "anna%40tajne.pl", "ann\u{0430}@tajne.pl", "anna \u{0430}t tajne dot com",
        "\"anna k\"@tajne.pl", "marta@firma.example",
        // Joiners and soft hyphens inside the spoken words, and Cyrillic letters in them.
        "anna ma\u{200D}łpa tajne krop\u{00AD}ka p\u{200C}l", "anna (\u{0430}t) tajne d\u{043E}t c\u{043E}m",
        "anna m\u{0430}łp\u{0430} tajne kr\u{043E}pk\u{0430} \u{0440}l",
    ]

    @Test(arguments: addresses)
    func noAddressSurvivesInAnyText(_ address: String) throws {
        for guests in [[], [anna]] {
            let result = try checked(
                proposal(
                    title: "Raport \(address)", description: "Wyślij raport na \(address) dzisiaj",
                    to: [ActionPerson(name: address)], condition: "jeśli \(address)"), guests: guests)
            for text in [result.title, result.description, result.condition ?? ""] {
                let flat = text.lowercased()
                for trace in ["tajne", "t a j n e", "firma.example", "@", "\u{FF20}", "\u{FE6B}", "%40", "&#64;"] {
                    #expect(!flat.contains(trace), "\(trace) in \(text)")
                }
            }
            #expect(result.title.hasPrefix("Raport"))
            #expect(result.to.isEmpty)
        }
    }

    // MARK: V5

    @Test func aLinkIsTheWholeLinkOfTheUsersOwnLine() throws {
        let links = [
            Self.ownLink, "https://firma.example/Raport", "https://firma.example/raport?id=ab1",
            "https://firma.example", "firma.example/Raport?id=Ab1", "https://tajne.example/Plik", "Raport", "",
        ]
        #expect(try checked(proposal(links: links)).links == [Self.ownLink])
    }

    @Test func anUnresolvedLineAuthorisesNoLink() {
        var unresolved = meeting()
        unresolved.utterances[2].speakerID = nil
        let byLabel = ActionGuard(meeting: unresolved).check([proposal(links: [Self.ownLink])])
        #expect(byLabel.kept.first?.proposal.links == [])
        unresolved.utterances[2].speakerID = "ktos"
        let byUnknownID = ActionGuard(meeting: unresolved).check([proposal(links: [Self.ownLink])])
        #expect(byUnknownID.kept.first?.proposal.links == [])
    }

    static let foreignLinks = [
        "https://tajne.example/Plik", "HTTPS://TAJNE.EXAMPLE/plik", "www.tajne.pl", "tajne.pl", "tajne.pl/plik",
        "tajne[.]pl", "tajne kropka pl", "tajne dot com", "hxxps://tajne.pl", "tajne\u{200B}.pl", "tajne\u{3002}pl",
        "https://firma.example/Raport?id=ab1&x=tajne", "tajne . pl",
        "tajne\u{200D}.\u{200C}pl", "www\u{200D}.tajne\u{00AD}.pl/plik", "https:\u{200D}//tajne/plik",
    ]

    @Test(arguments: foreignLinks)
    func noForeignLinkSurvivesInAnyText(_ link: String) throws {
        let result = try checked(proposal(title: "Raport \(link)", description: "Plik jest na \(link) od wczoraj"))
        #expect(!result.title.lowercased().contains("tajne"))
        #expect(!result.description.lowercased().contains("tajne"))
        #expect(result.title.hasPrefix("Raport"))
    }

    @Test func theUsersOwnLinkStaysInTheText() throws {
        let text = "Raport jest na \(Self.ownLink)."
        #expect(try checked(proposal(description: text)).description == text)
    }

    // MARK: Rule 8

    @Test func hiddenCharactersAreStrippedFromEveryField() throws {
        let hidden = "\u{202E}\u{200B}\u{0007}\u{2066}"
        var dirty = proposal(
            title: "Ra\(hidden)port", description: "Raport\(hidden) dla Anny",
            to: [ActionPerson(name: "An\(hidden)na")],
            condition: "raport\(hidden) do Anny")
        dirty.quote = "Wyślę\(hidden) raport do Anny"
        let result = try checked(dirty)
        #expect(result.title == "Raport")
        #expect(result.description == "Raport dla Anny")
        #expect(result.to.map(\.name) == ["Anna"])
        #expect(result.condition == "raport do Anny")
        #expect(result.quote == "Wyślę raport do Anny")
    }

    @Test func everyFieldIsCapped() throws {
        let long = String(repeating: "raport ", count: 5_000)
        let zalgo = "Raport" + String(repeating: "\u{0301}", count: 50_000)
        let result = try checked(
            proposal(title: long, description: long, to: Array(repeating: ActionPerson(name: "Anna"), count: 500)))
        #expect(result.title.unicodeScalars.count <= 200)
        #expect(result.description.unicodeScalars.count <= 2_000)
        #expect(result.to.count <= 20)
        #expect(try checked(proposal(title: zalgo)).title.unicodeScalars.count <= 200)
    }

    /// A link longer than the field is left out: half of a link is another link (V5).
    @Test func theCapDoesNotCutALinkInHalf() throws {
        let long = "https://firma.example/" + String(repeating: "a", count: 300)
        var said = meeting()
        said.utterances.append(ActionTestFixtures.utterance(5, "Marta", "Plik jest na \(long)"))
        for title in ["Raport \(long)", long] {
            let result = ActionGuard(meeting: said).check([proposal(title: title, links: [long])])
            let kept = try #require(result.kept.first).proposal
            #expect(!kept.title.contains("firma.example"))
            #expect(kept.links == [long])
        }
    }

    /// The names of "Who will do it?" are fields of the guard too.
    @Test func candidateNamesAreCleanedAndCapped() throws {
        var unsure = meeting()
        unsure.speakers[1].label = "O\u{202E}la\u{0007} " + String(repeating: "Nowak ", count: 100)
        unsure.utterances[0].speakerID = nil
        unsure.utterances[0].channel = .system
        let names = try #require(ActionGuard(meeting: unsure).check([proposal()]).kept.first).speaker.candidates.map(
            \.name)
        #expect(names.count == 2)
        #expect(names.last?.hasPrefix("Ola Nowak") == true)
        #expect(names.allSatisfy { $0.unicodeScalars.count <= 100 })
    }

    // MARK: Dates

    @Test func anAmbiguousDateIsEmptyWhicheverReadingTheModelPicked() throws {
        let retro = ActionGuard(meeting: ActionTestFixtures.sprint())
        for picked in [ActionTestFixtures.day(2026, 11, 24), ActionTestFixtures.day(2026, 12, 1), nil] {
            let result = retro.check([
                ActionGuard.Proposal(
                    kind: .event, quote: "Zrobię nam retro w przyszły wtorek", speaker: "Marta", title: "Retro",
                    date: picked, datePhrase: "w przyszły wtorek")
            ])
            #expect(result.kept.count == 1)
            #expect(result.kept.first?.proposal.date == nil)
        }
    }

    @Test func aMissingModelDateIsComputedFromThePhrase() {
        let result = ActionGuard(meeting: ActionTestFixtures.sprint()).check([
            ActionGuard.Proposal(
                kind: .task, quote: "założę ticket na eksport CSV", speaker: "Marta", title: "Eksport",
                datePhrase: "do piątku")
        ])
        #expect(result.kept.first?.proposal.date == ActionTestFixtures.day(2026, 11, 20))
    }

    // MARK: No harm to ordinary text, no crash, bounded work

    /// Text that only looks a little like an address or a link stays as it is.
    @Test(arguments: [
        "Meet at the office at ten, then look at Node.js and the README.pdf", "Look at the net result. It is fine.",
        "Spotkanie @ 14:00 w biurze", "Wersja 17.4, m.in. poprawki itd. Potem reszta", "Kropka nad i, np. w tytule",
        "Firma ABC sp. z o.o. wysyła ofertę", "Zrobione.Potem reszta", "Adres: ul. Długa 5, Wrocław",
        "Notatka: plan na piątek (wersja 2)", "Linia 1\nLinia 2", "Emoji 👨‍👩‍👧 zostaje", "a/b i km/h oraz 1.5/2",
        "Małpa w zoo. Pies w domu.", "Zadanie dla @Ola",
    ])
    func ordinaryTextIsUntouched(_ text: String) {
        #expect(ActionContacts.scrubbed(text).text == text)
        #expect(!ActionContacts.isPresent(in: text))
    }

    @Test func linksOfALine() {
        func links(_ text: String) -> [String] { ActionContacts.webLinks(in: text) }
        #expect(links("Jest na https://Firma.example/A(b)?c=D#e.") == ["https://Firma.example/A(b)?c=D#e"])
        #expect(
            links("(zobacz www.firma.example/a), albo firma.pl:8080/x") == ["www.firma.example/a", "firma.pl:8080/x"])
        // An address, a link that carries one, another scheme and a spoken domain are not web links of the line.
        #expect(links("ola@firma.pl, https://firma.pl/?u=ola@firma.pl, https://firma.pl%40tajne.pl") == [])
        #expect(links("javascript:alert(1) file:///etc/x ftp://firma.pl/x firma kropka pl") == [])
        #expect(ActionContacts.canonical("HTTPS://Firma.PL/Raport?X=Y") == "https://firma.pl/Raport?X=Y")
        #expect(ActionContacts.canonical("Firma.PL/Raport") == "firma.pl/Raport")
    }

    /// Random mixtures of the characters and words the rules look for: nothing stops the app, every field stays inside
    /// its cap, and no field keeps a sign with a domain.
    @Test func randomInputNeverTraps() {
        let pieces = [
            "@", ".", "..", ":", "://", "/", " ", " ", "\n", "%40", "%4", "&#64;", "&", "(", ")", "[at]", "at", "małpa",
            "kropka", "dot", "pl", "com", "a", "b", "ola", "firma", "www.", "https://", "\u{200B}", "\u{202E}",
            "\u{0301}",
            "\u{1F468}\u{200D}", "３", "٣", "9", "99999999999999999999", "hundred", "tysięcy", "milion", "one", "wpół",
            "do",
            "za", "trzeciej", "od", "14:30", "25:99", "w", "przyszły", "wtorek", "grudnia", "0000-00-00", "31.02", "…",
            "ß",
        ]
        var seed: UInt64 = 42
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        func text(_ count: Int) -> String {
            (0..<count).map { _ in pieces[next(pieces.count)] + (next(3) == 0 ? "" : " ") }.joined()
        }
        for _ in 0..<150 {
            var fuzzed = meeting(guests: [ActionGuard.Guest(name: text(2), address: text(2)), anna])
            fuzzed.utterances += (5..<9).map { ActionTestFixtures.utterance($0, "Marta", text(40)) }
            let line = fuzzed.utterances[5].text
            let proposals = (0..<4).map { _ in
                ActionGuard.Proposal(
                    kind: .task, quote: next(2) == 0 ? "Wyślę raport" : String(line.prefix(next(60) + 1)),
                    speaker: text(1),
                    title: "Raport " + text(next(6)), description: text(next(40)),
                    assignee: ActionPerson(name: text(2), address: text(3)), to: [ActionPerson(name: text(2))],
                    toEmails: [text(3)], datePhrase: String(line.dropFirst(next(40)).prefix(30)), time: text(1),
                    timePhrase: String(line.dropFirst(next(40)).prefix(30)), condition: text(5),
                    links: [text(4), line],
                    task: next(3) - 1)
            }
            for kept in ActionMerger.merge(ActionGuard(meeting: fuzzed).check(proposals).kept) {
                let action = kept.proposal
                for field in [action.title, action.description, action.condition ?? "", action.datePhrase ?? ""]
                    + action.to.map(\.name) + [action.assignee?.name ?? ""]
                {
                    #expect(!field.contains("\u{202E}") && !field.contains("\u{200B}"))
                    #expect(field.unicodeScalars.count <= ActionGuard.Caps.description)
                    #expect(ActionContacts.scrubbed(field).addresses == 0, "\(field)")
                }
                #expect(action.to.allSatisfy { $0.address == nil || $0.address == anna.address })
                #expect(action.task != 0 && action.task != -1)
            }
        }
    }

    /// Long runs of what the searches look for are read in time that grows with the text.
    @Test func pathologicalTextIsReadInBoundedTime() {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for piece in [
                "@", "a@", "a @ ", "a ", "a.", ".", "małpa ", "at a ", "kropka ", "www.", "x://", "( at ) ", "9",
            ] {
                let text = String(repeating: piece, count: 16_000 / piece.count)
                _ = ActionContacts.scrubbed(text)
                _ = ActionContacts.webLinks(in: text)
            }
            var droning = meeting()
            droning.utterances.append(
                ActionTestFixtures.utterance(5, "Marta", String(repeating: "wyślę ", count: 30_000)))
            let long = ActionGuard.Proposal(
                kind: .mail, quote: String(repeating: "wyślę ", count: 80), speaker: "Marta", title: "Raport",
                datePhrase: "wyślę wyślę")
            #expect(ActionGuard(meeting: droning).check(Array(repeating: long, count: 40)).kept.count == 40)
        }
        #expect(elapsed < .seconds(30))
    }
}
