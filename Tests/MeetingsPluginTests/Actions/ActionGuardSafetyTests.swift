import LintelKit
import Testing

@testable import MeetingsPlugin

/// The safety rules of the guard, attacked: D1 (an address only from the invite), V5 (a link only from the user's own
/// line) and rule 8 (hidden characters and caps), in every field the guard returns. Every name and address is
/// invented.
@Suite(.ownThread) struct ActionGuardSafetyTests {
    @Test func theseRunOnTheirOwnThread() {
        #expect(OwnThreadTrait.isCurrent)
    }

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

    @Test func anotherPersonsNameIsNotTheGuests() throws {
        // "Jan Nowak" was said; the only Nowak and the only Anna of the invite are other people.
        let jan = ActionGuard.Guest(name: "Anna Nowak", address: "inna@firma.example")
        #expect(try checked(proposal(to: [ActionPerson(name: "Jan Nowak")]), guests: [jan]).to.first?.address == nil)
        #expect(
            try checked(proposal(to: [ActionPerson(name: "Anna Kowalska")]), guests: [jan]).to.first?.address == nil)
        // Nor is "Anna" this Anna Nowak, when the one who was said is Anna Kowalska.
        #expect(try checked(proposal(to: [ActionPerson(name: "Anna")]), guests: [jan]).to.first?.address == nil)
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

    /// Owner's decision of 2026-12-13: a first name alone, in any case, is the guest who is the only one with it among
    /// the guests and the speakers. Otherwise there is no address.
    @Test func aFirstNameIsTheOnlyGuestWhoHasIt() throws {
        func address(
            _ line: String, _ name: String = "Anna", guests: [ActionGuard.Guest], speaker: String? = nil,
            label: String? = nil
        ) throws -> String? {
            var speakers = [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ]
            if let speaker { speakers.append(ActionTestFixtures.speaker("third", speaker)) }
            var lines = [
                ActionTestFixtures.utterance(1, "Marta", line), ActionTestFixtures.utterance(2, "Ola", "Dobrze."),
            ]
            if let label { lines.append(ActionGuard.Utterance(id: 3, speaker: label, text: "Tak.", channel: .system)) }
            let checker = ActionGuard(
                meeting: ActionGuard.Meeting(
                    date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers, utterances: lines,
                    inviteGuests: guests))
            let kept = try #require(
                checker.check([
                    ActionGuard.Proposal(
                        kind: .mail, quote: line, speaker: "Marta", title: "Raport", to: [ActionPerson(name: name)],
                        toEmails: guests.map(\.address))
                ]).kept.first)
            // A name nobody said is not kept at all: "will" in "I will send" names no Will.
            guard let person = kept.proposal.to.first else {
                #expect(kept.proposal.toEmails.isEmpty)
                return nil
            }
            #expect(kept.proposal.toEmails == [person.address].compactMap { $0 })
            return person.address
        }
        let nowak = ActionGuard.Guest(name: "Anna Nowak", address: "nowak@firma.example")
        let tomek = ActionGuard.Guest(name: "Tomek Lis", address: "tomek@firma.example")

        // The only Anna, in every case of her name, however the model and the calendar write it.
        for line in [
            "Wyślę to Annie", "Wyślę to do Anny jutro", "Napiszę z Anną raport", "Anna dostanie raport",
            "I'll send it to Anna",
            "Wyślę to Annie Kowalskiej", "Ola, Annie wyślę raport", "Wyślę to Annie, Tomek też dostanie",
        ] {
            #expect(try address(line, guests: [anna, tomek]) == "anna@firma.example", "\(line)")
        }
        // Only the word that was heard may be in another case: a proposed "Annie" may be another person, as "Paula"
        // is beside a guest called Paul.
        #expect(try address("Wyślę to Annie", "Annie", guests: [anna, tomek]) == nil)
        let listed = ActionGuard.Guest(name: "Kowalska, Anna", address: "anna@firma.example")
        #expect(try address("Wyślę to Annie", guests: [listed, listed]) == "anna@firma.example")
        // She speaks in the meeting herself, under her full name.
        #expect(try address("Wyślę to Annie", guests: [anna], speaker: "Anna Kowalska") == "anna@firma.example")

        // Two guests called Anna, in any order; also when the calendar has only the first name of one.
        #expect(try address("Wyślę to Annie", guests: [anna, nowak]) == nil)
        #expect(try address("Wyślę to Annie", guests: [nowak, anna]) == nil)
        #expect(
            try address("Wyślę to Annie", guests: [anna, ActionGuard.Guest(name: "Anna", address: "a@firma.example")])
                == nil)
        // The same guest with two addresses.
        let twin = ActionGuard.Guest(name: "Anna Kowalska", address: "nowak@firma.example")
        #expect(try address("Wyślę to Annie", guests: [anna, twin]) == nil)
        // A speaker who is not on the invite is called Anna, with or without a surname, or only a line's label is.
        for speaker in ["Anna", "Anna Nowak", "Ann Lee"] {
            #expect(try address("Wyślę to Annie", guests: [anna], speaker: speaker) == nil, "\(speaker)")
            #expect(try address("Wyślę to Annie", guests: [anna], label: speaker) == nil, "\(speaker)")
        }
        // Another Anna, who is not in the meeting, was the one spoken of.
        for line in [
            "Wyślę to Annie Nowak", "Wyślę to Annie, czyli Annie Nowak", "Wyślę to Annie-Marii",
            "Wyślę to dla Nowak Anny",
        ] {
            #expect(try address(line, guests: [anna]) == nil, "\(line)")
            let bare = ActionGuard.Guest(name: "Anna", address: "a@firma.example")
            #expect(try address(line, guests: [bare]) == nil, "\(line)")
        }
        // An ordinary word is no name, and a surname alone is no first name.
        let will = ActionGuard.Guest(name: "Will Smith", address: "will@firma.example")
        #expect(try address("I will send the report", "Will", guests: [will]) == nil)
        #expect(try address("I will send it to Will", "Will", guests: [will]) == "will@firma.example")
        #expect(try address("Wyślę to Kowalskiej", "Kowalska", guests: [anna]) == nil)
    }

    /// "Anna" is a form of "Ann" as well as a name of its own, so "Anna Lee" names one of two guests and neither gets an
    /// address, whichever of them the model proposes. The same when the other one takes part without an invite entry.
    @Test func aSpokenNameTwoPeopleAnswerToGivesNoAddress() throws {
        let ann = ActionGuard.Guest(name: "Ann Lee", address: "ann@firma.example")
        let annaLee = ActionGuard.Guest(name: "Anna Lee", address: "anna.lee@firma.example")
        func address(_ name: String, _ guests: [ActionGuard.Guest], speaker: String? = nil) throws -> String? {
            var said = meeting(guests: guests)
            said.utterances.append(ActionTestFixtures.utterance(5, "Marta", "Raport dostanie Anna Lee."))
            if let speaker { said.speakers.append(ActionTestFixtures.speaker("lee", speaker)) }
            let kept = ActionGuard(meeting: said).check([
                proposal(to: [ActionPerson(name: name)], toEmails: guests.map(\.address))
            ]).kept
            let person = try #require(kept.first?.proposal.to.first)
            #expect(person.name == name)
            #expect(kept.first?.proposal.toEmails == [person.address].compactMap { $0 })
            return person.address
        }
        for name in ["Ann Lee", "Anna Lee"] {
            #expect(try address(name, [ann, annaLee]) == nil)
            #expect(try address(name, [annaLee, ann]) == nil)
        }
        #expect(try address("Anna Lee", [annaLee]) == "anna.lee@firma.example")
        #expect(try address("Ann Lee", [ann], speaker: "Anna Lee") == nil)
        #expect(try address("Anna Lee", [annaLee], speaker: "Anna Lee") == "anna.lee@firma.example")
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
        // The words of the signs spelled letter by letter, in both languages, with joiners and punctuation between.
        "anna at tajne d o t com", "anna a t tajne d o t c o m", "Anna A T Tajne D O T Com",
        "anna małpa tajne k r o p k a pl", "anna m a ł p a tajne k r o p k a p l",
        "anna m-a-ł-p-a tajne k-r-o-p-k-a pl",
        "anna at tajne d. o. t. com", "anna, a, t, tajne, d, o, t, com", "anna (a t) tajne (d o t) com",
        "a n n a a t t a j n e d o t c o m", "anna at tajne d\u{200D} o\u{00AD} t com",
        "anna at tajne d o t c o m a potem", "m a t e u s z m a ł p a t a j n e k r o p k a p l",
        // Any case, and a line break at the dot.
        "anna małpa tajne kropka PL", "anna at tajne.\nPL", "anna małpa tajne.\npl", "anna małpa tajne\nkropka\npl",
        "anna@tajne.\nPl",
    ]

    /// What the rules cannot see, so that the documented limits stay true. None of it is a usable address as it stands.
    @Test(arguments: [
        "ola firma pl", "ola przy firma punkt pl", "ola monkey firma period com", "ola firma de o te com",
        "olaatfirmadotcom", "firma. It", "firma.\nto", "firma kropka to",
    ])
    func knownLimitsOfTheContactSearch(_ text: String) {
        #expect(!ActionContacts.isPresent(in: text))
    }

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
        // Any case, a space or a line break at either side of the dot, and spelled separators.
        "tajne.Pl", "tajne.PL", "Tajne.Com", "tajne.Ru", "tajne.Online", "tajne kropka Pl", "tajne.\npl", "tajne.\nPL",
        "tajne\n.pl", "tajne\n.\nPl", "tajne. pl", "tajne.\u{200B}\n\u{200D}pl", "tajne.\u{2028}com", "tajne.\nio",
        "tajne.\npl/plik", "tajne d o t com", "tajne d o t c o m", "tajne k r o p k a p l", "tajne\nkropka\npl",
        // The user's own link with one more or one less character is another link.
        "https://firma.example/Raport?id=Ab1_tajne", "https://firma.example/Raport?id=Ab1,tajne",
    ]

    @Test(arguments: foreignLinks)
    func noForeignLinkSurvivesInAnyText(_ link: String) throws {
        let result = try checked(proposal(title: "Raport \(link)", description: "Plik jest na \(link) od wczoraj"))
        #expect(!result.title.lowercased().contains("tajne"))
        #expect(!result.description.lowercased().contains("tajne"))
        #expect(result.title.hasPrefix("Raport"))
    }

    @Test func theUsersOwnLinkStaysInTheText() throws {
        for text in [
            "Raport jest na \(Self.ownLink).", "Raport (\(Self.ownLink)) jest gotowy", "Raport: \(Self.ownLink)",
        ] {
            #expect(try checked(proposal(description: text)).description == text)
        }
    }

    /// A link is authorised only by the exact text the user said: nothing is cut off it, on either side.
    @Test(arguments: [
        // What the user said, and what is another link however close it looks.
        ("https://firma.example/Report_", ["https://firma.example/Report", "https://firma.example/Report__"]),
        ("https://firma.example/Report", ["https://firma.example/Report_", "https://firma.example/report"]),
        ("https://firma.example/a*", ["https://firma.example/a", "https://firma.example/a**"]),
        ("https://firma.example/A(b)", ["https://firma.example/A(b", "https://firma.example/A"]),
        ("https://Firma.example/a", ["https://firma.example/a", "HTTPS://Firma.example/a", "Firma.example/a"]),
        ("firma.example/a~b", ["firma.example/a", "firma.example", "https://firma.example/a~b"]),
        ("firma.example~b", ["firma.example"]),
        ("https://firma.example/a'b'", ["https://firma.example/a'b", "https://firma.example/a"]),
        ("https://firma.example/a%2Eb", ["https://firma.example/a.b", "https://firma.example/a%2eb"]),
    ])
    func aLinkIsNeverTrimmedOrChanged(_ said: String, _ others: [String]) throws {
        for ending in ["", ".", ", a potem", ")."] {
            var own = meeting()
            own.utterances[2].text = "Raport jest (na \(said)\(ending)"
            let checker = ActionGuard(meeting: own)
            let kept = try #require(
                checker.check([
                    proposal(description: "Plik \(said) czeka", links: [said] + others + [" \(said)\n"])
                ]).kept.first)
            #expect(kept.proposal.links == [said])
            #expect(kept.proposal.description == "Plik \(said) czeka")
            for other in others {
                let changed = try #require(checker.check([proposal(description: "Plik \(other) czeka")]).kept.first)
                #expect(changed.proposal.description == "Plik czeka", "\(other)")
            }
        }
    }

    /// A hidden character makes another text of a link: it is refused, not repaired.
    @Test func aLinkWithAHiddenCharacterIsRefused() throws {
        #expect(
            try checked(proposal(links: ["https://firma.example/Raport\u{200B}?id=Ab1", "\u{2066}\(Self.ownLink)"]))
                .links == [])
        var own = meeting()
        own.utterances[2].text = "Raport jest na https://firma.example/a\u{202E}b"
        let result = ActionGuard(meeting: own).check([proposal(links: ["https://firma.example/ab"])])
        #expect(result.kept.first?.proposal.links == [])
    }

    // MARK: The quote

    /// Owner's decision of 2026-12-13: an address in the quote keeps what stands before the sign and loses the rest,
    /// written or spelled out.
    @Test(arguments: [
        ("Wyślij to na anna@firma.pl, proszę", "Wyślij to na anna@…, proszę"),
        ("Wyślij (anna.nowak+x@poczta.firma.pl) dziś", "Wyślij (anna.nowak+x@…) dziś"),
        ("Wyślij na mailto:anna@firma.pl.", "Wyślij na mailto:anna@…"),
        ("Wyślij na anna @ firma . pl dziś", "Wyślij na anna@… dziś"),
        ("Wyślij na anna@firma.\npl dziś", "Wyślij na anna@… dziś"),
        ("Wyślij na anna małpa firma kropka pl dziś", "Wyślij na anna@… dziś"),
        ("Wyślij na jan kropka nowak małpa firma kropka com kropka pl", "Wyślij na jan kropka nowak@…"),
        ("Wyślij na anna (małpa) firma (kropka) pl", "Wyślij na anna@…"),
        ("Wyślij na anna m a ł p a firma k r o p k a p l dziś", "Wyślij na anna@… dziś"),
        ("Send it to anna at firma dot com today", "Send it to anna@… today"),
        ("Send it to anna at firma d o t com today", "Send it to anna@… today"),
        ("Na a@firma.pl i b małpa firma kropka pl oba", "Na a@… i b@… oba"),
        ("Wyślij raport na stronę firma.pl jutro", "Wyślij raport na stronę firma.pl jutro"),
        ("Spotkajmy się at the office dziś", "Spotkajmy się at the office dziś"),
    ])
    func anAddressInTheQuoteIsMasked(_ line: String, _ expected: String) throws {
        var said = meeting(guests: [anna])
        said.utterances.append(ActionTestFixtures.utterance(5, "Ola", line))
        let checker = ActionGuard(meeting: said)
        func check(_ quote: String) throws -> ActionGuard.Proposal {
            try #require(
                checker.check([
                    ActionGuard.Proposal(
                        kind: .mail, quote: quote, speaker: "Ola", title: "Raport", description: line,
                        to: [ActionPerson(name: "Ola", address: "anna@firma.pl")], toEmails: ["anna@firma.pl"])
                ]).kept.first
            ).proposal
        }
        let whole = try check(line)
        // The quote ends with its last word, not with the sentence.
        #expect(whole.quote == expected, "\(line) -> \(whole.quote)")
        #expect(whole.toEmails.isEmpty)
        #expect(whole.to == [ActionPerson(name: "Ola", speakerID: "ola")])
        #expect(!whole.description.contains("@"))
        #expect(ActionContacts.scrubbed(whole.quote).addresses == 0)
    }

    /// A quote that begins or ends inside the address shows no more of it.
    @Test func aQuoteCutThroughAnAddressIsMaskedToo() {
        var said = meeting()
        said.utterances.append(
            ActionTestFixtures.utterance(5, "Ola", "Wyślij umowę na anna małpa tajne kropka pl jeszcze dzisiaj"))
        let checker = ActionGuard(meeting: said)
        for (quote, expected) in [
            ("Wyślij umowę na anna małpa tajne", "Wyślij umowę na anna@…"),
            ("Wyślij umowę na anna małpa", "Wyślij umowę na anna@…"), ("Wyślij umowę na anna", "Wyślij umowę na anna"),
            ("małpa tajne kropka pl jeszcze dzisiaj", "@… jeszcze dzisiaj"),
            ("tajne kropka pl jeszcze dzisiaj", "@… jeszcze dzisiaj"), ("jeszcze dzisiaj", "jeszcze dzisiaj"),
        ] {
            let kept = checker.check([
                ActionGuard.Proposal(kind: .mail, quote: quote, speaker: "Ola", title: "Umowa")
            ]).kept
            #expect(kept.first?.proposal.quote == expected, "\(quote)")
        }
    }

    /// Owner's decision of 2026-12-13: a title that is only an address or a link gives way to the quote as the card shows
    /// it, and the action stays.
    @Test(arguments: [
        "anna@tajne.pl", " <anna@tajne.pl>. ", "mailto:anna@tajne.pl", "anna małpa tajne kropka pl",
        "anna at tajne dot com",
        "anna@tajne.pl, jan2@tajne.pl", "https://tajne.example/Plik?id=77", "www.tajne.pl", "tajne.pl",
        "tajne kropka pl",
        "https://firma.example/Raport?id=Ab1",
    ])
    func aTitleOfOnlyAContactIsTheQuote(_ title: String) throws {
        var said = meeting()
        said.utterances.append(
            ActionTestFixtures.utterance(
                5, "Ola",
                "Wyślę umowę na anna małpa tajne kropka pl i jan@tajne.example, plik z https://tajne.example/Plik"))
        let checker = ActionGuard(meeting: said)
        let result = checker.check([
            ActionGuard.Proposal(
                kind: .mail,
                quote:
                    "Wyślę umowę na anna małpa tajne kropka pl i jan@tajne.example, plik z https://tajne.example/Plik",
                speaker: "Ola", title: title)
        ])
        let kept = try #require(result.kept.first).proposal
        // A link of another speaker is in no title, also when it is in the quote (V5).
        #expect(kept.title == "Wyślę umowę na anna@… i jan@…, plik z")
        #expect(!ActionContacts.isPresent(in: kept.title))
        #expect(result.report.droppedTitleNumber == 0)
    }

    /// The quote as a title is cut to the title's cap between two words, and never through an address.
    @Test func aLongQuoteAsATitleIsCutAtAWord() throws {
        for length in 170..<200 {
            let words = String(repeating: "a", count: length - 100) + " " + String(repeating: "słowo ", count: 16)
            let line =
                words + "na anna@tajne.example oraz jan małpa tajne kropka pl i jeszcze kilka innych osób dzisiaj"
            var said = meeting()
            said.utterances.append(ActionTestFixtures.utterance(5, "Ola", line))
            let kept = try #require(
                ActionGuard(meeting: said).check([
                    ActionGuard.Proposal(kind: .mail, quote: line, speaker: "Ola", title: "anna@tajne.example")
                ]).kept.first
            ).proposal
            #expect(kept.title.unicodeScalars.count <= 200 && kept.title.unicodeScalars.count > 150)
            #expect(kept.quote.hasPrefix(kept.title + " "), "\(kept.title)")
            #expect(!kept.title.contains("tajne") && !ActionContacts.isPresent(in: kept.title))
        }
    }

    /// A title with a word of its own keeps it, and an empty one is not invented.
    @Test func onlyATitleOfNothingElseIsReplaced() throws {
        #expect(try checked(proposal(title: "Raport anna@tajne.pl")).title == "Raport")
        #expect(try checked(proposal(title: "Raport www.tajne.pl")).title == "Raport")
        #expect(try checked(proposal(title: "")).title == "")
        #expect(try checked(proposal(title: "Raport")).title == "Raport")
    }

    /// Owner's decision of 2026-12-13: the model's own words for a condition are nowhere on the card; the mark is.
    @Test func aParaphrasedConditionOnlyMarksTheAction() throws {
        var said = meeting()
        said.utterances.append(
            ActionTestFixtures.utterance(5, "Marta", "Jak prawnicy dadzą zielone światło, to wyślę umowę"))
        let checker = ActionGuard(meeting: said)
        let quote = "Jak prawnicy dadzą zielone światło, to wyślę umowę"
        func check(_ condition: String?) throws -> (action: ActionGuard.Guarded, findings: [ActionGuard.Finding]) {
            let result = checker.check([
                ActionGuard.Proposal(
                    kind: .mail, quote: quote, speaker: "Marta", title: "Umowa", condition: condition)
            ])
            return (try #require(result.kept.first), result.findings[0])
        }
        let paraphrased = try check("pod warunkiem zgody działu prawnego")
        #expect(paraphrased.action.isConditional)
        #expect(paraphrased.action.proposal.condition == nil)
        #expect(paraphrased.action.proposal.quote == quote)
        #expect(paraphrased.findings == [.conditionUnquoted])
        #expect(!String(describing: paraphrased.action).contains("pod warunkiem"))

        let quoted = try check("jak prawnicy dadzą zielone światło")
        #expect(quoted.action.isConditional)
        #expect(quoted.action.proposal.condition == "Jak prawnicy dadzą zielone światło")
        for none in [nil, "", " \u{200B}\n"] { #expect(try check(none).action.isConditional == false) }
    }

    // MARK: Names to show

    /// The labels of the meeting are shown too, and a label can be an address or a link.
    @Test func aLabelThatIsAnAddressIsShownNowhere() throws {
        for (contact, quote) in [
            ("ola@tajne.pl", "ola@tajne.pl założy ticket"), ("www.tajne.pl/ola", "www.tajne.pl/ola założy ticket"),
            ("ola małpa tajne kropka pl", "ola małpa tajne kropka pl założy ticket"),
        ] {
            for label in [contact, "Ola \(contact)"] {
                for isUser in [false, true] {
                    var labelled = meeting()
                    labelled.speakers[isUser ? 0 : 1].label = label
                    labelled.utterances[0].speaker = label
                    labelled.utterances[0].speakerID = isUser ? "marta" : "ola"
                    labelled.utterances.append(ActionTestFixtures.utterance(5, isUser ? "Ola" : "Marta", quote))
                    // Nobody is known to have said this one: it has candidates.
                    labelled.utterances.append(
                        ActionGuard.Utterance(id: 6, speaker: label, text: "To ja wezmę raport", channel: .system))
                    let result = ActionGuard(meeting: labelled).check(
                        ["Wyślę raport do Anny Kowalskiej", quote, "To ja wezmę raport"].map {
                            ActionGuard.Proposal(
                                kind: .task, quote: $0, speaker: label, title: "Raport",
                                assignee: ActionPerson(name: label), to: [ActionPerson(name: label)])
                        })
                    #expect(result.kept.count == 3)
                    for kept in result.kept {
                        let names =
                            [kept.speaker.name, kept.proposal.speaker, kept.proposal.assignee?.name ?? "Ola"]
                            + kept.speaker.candidates.map(\.name) + kept.proposal.to.map(\.name)
                        for name in names {
                            #expect(!name.contains("tajne") && !name.isEmpty, "\(name)")
                        }
                    }
                }
            }
        }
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

    /// An address or a link over its cap is refused whole: cut, it would be somebody else's.
    @Test func anOversizedLinkOrAddressIsRefused() throws {
        let path = "https://firma.example/"
        func link(_ length: Int) -> String { path + String(repeating: "a", count: length - path.count) }
        var said = meeting()
        said.utterances.append(ActionTestFixtures.utterance(5, "Marta", "Plik jest na \(link(2_000))"))
        said.utterances.append(ActionTestFixtures.utterance(6, "Marta", "Drugi jest na \(link(3_000))"))
        let links = ActionGuard(meeting: said).check([proposal(links: [link(3_000), link(2_000), link(1_999)])])
        #expect(links.kept.first?.proposal.links == [link(2_000)])
        #expect(links.report.linkRemoved == 2)

        func address(_ length: Int) -> String { String(repeating: "a", count: length - 14) + "@firma.example" }
        for (length, isKept) in [(254, true), (255, false), (5_000, false)] {
            let guest = ActionGuard.Guest(name: "Anna Kowalska", address: address(length))
            let result = try checked(
                proposal(to: [ActionPerson(name: "Anna Kowalska")], toEmails: [guest.address]), guests: [guest])
            #expect(result.to == [ActionPerson(name: "Anna Kowalska", address: isKept ? guest.address : nil)])
            #expect(result.toEmails == (isKept ? [guest.address] : []))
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
        "Małpa w zoo. Pies w domu.", "Zadanie dla @Ola", "Zrobione. It works", "Gotowe.\nCo dalej?",
        "Done.\nNo changes. At ten we meet. Us too", "Nowe narzędzie. AI pomoże. EU też", "Poprawki itd. co do reszty",
        "Programy, np. app i net", "Spell it: a t, then d o t", "Plan a t shirt", "Litery a, t i d, o, t",
    ])
    func ordinaryTextIsUntouched(_ text: String) {
        #expect(ActionContacts.scrubbed(text).text == text)
        #expect(!ActionContacts.isPresent(in: text))
    }

    @Test func linksOfALine() {
        func links(_ text: String) -> [String] { ActionContacts.webLinks(in: text) }
        // The text as it stands, and without the punctuation that may be the sentence's. Both are exactly there.
        #expect(
            links("Jest na https://Firma.example/A(b)?c=D#e.") == [
                "https://Firma.example/A(b)?c=D#e.", "https://Firma.example/A(b)?c=D#e",
            ])
        #expect(
            links("(zobacz www.firma.example/a), albo firma.pl:8080/x") == [
                "www.firma.example/a),", "www.firma.example/a)", "www.firma.example/a", "firma.pl:8080/x",
            ])
        // An address, a link that carries one, another scheme and a spoken domain are not web links of the line.
        #expect(links("ola@firma.pl, https://firma.pl/?u=ola@firma.pl, https://firma.pl%40tajne.pl") == [])
        #expect(links("javascript:alert(1) file:///etc/x ftp://firma.pl/x firma kropka pl") == [])
        #expect(links("https://firma.pl/" + String(repeating: ".", count: 50)).count == 1)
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
        for _ in 0..<40 {
            var fuzzed = meeting(guests: [ActionGuard.Guest(name: text(2), address: text(2)), anna])
            fuzzed.utterances += (5..<9).map { ActionTestFixtures.utterance($0, "Marta", text(40)) }
            fuzzed.speakers[next(2)].label = text(4)
            fuzzed.utterances[0].speaker = text(4)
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
                #expect(ActionContacts.scrubbed(action.quote).addresses == 0, "\(action.quote)")
                for name in [kept.speaker.name] + kept.speaker.candidates.map(\.name) {
                    #expect(!ActionContacts.isPresent(in: name), "\(name)")
                }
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

    /// The work grows with the text: every chain of endings and every overlapping place is read once. Read again from
    /// each of its ends, a chain of this length takes minutes.
    @Test(arguments: ["pl dot ", "małpa dot ", "a małpa b dot pl dot ", "pl. ", "a ", "x.pl,", "a t ", "d o t "])
    func aLongChainIsReadOnce(_ piece: String) {
        let text = String(repeating: piece, count: 120_000 / piece.count)
        let elapsed = ownTime {
            _ = ActionContacts.scrubbed(text)
            _ = ActionContacts.webLinks(in: text)
        }
        #expect(elapsed < .seconds(20), "\(piece)")
    }

    /// Long runs of what the searches look for are read in time that grows with the text.
    @Test func pathologicalTextIsReadInBoundedTime() {
        let elapsed = ownTime {
            for piece in [
                "@", "a@", "a @ ", "a ", "a.", ".", "małpa ", "at a ", "kropka ", "www.", "x://", "( at ) ", "9",
            ] {
                let text = String(repeating: piece, count: 4_000 / piece.count)
                _ = ActionContacts.scrubbed(text)
                _ = ActionContacts.webLinks(in: text)
            }
            var droning = meeting()
            droning.utterances.append(
                ActionTestFixtures.utterance(5, "Marta", String(repeating: "wyślę ", count: 8_000)))
            let long = ActionGuard.Proposal(
                kind: .mail, quote: String(repeating: "wyślę ", count: 80), speaker: "Marta", title: "Raport",
                datePhrase: "wyślę wyślę")
            #expect(ActionGuard(meeting: droning).check(Array(repeating: long, count: 10)).kept.count == 10)
        }
        #expect(elapsed < .seconds(30))
    }
}
