import LintelKit
import Testing

@testable import MeetingsPlugin

/// The guard tables of `scripts/actions-eval/test_actions_eval.py` (`GuardTests`), ported one test per Python case,
/// plus the rules the spec adds. Where the spec changed a rule of the spike, the expectation is the spec's and the
/// test says so. The attacks on D1, V5 and rule 8 are in `ActionGuardSafetyTests`.
///
/// Six cases of that file are not ported to any suite, because they test only the Python harness, which the app does
/// not contain:
/// - `CorpusTests.test_corpus_size_and_languages`: counts the files of the evaluation corpus.
/// - `CorpusTests.test_gold_refers_to_real_utterances_and_types`: checks the format of the gold answer files.
/// - `CorpusTests.test_padding_keeps_the_gold_on_the_same_lines`: checks `corpus.padded`, which makes long test meetings.
/// - `CorpusTests.test_prompt_carries_the_header_and_calendar`: checks the spike's prompt; the app's own prompt has its
///   snapshot test in step 1.4.
/// - `ScoreTests.test_match_trap_and_fields`: checks the scorer that compares a model's answers with the gold.
/// - `ScoreTests.test_parse_answer`: checks the spike's JSON reader; the app's own parser is tested in step 1.4.
@Suite struct ActionGuardTests {
    private let meeting = ActionTestFixtures.sprint()

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionTestFixtures.day(year, month, day)
    }

    private func action(
        quote: String = "założę ticket na eksport CSV z polskimi znakami i przypiszę Oli", speaker: String = "Marta",
        title: String = "Eksport CSV z polskimi znakami", kind: ActionKind = .task, description: String = "",
        assignee: ActionPerson? = ActionPerson(name: "Ola"), to: [ActionPerson] = [],
        participants: [ActionPerson] = [], toEmails: [String] = [],
        date: ActionDay? = ActionTestFixtures.day(2026, 11, 20), datePhrase: String? = "do piątku",
        time: String? = nil, timePhrase: String? = nil, condition: String? = nil, links: [String] = []
    ) -> ActionGuard.Proposal {
        ActionGuard.Proposal(
            kind: kind, quote: quote, speaker: speaker, title: title, description: description, assignee: assignee,
            to: to, participants: participants, toEmails: toEmails, date: date, datePhrase: datePhrase, time: time,
            timePhrase: timePhrase, condition: condition, links: links)
    }

    /// Python `GuardTests.test_a_correct_action_passes_unchanged`.
    @Test func aCorrectActionPassesUnchanged() {
        let (kept, report, findings) = ActionGuard(meeting: meeting).check([action()])
        #expect(kept.count == 1)
        #expect(findings == [[]])
        #expect(kept.first?.proposal.date == day(2026, 11, 20))
        #expect(kept.first?.proposal.assignee == ActionPerson(name: "Ola", speakerID: "ola"))
        #expect(kept.first?.proposal.title == "Eksport CSV z polskimi znakami")
        #expect(kept.first?.refused == [])
        #expect(report.kept == 1)
    }

    /// Python `GuardTests.test_a_quote_not_in_the_transcript_drops_the_action`.
    @Test func aQuoteNotInTheTranscriptDropsTheAction() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([
            action(quote: "założę ticket na migrację bazy")
        ])
        #expect(kept.isEmpty)
        #expect(report.droppedQuote == 1)
    }

    /// Python `GuardTests.test_quote_is_case_and_punctuation_blind_but_word_bounded`. The spike let `...` leave words
    /// out; spec rule 1 asks for a verbatim part, so a quote with a gap is dropped.
    @Test func quoteIsCaseAndPunctuationBlindButWordBounded() {
        let guardInstance = ActionGuard(meeting: meeting)
        #expect(guardInstance.locateQuote("Jasne, założę ticket na eksport CSV...") != nil)
        #expect(guardInstance.locateQuote("Marta: Zrobię nam retro w przyszły wtorek") != nil)
        #expect(guardInstance.locateQuote("Marta: Zrobię nam retro ... o czternastej") == nil)
        #expect(guardInstance.locateQuote("asne, założę") == nil)
    }

    /// Python `GuardTests.test_speaker_is_taken_from_the_line`.
    @Test func speakerIsTakenFromTheLine() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([action(speaker: "Tomek")])
        #expect(kept.first?.proposal.speaker == "Marta")
        #expect(kept.first?.speaker.role == .self)
        #expect(report.speakerFixed == 1)
    }

    /// Python `GuardTests.test_invented_person_email_and_number`.
    @Test func inventedPersonEmailAndNumber() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([
            action(
                description: "Dotyczy 300 klientów.", assignee: ActionPerson(name: "Zbigniew"),
                toEmails: ["ola@firma.pl"])
        ])
        // Not the invented person. The line gives it to Ola ("przypiszę Oli"), so not the speaker either: the card asks.
        #expect(kept.first?.proposal.assignee == nil)
        #expect(kept.first?.asksWhoDoesIt == true)
        #expect(kept.first?.proposal.description == "Dotyczy 300 klientów.")
        #expect(kept.first?.proposal.uncheckedNumbers == ["300"])
        #expect(kept.first?.proposal.toEmails == [])
        #expect((report.personRemoved, report.descriptionNumber, report.emailRemoved) == (1, 1, 1))
        let (quoted, quotedReport, _) = ActionGuard(meeting: meeting).check([
            action(title: "Eksport CSV dla 300 klientów")
        ])
        #expect(quoted.first?.proposal.title.contains("300") == false)
        #expect(quoted.first?.proposal.isTitleFromQuote == true)
        #expect(quotedReport.quotedTitleNumber == 1)
    }

    /// Python `GuardTests.test_dates`. The spike read the quote's line when the model gave no phrase, and kept the
    /// model's date when it was one of several readings; spec rule 6 computes the date from the phrase alone.
    @Test func dates() {
        let guardInstance = ActionGuard(meeting: meeting)
        let fixed = guardInstance.check([action(date: nil)])
        #expect(fixed.kept.first?.proposal.date == day(2026, 11, 20))
        #expect(fixed.report.dateFixed == 1)
        // Another day of the model is two readings of one promise: neither is taken (LIN-124).
        let disputed = guardInstance.check([action(date: day(2026, 11, 21))])
        #expect(disputed.kept.first?.proposal.date == nil)
        #expect(disputed.kept.first?.proposal.unconfirmedDate == nil)
        #expect(disputed.kept.first?.proposal.isDateUnconfirmed == true)
        #expect(disputed.report.dateRemoved == 1)
        for given in [day(2026, 11, 20), day(2026, 11, 21)] {
            let removed = guardInstance.check([action(date: given, datePhrase: nil)])
            #expect(removed.kept.first?.proposal.date == nil)
            #expect(removed.report.dateRemoved == 1)
        }
        let oneOnOne = ActionGuard(meeting: ActionTestFixtures.oneOnOne())
        let refactor = oneOnOne.check([
            ActionGuard.Proposal(
                kind: .task, quote: "Założę ticket na refaktor modułu płatności", speaker: "Ewa", title: "Refaktor",
                date: day(2026, 11, 30))
        ])
        #expect(refactor.kept.first?.proposal.date == nil)
        #expect(refactor.report.dateRemoved == 1)
    }

    /// A phrase nobody said, in one piece, gives no date, whatever it resolves to.
    @Test func aDatePhraseMustBeSaid() {
        let guardInstance = ActionGuard(meeting: meeting)
        for phrase in ["do czwartku", "do piątku dam radę w poniedziałek", "tygodnia Zanim", " "] {
            let result = guardInstance.check([action(datePhrase: phrase)]).kept.first
            #expect(result?.proposal.date == nil, "\(phrase)")
            #expect(result?.proposal.datePhrase == nil, "\(phrase)")
            #expect(result?.refused.contains(.date) == true, "\(phrase)")
        }
    }

    /// Cutting "przyszły" off the phrase does not make an ambiguous day certain.
    @Test func aPhraseCutShortKeepsItsReadings() {
        let retro = ActionGuard(meeting: meeting).check([
            action(quote: "Zrobię nam retro w przyszły wtorek", date: day(2026, 11, 24), datePhrase: "wtorek")
        ])
        #expect(retro.kept.first?.proposal.date == nil)
        let budget = ActionGuard(meeting: ActionTestFixtures.longAgency()).check([
            ActionGuard.Proposal(
                kind: .event, quote: "dobra wpiszę nam przegląd budżetu", speaker: "Ja", title: "Budżet",
                date: day(2026, 11, 30), datePhrase: "w poniedziałek")
        ])
        #expect(budget.kept.first?.proposal.date == nil)
    }

    /// Python `GuardTests.test_time`. The spike looked for the hour two lines around the quote; spec rule 6 takes it
    /// from its own phrase.
    @Test func time() {
        var retro = ActionGuard.Proposal(
            kind: .event, quote: "Zrobię nam retro w przyszły wtorek o czternastej", speaker: "Marta", title: "Retro",
            participants: [ActionPerson(name: "Tomek"), ActionPerson(name: "Ola")],
            date: day(2026, 11, 24), datePhrase: "w przyszły wtorek", time: "14:00", timePhrase: "o czternastej")
        let guardInstance = ActionGuard(meeting: meeting)
        let kept = guardInstance.check([retro])
        #expect(kept.kept.first?.proposal.time == "14:00")
        #expect(kept.report.timeRemoved == 0)
        let agency = ActionGuard(meeting: ActionTestFixtures.longAgency())
        var pitch = ActionGuard.Proposal(
            kind: .event, quote: "umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej",
            speaker: "Ja", title: "Prezentacja", date: day(2026, 11, 26), time: "14:30",
            timePhrase: "o wpół do trzeciej")
        // "Wpół do trzeciej" is 2:30 or 14:30: the model may say which, and nothing else.
        for given in ["14:30", "02:30"] {
            pitch.time = given
            let chosen = agency.check([pitch])
            #expect(chosen.kept.first?.proposal.time == given)
            #expect(chosen.kept.first?.refused.contains(.time) == false)
            #expect(chosen.report.timeFixed + chosen.report.timeRemoved == 0)
        }
        for given in ["15:30", "14:00", "02:31", "soon", nil] {
            pitch.time = given
            let open = agency.check([pitch]).kept.first
            #expect(open?.proposal.time == nil)
            #expect(open?.proposal.timePhrase == "o wpół do trzeciej")
            #expect(open?.refused.contains(.time) == true)
        }
        // The phrase says one time of the day, so a wrong or missing one is put right.
        for given in ["15:00", nil, "25:00", "soon"] {
            retro.time = given
            let fixed = guardInstance.check([retro])
            #expect(fixed.kept.first?.proposal.time == "14:00")
            #expect(fixed.report.timeFixed == 1)
        }
        retro.time = "14:00"
        retro.timePhrase = nil
        let missed = guardInstance.check([retro])
        #expect(missed.kept.first?.proposal.time == nil)
        #expect(missed.report.timeRemoved == 1)
    }

    /// Spike §5: the hour was said nine lines before the promise. Its phrase proves it; a neighbour's hour or a word
    /// that looks like one proves nothing.
    @Test func aTimeComesFromItsPhraseAtAnyDistance() {
        let filler = (0..<9).map { ActionTestFixtures.utterance($0 + 2, "Ola", "Dobrze, to jasne.") }
        let invite = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            utterances: [ActionTestFixtures.utterance(1, "Ola", "Zaproś Kamila na demo o piętnastej.")] + filler + [
                ActionTestFixtures.utterance(11, "Marta", "Ok, wyślę mu zaproszenie na piątek."),
                ActionTestFixtures.utterance(12, "Ola", "O siedemnastej mam lekarza, o 25 nikt nie pracuje."),
            ])
        func time(_ time: String, _ phrase: String?) -> String? {
            ActionGuard(meeting: invite).check([
                ActionGuard.Proposal(
                    kind: .event, quote: "wyślę mu zaproszenie", speaker: "Marta", title: "Demo", time: time,
                    timePhrase: phrase)
            ]).kept.first?.proposal.time
        }
        #expect(time("15:00", "o piętnastej") == "15:00")
        #expect(time("17:00", nil) == nil)
        #expect(time("17:00", "na piątek") == nil)
        #expect(time("25:00", "o 25") == nil)
        #expect(time("16:00", "o szesnastej") == nil)
    }

    /// "Na dziesiątą" out of "na dziesiątą trzydzieści" is not ten o'clock.
    @Test func aTimePhraseCutShortGivesNoTime() {
        let supplier = ActionGuard.Meeting(
            date: day(2026, 11, 23),
            speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "Umówię nas z dostawcą na pojutrze, na dziesiątą trzydzieści.")
            ])
        func time(_ time: String, _ phrase: String) -> String? {
            ActionGuard(meeting: supplier).check([
                ActionGuard.Proposal(
                    kind: .event, quote: "Umówię nas z dostawcą", speaker: "Marta", title: "Dostawca", time: time,
                    timePhrase: phrase)
            ]).kept.first?.proposal.time
        }
        for given in ["10:00", "10:30", "22:30"] { #expect(time(given, "na dziesiątą") == nil) }
        #expect(time("10:30", "na dziesiątą trzydzieści") == "10:30")
        #expect(time("22:30", "na dziesiątą trzydzieści") == "22:30")
        #expect(time("10:00", "na dziesiątą trzydzieści") == nil)
    }

    /// Owner's decision of 2026-12-13: an hour that can be in both halves of the day is the one of them the model chose.
    /// Any other time, or none, leaves the field to the user. A day with two readings stays empty
    /// (`aDayWithAnAlternativeIsEmpty`).
    @Test func theModelMayOnlyChooseAReadingOfAnAmbiguousHour() {
        func time(_ line: String, _ given: String?, _ phrase: String) -> String? {
            ActionGuard(
                meeting: talk(
                    [("Marta", line)],
                    speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)])
            ).check([
                ActionGuard.Proposal(
                    kind: .event, quote: line, speaker: "Marta", title: "Demo", time: given, timePhrase: phrase)
            ]).kept.first?.proposal.time
        }
        for (line, phrase) in [("Zrobię demo o trzeciej", "o trzeciej"), ("I'll run the demo at three", "at three")] {
            #expect(time(line, "15:00", phrase) == "15:00")
            #expect(time(line, "03:00", phrase) == "03:00")
            for other in ["16:00", "04:00", "15:01", "03:30", "27:00", "soon", "", nil] {
                #expect(time(line, other, phrase) == nil, "\(other ?? "none")")
            }
        }
        for given in ["03:00", "15:00", nil] {
            // The phrase's own line says which half it is, also when the model cut that off: nothing is left to choose.
            #expect(time("Zrobię demo o trzeciej po południu", given, "o trzeciej") == "15:00")
            #expect(time("I'll run the demo at 03:00 pm", given, "at 03:00") == nil)
            #expect(time("I'll run the demo at 03:00 pm", given, "at 03:00 pm") == "15:00")
            // Two hours, or a word that moves one, are no choice between the halves of the day.
            #expect(time("Zrobię demo o 15 albo o 16", given, "o 15") == nil)
            #expect(time("Zrobię demo po 15", given, "15") == nil)
        }
    }

    /// The times of the spike corpus as their transcript lines say them, with the time of the gold. Nine of the thirteen
    /// do not say the half of the day: there the gold's time is accepted as the model's choice, and without it the field
    /// is empty.
    @Test func timesOfTheCorpus() {
        let times: [(id: String, line: String, phrase: String, gold: String, isAmbiguous: Bool)] = [
            (
                "en02-client a2", "I'll schedule the kickoff for December first at ten, with you", "at ten", "10:00",
                true
            ),
            ("en04-in-person a1", "I'll put the review on the calendar for Monday at two", "at two", "14:00", true),
            ("pl01-sprint a2", "Zrobię nam retro w przyszły wtorek o czternastej", "o czternastej", "14:00", false),
            (
                "pl04-dates a1", "Umówię nas z dostawcą na pojutrze, na dziesiątą trzydzieści.",
                "na dziesiątą trzydzieści", "10:30", true
            ),
            (
                "pl04-dates a3", "Wpiszę przegląd kwartalny na trzeciego grudnia o dziewiątej, dla całej trójki",
                "o dziewiątej", "09:00", true
            ),
            (
                "pl06-recruiting a1", "To umówię rozmowę z panem Kowalem na piątek o jedenastej.", "o jedenastej",
                "11:00", true
            ),
            (
                "pl07-in-person a2", "Zarezerwuję salę na warsztat w poniedziałek od dziewiątej do dwunastej.",
                "od dziewiątej do dwunastej", "09:00", true
            ),
            (
                "pl08-status a3", "w czwartek, a nie, przepraszam, w piątek o trzynastej. W czwartek mam audyt.",
                "o trzynastej", "13:00", false
            ),
            (
                "pl09-support a3", "To zadzwońmy w czwartek o szesnastej i sprawdzimy, czy logowanie działa.",
                "o szesnastej", "16:00", false
            ),
            (
                "pl10-listener a1", "zaproś proszę Kamila na środowe demo o piętnastej, on robił integrację",
                "o piętnastej", "15:00", false
            ),
            (
                "pl11-long-roadmap a3", "umówię nas z Vortexem na środę dwudziestego piątego o jedenastej Ania",
                "o jedenastej", "11:00", true
            ),
            (
                "pl12-long-agency a1", "umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej",
                "o wpół do trzeciej", "14:30", true
            ),
            (
                "pl12-long-agency a4", "wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek o dziesiątej",
                "o dziesiątej", "10:00", true
            ),
        ]
        for item in times {
            let checker = ActionGuard(
                meeting: talk(
                    [("Marta", item.line)],
                    speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)]))
            func time(_ given: String?) -> String? {
                checker.check([
                    ActionGuard.Proposal(
                        kind: .event, quote: item.line, speaker: "Marta", title: "Spotkanie", time: given,
                        timePhrase: item.phrase)
                ]).kept.first?.proposal.time
            }
            #expect(time(item.gold) == item.gold, "\(item.id)")
            for other in [nil, "17:45"] {
                #expect(time(other) == (item.isAmbiguous ? nil : item.gold), "\(item.id)")
            }
        }
        #expect(times.count { $0.isAmbiguous } == 9)
    }

    /// A date phrase cut off from the words that open it is open too.
    @Test func aDayWithAnAlternativeIsEmpty() {
        func date(_ line: String, _ phrase: String) -> ActionDay? {
            ActionGuard(
                meeting: talk(
                    [("Marta", line)],
                    speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)])
            ).check([
                ActionGuard.Proposal(
                    kind: .mail, quote: line, speaker: "Marta", title: "Raport", date: day(2026, 11, 19),
                    datePhrase: phrase)
            ]).kept.first?.proposal.date
        }
        for phrase in ["tomorrow", "tomorrow or the day after", "tomorrow or the day after tomorrow"] {
            #expect(date("I'll send it tomorrow or the day after tomorrow", phrase) == nil, "\(phrase)")
        }
        #expect(date("I'll send it on Friday or maybe on Monday", "on Friday") == nil)
        #expect(date("I'll send it on Friday or maybe on Monday", "on Monday") == nil)
        #expect(date("Wyślę to w piątek albo w poniedziałek", "w piątek") == nil)
        #expect(date("Wyślę to po piątku", "piątku") == nil)
        #expect(date("Wyślę to, ale nie w piątek", "w piątek") == nil)
        // The year that stands beside the phrase is the year, also when the model left it out.
        #expect(date("I'll send it on 3 December 2027", "3 December") == day(2027, 12, 3))
        // "No" in an answer denies nothing, and another sentence is another day.
        #expect(date("Nie, w piątek to wyślę", "w piątek") == day(2026, 11, 20))
        #expect(date("Wyślę to w piątek. W poniedziałek mam urlop", "w piątek") == day(2026, 11, 20))
        #expect(date("Wyślę to w piątek, bo w poniedziałek mam urlop", "w piątek") == day(2026, 11, 20))
    }

    /// D1: an address said in the meeting, by the user or by somebody else, is in no field; the recipients stay.
    @Test func anAddressSaidInTheMeetingIsNotFilledIn() throws {
        let said = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            utterances: [
                ActionTestFixtures.utterance(1, "Ola", "Wyślij to Annie Kowalskiej, anna@tajne.example."),
                ActionTestFixtures.utterance(2, "Marta", "Wyślę raport Annie, kopia na biuro@firma.example."),
            ])
        let result = ActionGuard(meeting: said).check([
            action(
                quote: "Wyślę raport Annie", title: "Raport", kind: .mail, assignee: nil,
                to: [
                    ActionPerson(name: "Anna Kowalska", address: "anna@tajne.example"),
                    ActionPerson(name: "Anna", address: "biuro@firma.example"),
                ],
                participants: [ActionPerson(name: "Anna", address: "anna@tajne.example")],
                toEmails: ["anna@tajne.example", "biuro@firma.example"], date: nil, datePhrase: nil)
        ])
        let kept = try #require(result.kept.first).proposal
        #expect(kept.to == [ActionPerson(name: "Anna Kowalska"), ActionPerson(name: "Anna")])
        #expect(kept.participants == [ActionPerson(name: "Anna")])
        #expect(kept.toEmails == [])
        #expect(result.report.emailRemoved == 2)
    }

    /// The quote is evidence, not a field: it is the transcript's text, with the address in it masked (owner's decision
    /// of 2026-12-13).
    @Test func theQuoteIsTheTranscriptsWithTheAddressMasked() {
        let said = ActionGuard.Meeting(
            date: day(2026, 11, 18), speakers: [ActionTestFixtures.speaker("ola", "Ola")],
            utterances: [ActionTestFixtures.utterance(1, "Ola", "Proszę wysłać umowę prawnikowi, anna@tajne.example.")])
        let result = ActionGuard(meeting: said).check([
            action(
                quote: "prosze wyslac umowe prawnikowi anna@tajne.example", title: "Umowa", kind: .mail,
                assignee: nil, date: nil, datePhrase: nil)
        ])
        #expect(result.kept.first?.proposal.quote == "Proszę wysłać umowę prawnikowi, anna@…")
    }

    /// A person said by full name, in any case, gets the address of the one guest with that name (D1).
    @Test func aGuestAddressIsMatchedByFullName() {
        var invited = meeting
        invited.utterances.append(ActionTestFixtures.utterance(17, "Marta", "Wyślę to Annie Kowalskiej."))
        invited.inviteGuests = [
            ActionGuard.Guest(name: "Kowalska, Anna", address: " anna@firma.example "),
            ActionGuard.Guest(name: "Ola Nowak", address: "ola@firma.example"),
            ActionGuard.Guest(name: "Tomek", address: "tomek@firma.example"),
        ]
        func address(_ name: String) -> String? {
            let result = ActionGuard(meeting: invited).check([action(to: [ActionPerson(name: name)])])
            #expect(result.kept.first?.proposal.to.map(\.name) == [name])
            return result.kept.first?.proposal.to.first?.address
        }
        #expect(address("Anna Kowalska") == "anna@firma.example")
        #expect(address("Tomek") == "tomek@firma.example")
        // A speaker is called Ola, and nobody said she is this guest.
        #expect(address("Ola") == nil)
        // The only Anna of the meeting, by her first name alone (owner's decision of 2026-12-13).
        #expect(address("Anna") == "anna@firma.example")
    }

    /// An invite entry that is not one plain address fills nothing.
    @Test func aBrokenGuestAddressIsNotUsed() {
        for broken in ["", "tomek", "tomek@", "a@b, c@d", "tomek@firma.example\u{202E}", "<tomek@firma.example>"] {
            var invited = meeting
            invited.inviteGuests = [ActionGuard.Guest(name: "Tomek", address: broken)]
            let result = ActionGuard(meeting: invited).check([action(to: [ActionPerson(name: "Tomek")])])
            #expect(result.kept.first?.proposal.to == [ActionPerson(name: "Tomek", speakerID: "tomek")], "\(broken)")
        }
    }

    /// The model's speaker reference is not trusted: it is the speaker with that full name, or none.
    @Test func aSpeakerReferenceComesFromTheMeeting() {
        let result = ActionGuard(meeting: meeting).check([
            action(to: [
                ActionPerson(name: "Tomek", speakerID: "marta"), ActionPerson(name: "Windows", speakerID: "ola"),
            ])
        ])
        #expect(result.kept.first?.proposal.to.map(\.speakerID) == ["tomek", nil])
    }

    /// V5: a link comes only from the user's own line, not from another speaker's words.
    @Test func aLinkSaidByAnotherSpeakerIsNotFilledIn() {
        let linksMeeting = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "wyślę raport, link https://firma.pl/raport"),
                ActionTestFixtures.utterance(2, "Ola", "to jest https://tajne.pl/dokument"),
            ])
        let result = ActionGuard(meeting: linksMeeting).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "wyślę raport, link https://firma.pl/raport", speaker: "Marta", title: "Raport",
                links: ["https://firma.pl/raport", "https://tajne.pl/dokument"])
        ])
        #expect(result.kept.first?.proposal.links == ["https://firma.pl/raport"])
        #expect(result.report.linkRemoved == 1)
    }

    /// The speaker role: the user's own line, another resolved speaker, and an unsure line with its candidates.
    @Test func theSpeakerRoleFollowsTheLineAndTheChannel() {
        let own = ActionGuard(meeting: meeting).check([action()])
        #expect(own.kept.first?.speaker.role == .self)

        let other = ActionGuard(meeting: meeting).check([
            action(
                quote: "Ja wyślę mu maila z podsumowaniem po spotkaniu", speaker: "Marta", title: "Podsumowanie",
                kind: .mail, assignee: nil, date: nil, datePhrase: nil)
        ])
        #expect(other.kept.first?.speaker.role == .other)

        // channels mode: "Mówca 2" is a track that may hold several people, so the card must ask.
        let unsure = ActionGuard(meeting: ActionTestFixtures.longAgency()).check([
            ActionGuard.Proposal(
                kind: .task, quote: "ja wpiszę spotkanie z drukarnią na przyszły tydzień", speaker: "Mówca 4",
                title: "Spotkanie z drukarnią")
        ])
        #expect(unsure.kept.first?.speaker.role == .unsure)
        #expect(unsure.kept.first?.speaker.candidates.contains(where: \.isSelf) == true)
    }

    private func talk(
        _ lines: [(String, String)], speakers: [ActionGuard.Speaker], mode: SpeakerMode = .diarized,
        guests: [ActionGuard.Guest] = []
    ) -> ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: day(2026, 11, 18), speakerMode: mode, speakers: speakers,
            utterances: lines.enumerated().map { index, line in
                ActionGuard.Utterance(
                    id: index + 1, speakerID: speakers.first { $0.label == line.0 }?.id, speaker: line.0, text: line.1)
            }, inviteGuests: guests)
    }

    /// Spike §4.6 and spec line 710: another speaker's own promise is their task, assigned to them, role `other`.
    @Test func anotherSpeakersOwnPromiseIsTheirTask() {
        let promised = talk(
            [
                ("Marta", "Dobra, zaczynamy."),
                ("Natalia", "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu."),
            ],
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("natalia", "Natalia"),
            ])
        for proposed in [ActionPerson(name: "Natalia"), nil, ActionPerson(name: "Marta")] {
            let result = ActionGuard(meeting: promised).check([
                ActionGuard.Proposal(
                    kind: .task, quote: "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu",
                    speaker: "Marta", title: "Uzupełnienie dokumentacji", assignee: proposed)
            ])
            #expect(result.kept.first?.speaker.role == .other)
            // A writer that says Marta does it, against the line's speaker, or names nobody, makes the card ask.
            let isNatalia = proposed?.name == "Natalia"
            #expect(
                result.kept.first?.proposal.assignee
                    == (isNatalia ? ActionPerson(name: "Natalia", speakerID: "natalia") : nil))
            #expect(result.kept.first?.asksWhoDoesIt == (proposed?.name == "Marta"))
            #expect(result.kept.first?.isAssigneeNamed == false)
        }
    }

    /// Spec rule 4: the person the quote names, only when the name is the full name of one participant.
    @Test func theAssigneeIsTheNamedParticipant() {
        let speakers = [
            ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("natalia", "Natalia"), ActionTestFixtures.speaker("ola", "Ola"),
            ActionTestFixtures.speaker("jan1", "Jan Nowak"), ActionTestFixtures.speaker("jan2", "Jan Kowalski"),
        ]
        let planning = talk(
            [
                ("Natalia", "Ola założy ticket na dokumentację."),
                ("Natalia", "Marta, założę ten ticket na testy."),
                ("Natalia", "Ticket na raport dam Janowi."),
                ("Natalia", "Ticket na eksport dam Janowi Nowakowi."),
                ("Natalia", "Ticket na logo dam Kubie."),
                ("Natalia", "Ticket na stronę dam Ewie Lis."),
            ], speakers: speakers, guests: [ActionGuard.Guest(name: "Ewa Lis", address: "ewa@firma.example")])
        func assignee(_ quote: String, _ name: String) -> ActionPerson? {
            ActionGuard(meeting: planning).check([
                ActionGuard.Proposal(
                    kind: .task, quote: quote, speaker: "Natalia", title: "Ticket", assignee: ActionPerson(name: name))
            ]).kept.first?.proposal.assignee
        }
        let natalia = ActionPerson(name: "Natalia", speakerID: "natalia")
        #expect(assignee("Ola założy ticket na dokumentację", "Ola") == ActionPerson(name: "Ola", speakerID: "ola"))
        // Named somewhere else and only called: the writer's person is not borne out, so nobody is written in.
        #expect(assignee("założę ten ticket na testy", "Ola") == nil)
        #expect(assignee("Marta, założę ten ticket na testy", "Marta") == nil)
        #expect(assignee("założę ten ticket na testy", "Natalia") == natalia)
        // Given away, to one of two Jans or to nobody who takes part: nobody is written in.
        #expect(assignee("Ticket na raport dam Janowi", "Jan") == nil)
        #expect(assignee("Ticket na logo dam Kubie", "Kuba") == nil)
        #expect(
            assignee("Ticket na eksport dam Janowi Nowakowi", "Jan Nowak")
                == ActionPerson(name: "Jan Nowak", speakerID: "jan1"))
        // Two participants with one name: nothing says which of them.
        var twins = planning
        twins.speakers.append(ActionTestFixtures.speaker("ola2", "Ola"))
        let ofTwins = ActionGuard(meeting: twins).check([
            ActionGuard.Proposal(
                kind: .task, quote: "Ola założy ticket na dokumentację", speaker: "Natalia", title: "Ticket",
                assignee: ActionPerson(name: "Ola"))
        ])
        #expect(ofTwins.kept.first?.proposal.assignee == nil)
        #expect(ofTwins.kept.first?.asksWhoDoesIt == true)
        // A guest of the invite who said nothing takes part too.
        #expect(
            assignee("Ticket na stronę dam Ewie Lis", "Ewa Lis")
                == ActionPerson(name: "Ewa Lis", address: "ewa@firma.example"))
    }

    /// Spec rule 4 and line 710: naming somebody is not giving them the task. The speaker's own promise keeps it with the
    /// speaker; the task goes to the person the quote gives it to, who does it, who is asked to, or whom the speaker's
    /// new ticket is for.
    static let assignments: [(String, String?)] = [
        // Only mentioned: the speaker does it.
        ("I'll file the ticket Ola asked for", nil), ("Wyślę ticket dla Oli", nil),
        ("Założę ticket, Ola o to prosiła", nil), ("Wyślę Oli ticket na testy", nil),
        ("Założę ticket i dam Oli znać", nil), ("Założę ticket i dam Oli dostęp", nil),
        ("I'll open a ticket and give Ola access", nil), ("I'll open a ticket to give Ola a hand", nil),
        ("Założę ticket z Olą", nil), ("Ticket po Oli przejmę", nil), ("I'll check Ola's ticket", nil),
        ("I will file it, Ola will test it", nil), ("Założę ticket, a Ola zrobi resztę", nil),
        ("Nie przypiszę Oli tego ticketu", nil), ("I won't assign it to Ola", nil), ("Ola nie założy ticketu", nil),
        ("Ola założyła ticket", nil), ("Ola ma problem, trzeba ticket", nil), ("Ola will not file it", nil),
        ("Ola prosiła o ticket", nil), ("Ola, założę ten ticket", nil),
        // The speaker's own new ticket for Ola (`ActionTicketFor`, an assumption of 2026-12-23).
        ("I'll file the ticket for Ola", "Ola"), ("Założę ticket dla Oli", "Ola"),
        // Given to Ola.
        ("Założę ticket i przypiszę Oli", "Ola"), ("Ticket na testy dam Oli", "Ola"),
        ("Zakładam ticket i daję go Oli", "Ola"),
        ("Przypisuję ten ticket Oli, termin piątek", "Ola"), ("Najlepiej dać go Oli, bo już w tym siedzi", "Ola"),
        ("I'll file it and give it to Ola", "Ola"), ("I'll assign the ticket to Ola", "Ola"),
        ("I'll assign Ola", "Ola"),
        ("I'll hand this ticket to Ola", "Ola"),
        // Ola does it.
        ("Ola założy ticket na testy", "Ola"), ("Niech Ola to zrobi", "Ola"), ("Ola ma założyć ticket", "Ola"),
        ("Ola się tym zajmie", "Ola"), ("Ola will file the ticket", "Ola"), ("Ola is going to file it", "Ola"),
        ("Let Ola file it", "Ola"),
        // Ola is asked.
        ("Ola, możesz założyć ticket?", "Ola"), ("Ola, załóż ticket", "Ola"), ("Ola, could you file a ticket?", "Ola"),
        ("Can you file it, Ola?", "Ola"), ("Olu, założysz ten ticket?", "Ola"),
    ]

    @Test(arguments: assignments)
    func aMentionIsNoAssignment(_ line: String, _ expected: String?) throws {
        let planning = talk(
            [("Natalia", line)],
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("natalia", "Natalia"), ActionTestFixtures.speaker("ola", "Ola"),
            ])
        let kept = try #require(
            ActionGuard(meeting: planning).check([
                ActionGuard.Proposal(
                    kind: .task, quote: line, speaker: "Natalia", title: "Ticket", assignee: ActionPerson(name: "Ola"))
            ]).kept.first)
        // Where the words do not give it to Ola, whom the writer named, the card asks.
        #expect(
            kept.proposal.assignee == expected.map { ActionPerson(name: $0, speakerID: $0.lowercased()) }, "\(line)")
        #expect(kept.refused.contains(.assignee) == (expected == nil), "\(line)")
        #expect(kept.asksWhoDoesIt == (expected == nil), "\(line)")
    }

    /// The quote ends at the name, the line does not: "dam Oli znać" gives nobody a task.
    @Test func aQuoteCutShortGivesNobodyTheTask() {
        let planning = talk(
            [("Marta", "Założę ticket i dam Tomkowi znać jutro")],
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("tomek", "Tomek"),
            ])
        let result = ActionGuard(meeting: planning).check([
            ActionGuard.Proposal(
                kind: .task, quote: "Założę ticket i dam Tomkowi", speaker: "Marta", title: "Ticket",
                assignee: ActionPerson(name: "Tomek"))
        ])
        #expect(result.kept.first?.proposal.assignee == nil && result.kept.first?.asksWhoDoesIt == true)
    }

    /// "Anna" can be Ann: the task goes to neither of them, and not to the speaker either.
    @Test func aTaskForOneOfTwoNamesakesAsks() {
        let planning = talk(
            [("Marta", "Ticket na testy dam Anna Lee")],
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ann", "Ann Lee"), ActionTestFixtures.speaker("anna", "Anna Lee"),
            ])
        for name in ["Ann Lee", "Anna Lee"] {
            let result = ActionGuard(meeting: planning).check([
                ActionGuard.Proposal(
                    kind: .task, quote: "Ticket na testy dam Anna Lee", speaker: "Marta", title: "Testy",
                    assignee: ActionPerson(name: name))
            ])
            #expect(result.kept.first?.proposal.assignee == nil)
            #expect(result.kept.first?.asksWhoDoesIt == true)
        }
    }

    /// Spec rule 2: a generic label is unsure only where several voices share the channel.
    @Test func aGenericLabelIsUnsureByTheVoicesOfItsChannel() {
        func role(_ speakers: [ActionGuard.Speaker], _ label: String, _ mode: SpeakerMode) -> ActionSpeaker? {
            ActionGuard(meeting: talk([(label, "Wyślę raport.")], speakers: speakers, mode: mode)).check([
                ActionGuard.Proposal(kind: .task, quote: "Wyślę raport", speaker: label, title: "Raport")
            ]).kept.first?.speaker
        }
        // A meeting in a room: every voice is on the microphone and nobody is marked as the user.
        let room = [
            // On the other track, so never a candidate here.
            ActionTestFixtures.speaker("6", "Zenon", channel: .system),
            ActionTestFixtures.speaker("1", "Mówca 1", channel: .mic),
            ActionTestFixtures.speaker("2", "Mówca 2", channel: .mic),
            ActionTestFixtures.speaker("3", "Iwona", channel: .mic),
            ActionTestFixtures.speaker("4", "Adam", channel: .mic),
            ActionTestFixtures.speaker("5", "Ewa", channel: .mic),
        ]
        let inRoom = role(room, "Mówca 1", .diarized)
        #expect(inRoom?.role == .unsure)
        #expect(
            inRoom?.candidates == [
                ActionSpeaker.Candidate(id: ActionGuard.userCandidateID, name: SpeakerLabels.me, isSelf: true),
                ActionSpeaker.Candidate(id: "3", name: "Iwona"), ActionSpeaker.Candidate(id: "4", name: "Adam"),
            ])
        // Nobody in the room is marked as the user, so it may be the user's own voice: it is asked, Ewa first.
        let named = role(room, "Ewa", .diarized)
        #expect(named?.role == .unsure)
        #expect(named?.candidates.map(\.name) == [SpeakerLabels.me, "Ewa", "Iwona"])
        // A call with one other person: one voice on the system track, however it is called.
        let call = [
            ActionTestFixtures.speaker("ja", "Ja", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("1", "Mówca 1"),
        ]
        #expect(role(call, "Mówca 1", .diarized)?.role == .other)
        #expect(role(call, "Ja", .diarized)?.role == .self)
        // Without diarization "Inni" may be anyone.
        let channels = [
            ActionTestFixtures.speaker("ja", "Ja", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("inni", "Inni"),
        ]
        #expect(role(channels, "Inni", .channels)?.role == .unsure)
        #expect(
            role([ActionTestFixtures.speaker("1", "Mówca 1", channel: .mic)], "Mówca 1", .channels)?.role == .unsure)
    }

    /// No speaker id: unsure, also when the label is the user's, with the candidates of the line's own channel.
    @Test func aLineWithoutASpeakerIsUnsure() {
        var unresolved = meeting
        unresolved.utterances[4].speakerID = nil
        unresolved.utterances[4].channel = .system
        let result = ActionGuard(meeting: unresolved).check([
            action(quote: "założę ticket na eksport CSV", assignee: nil)
        ])
        #expect(result.kept.first?.speaker.role == .unsure)
        #expect(result.kept.first?.speaker.candidates.map(\.id) == ["marta", "tomek", "ola"])
        #expect(result.kept.first?.ownerID == nil)
        // Nobody is certain, so nobody is the assignee.
        #expect(result.kept.first?.proposal.assignee == nil)
        unresolved.utterances[4].channel = nil
        let noChannel = ActionGuard(meeting: unresolved).check([action(quote: "założę ticket na eksport CSV")])
        #expect(noChannel.kept.first?.speaker.candidates.map(\.id) == ["marta"])
    }

    /// A window of a long meeting keeps the line numbers of the whole transcript, with gaps.
    @Test func lineNumbersMayBeSparse() {
        var window = meeting
        for index in window.utterances.indices { window.utterances[index].id = 9_000 + index * 37 }
        let result = ActionGuard(meeting: window).check([action()]).kept.first
        #expect(result?.utterance == 9_000 + 4 * 37)
        #expect(result?.proposal.sourceIndex == 9_000 + 4 * 37)
        #expect(result?.proposal.date == day(2026, 11, 20))
    }

    /// The same words of two speakers do not tell who promised.
    @Test func aQuoteTwoSpeakersSaidIsUnsure() {
        let both = talk(
            [("Marta", "Dobrze, wyślę raport."), ("Ola", "Nie, ja wyślę raport.")],
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ])
        func role(_ quote: String) -> ActionSpeaker.Role? {
            ActionGuard(meeting: both).check([
                ActionGuard.Proposal(kind: .mail, quote: quote, speaker: "Marta", title: "Raport")
            ]).kept.first?.speaker.role
        }
        #expect(role("wyślę raport") == .unsure)
        #expect(role("Dobrze, wyślę raport") == .self)
    }

    /// A phrase said more often than the guard looks at proves nothing: the one place that differs may be the next one.
    @Test func aPhraseSaidTooOftenIsUncertain() throws {
        let speakers = [
            ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("ola", "Ola"),
        ]
        func kept(_ times: Int, _ last: [(String, String)]) throws -> ActionGuard.Guarded {
            let lines = Array(repeating: ("Marta", "Wyślę raport jutro o czternastej."), count: times) + last
            return try #require(
                ActionGuard(meeting: talk(lines, speakers: speakers)).check([
                    ActionGuard.Proposal(
                        kind: .task, quote: "Wyślę raport", speaker: "Marta", title: "Raport", datePhrase: "jutro",
                        timePhrase: "o czternastej")
                ]).kept.first)
        }
        let few = try kept(10, [])
        #expect(few.speaker.role == .self)
        #expect(few.ownerID == "marta")
        let many = try kept(1_000, [("Ola", "Wyślę raport.")])
        #expect(many.speaker.role == .unsure)
        #expect(many.ownerID == nil)
        #expect(many.proposal.assignee == nil)

        // The phrase is not in the quote's own line, and its last place says something else.
        func fields(_ times: Int) throws -> ActionGuard.Proposal {
            let lines =
                [("Marta", "Wyślę raport.")] + Array(repeating: ("Ola", "Najlepiej jutro o 14."), count: times)
                + [("Ola", "Najlepiej jutro albo w piątek, o 14 albo o 15.")]
            return try #require(
                ActionGuard(meeting: talk(lines, speakers: speakers)).check([
                    ActionGuard.Proposal(
                        kind: .task, quote: "Wyślę raport", speaker: "Marta", title: "Raport",
                        datePhrase: "najlepiej jutro",
                        timePhrase: "o 14")
                ]).kept.first
            ).proposal
        }
        for times in [3, 1_000, 6_000] {
            let action = try fields(times)
            #expect(action.date == nil, "\(times)")
            #expect(action.time == nil, "\(times)")
        }
    }

    /// The quote's own line decides, however often the phrase was said before it.
    @Test func thePhraseOfTheOwnLineIsFoundAmongMany() {
        let lines =
            Array(repeating: ("Ola", "To jutro o 14."), count: 1_500) + [("Marta", "Wyślę raport jutro o 14.")]
        let result = ActionGuard(
            meeting: talk(
                lines,
                speakers: [
                    ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                    ActionTestFixtures.speaker("ola", "Ola"),
                ])
        ).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "Wyślę raport jutro", speaker: "Marta", title: "Raport", datePhrase: "jutro",
                timePhrase: "o 14")
        ])
        #expect(result.kept.first?.proposal.date == day(2026, 11, 19))
        #expect(result.kept.first?.proposal.time == "14:00")
    }

    /// Spec rule 5: a number in words counts like one in digits.
    @Test func anInventedNumberInWordsIsRefused() {
        let guardInstance = ActionGuard(meeting: meeting)
        for title in ["Eksport dla trzystu klientów", "Eksport dla ３００ klientów", "Eksport dla 300 tysięcy"] {
            #expect(guardInstance.check([action(title: title)]).report.quotedTitleNumber == 1, "\(title)")
        }
        let text = guardInstance.check([action(description: "Dotyczy dwóch miliardów wierszy.")])
        #expect(text.kept.first?.proposal.uncheckedNumbers.isEmpty == false)
        let said = ActionGuard(meeting: ActionTestFixtures.longAgency()).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "tak wyślę Oskarowi wycenę", speaker: "Ja", title: "Wycena: 42 tysiące",
                description: "Czterdzieści dwa tysiące netto, 42 000.")
        ])
        #expect(said.kept.first?.proposal.description == "Czterdzieści dwa tysiące netto, 42 000.")
    }

    /// Rule 5: two numbers said one after the other are not their sum.
    @Test func anEnumerationDoesNotSupportItsSum() {
        let counted = talk(
            [("Marta", "We have two and three customers there, and I will write the summary for them today.")],
            speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)])
        func report(_ title: String) -> ActionGuard.Report {
            ActionGuard(meeting: counted).check([
                ActionGuard.Proposal(
                    kind: .mail, quote: "I will write the summary for them", speaker: "Marta", title: title)
            ]).report
        }
        #expect(report("Summary for five customers").quotedTitleNumber == 1)
        #expect(report("Summary for 5 customers").quotedTitleNumber == 1)
        #expect(report("Summary for three customers").quotedTitleNumber == 0)
    }

    /// The set of the user's links is made once for the meeting, not again for every field of every proposal: checking
    /// the same proposals costs about the same with a hundred times as many links. This thread's CPU time, so the load
    /// of the machine does not count.
    @Test func theUsersLinksAreCollectedOnce() {
        let link = "https://firma.example/7/0"
        func time(linksPerLine: Int) -> Duration {
            let lines = (0..<300).map { line in
                let links = (0..<linksPerLine).map { "https://firma.example/\(line)/\($0)" }
                return ("Marta", "wyślę to i raport " + links.joined(separator: " "))
            }
            let checker = ActionGuard(
                meeting: talk(
                    lines, speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)]))
            let proposal = ActionGuard.Proposal(
                kind: .mail, quote: "wyślę to i raport", speaker: "Marta", title: "Raport",
                description: "Raport: \(link)", condition: "to i raport", links: [link])
            var kept: [ActionGuard.Guarded] = []
            let elapsed = ownTime {
                kept = checker.check(Array(repeating: proposal, count: 300)).kept
            }
            #expect(kept.count == 300)
            #expect(kept.allSatisfy { $0.proposal.links == [link] && $0.proposal.description == "Raport: \(link)" })
            return elapsed
        }
        let few = time(linksPerLine: 1)
        let many = time(linksPerLine: 100)
        #expect(many < few * 4 + .milliseconds(200), "\(few) and \(many)")
    }

    /// A long meeting with many proposals: the transcript is read once, not once per proposal.
    @Test func aThreeHourMeetingIsCheckedInBoundedTime() {
        // About 30,000 words in 2,000 utterances, with the words the searches look for in every line.
        let lines = (0..<2_000).map { index in
            (
                index.isMultiple(of: 2) ? "Marta" : "Ola",
                "Wyślę raport numer \(index) do Anny Kowalskiej w piątek o czternastej, a potem w poniedziałek zobaczymy"
                    + " co dalej z tym wszystkim, link https://firma.example/\(index)."
            )
        }
        let long = talk(
            lines,
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            guests: (0..<100).map { ActionGuard.Guest(name: "Anna Gość\($0)", address: "g\($0)@firma.example") }
                + [ActionGuard.Guest(name: "Anna Kowalska", address: "anna@firma.example")])
        let proposals = (0..<40).map { index in
            ActionGuard.Proposal(
                kind: .mail, quote: "Wyślę raport numer \(index * 2)", speaker: "Marta", title: "Raport \(index * 2)",
                description: String(repeating: "raport w piątek ", count: 20),
                to: Array(repeating: ActionPerson(name: "Anna Kowalska"), count: 20), datePhrase: "w",
                time: "14:00", timePhrase: "o czternastej", links: ["https://firma.example/\(index * 2)"])
        }
        let clock = ContinuousClock()
        var kept = 0
        let elapsed = clock.measure { kept = ActionGuard(meeting: long).check(proposals).kept.count }
        #expect(kept == 40)
        // A debug build needs about a second. The work stays small: the other suites run on the same cores.
        #expect(elapsed < .seconds(30))
    }

    /// Spike §4.7: a participant nobody named is removed; one who was named stays.
    @Test func aParticipantNobodyNamedIsRemoved() {
        let planning = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "Umówię spotkanie z Piotrem w przyszłym tygodniu."),
                ActionTestFixtures.utterance(2, "Marta", "Piotr potwierdzi termin."),
            ])
        let result = ActionGuard(meeting: planning).check([
            ActionGuard.Proposal(
                kind: .event, quote: "Umówię spotkanie z Piotrem w przyszłym tygodniu", speaker: "Marta",
                title: "Spotkanie", participants: [ActionPerson(name: "Piotr"), ActionPerson(name: "Adam")])
        ])
        #expect(result.kept.first?.proposal.participants.map(\.name) == ["Piotr"])
        #expect(result.report.personRemoved == 1)
    }

    /// Spike §4.8: a paraphrased quote and one merged from two lines are dropped, never repaired.
    @Test func paraphrasedQuotesAreDropped() {
        let guardInstance = ActionGuard(meeting: meeting)
        #expect(guardInstance.locateQuote("okej to zakładam ticket") == nil)
        #expect(guardInstance.locateQuote("za zakładam ticket") == nil)
        #expect(guardInstance.check([action(quote: "okej to zakładam ticket")]).kept.isEmpty)
    }

    /// Spike §4.3: a condition that was said stays; an invented one is flagged and not shown.
    @Test func aConditionMustBeQuoted() {
        let agency = ActionGuard(meeting: ActionTestFixtures.longAgency())
        let quoted = agency.check([
            ActionGuard.Proposal(
                kind: .task, quote: "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki",
                speaker: "Ja", title: "Poprawki", condition: "jeśli testy w piątek nie przejdą")
        ])
        #expect(quoted.kept.first?.proposal.condition == "jeśli testy w piątek nie przejdą")
        #expect(!quoted.findings[0].contains(.conditionUnquoted))
        let invented = agency.check([
            ActionGuard.Proposal(
                kind: .task, quote: "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki",
                speaker: "Ja", title: "Poprawki", condition: "jeśli zarząd zatwierdzi budżet")
        ])
        #expect(invented.findings[0].contains(.conditionUnquoted))
        #expect(invented.kept.first?.proposal.condition == nil)
        // The action stays and is marked; the card shows the quote (owner's decision of 2026-12-13).
        #expect(invented.kept.first?.isConditional == true)
        #expect(quoted.kept.first?.isConditional == true)
    }
}
