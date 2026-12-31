import LintelKit
import Testing

@testable import MeetingsPlugin

/// The merger cases of the spike (§4.4–4.5) and the rules of spec "Detection guard" rule 7: one action per
/// (kind, owner, normalised title), the latest phrase wins, and a later withdrawal removes it. Everything merged here
/// went through the guard on a synthetic meeting, so each mention has its line as evidence.
@Suite struct ActionMergerTests {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionTestFixtures.day(year, month, day)
    }

    /// Wednesday 2026-11-18; the user is Marta, and two other speakers are both called Ola.
    private func guardOver(_ lines: [(String, String)]) -> ActionGuard {
        let speakers = [
            ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("tomek", "Tomek"), ActionTestFixtures.speaker("ola1", "Ola"),
            ActionTestFixtures.speaker("ola2", "Ola"),
        ]
        return ActionGuard(
            meeting: ActionGuard.Meeting(
                date: day(2026, 11, 18), speakers: speakers,
                utterances: lines.enumerated().map { index, line in
                    ActionGuard.Utterance(
                        id: index + 1, speakerID: line.0,
                        speaker: speakers.first { $0.id == line.0 }?.label ?? "Mówca 9", text: line.1)
                }))
    }

    private func mail(
        _ quote: String, title: String = "Ankieta", description: String = "", kind: ActionKind = .mail,
        assignee: String? = nil, to: [String] = [], datePhrase: String? = nil, time: String? = nil,
        timePhrase: String? = nil, condition: String? = nil, links: [String] = []
    ) -> ActionGuard.Proposal {
        ActionGuard.Proposal(
            kind: kind, quote: quote, speaker: "Marta", title: title, description: description,
            assignee: assignee.map { ActionPerson(name: $0) }, to: to.map { ActionPerson(name: $0) },
            datePhrase: datePhrase, time: time, timePhrase: timePhrase, condition: condition, links: links)
    }

    /// Spike §4.4: a promise taken back later is removed, and nothing from before it comes back.
    @Test func aWithdrawnPromiseIsRemoved() throws {
        let checker = guardOver([
            ("marta", "Wyślę ankietę klientom w piątek."), ("tomek", "Może dział obsługi?"),
            ("marta", "Ankietę jednak wyśle dział obsługi, nie ja."), ("marta", "A jednak wyślę tę ankietę sama."),
        ])
        let first = checker.check([mail("Wyślę ankietę klientom", datePhrase: "w piątek")]).kept
        #expect(first.first?.proposal.date == day(2026, 11, 20))
        let withdrawal = try #require(
            checker.withdrawal(kind: .mail, title: "ankieta", quote: "Ankietę jednak wyśle dział obsługi"))
        #expect(ActionMerger.merge(first, withdrawing: [withdrawal]).isEmpty)

        // Promised again afterwards: the new promise stands, without the day of the old one.
        let again = first + checker.check([mail("A jednak wyślę tę ankietę sama")]).kept
        let merged = ActionMerger.merge(again, withdrawing: [withdrawal])
        #expect(merged.count == 1)
        #expect(merged.first?.utterance == 4)
        #expect(merged.first?.proposal.date == nil)
        #expect(merged.first?.proposal.datePhrase == nil)
    }

    /// A name a mail only suggests is taken over with its recipients, whatever became of its participants (LIN-124).
    @Test func aSuggestedRecipientIsTakenOverWithTheRecipients() throws {
        let checker = guardOver([
            ("marta", "Wyślę ankietę panu Bogu sławowi."), ("marta", "Tak, wyślę tę ankietę."),
        ])
        var later = mail("Tak, wyślę tę ankietę")
        later.participants = [ActionPerson(name: "Zenon")]
        let kept = checker.check([mail("Wyślę ankietę panu Bogu sławowi", to: ["Bogusław"]), later]).kept
        #expect(kept.map { $0.proposal.suggestedPeople.map(\.name) } == [["Bogusław"], []])
        let merged = ActionMerger.merge(kept, withdrawing: [])
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.suggestedPeople.map(\.name) == ["Bogusław"])
        #expect(merged.first?.proposal.to.isEmpty == true)
    }

    /// A withdrawal needs words the transcript has, of a speaker who is certain, about a named promise.
    @Test func aWithdrawalNeedsItsEvidence() {
        let checker = guardOver([("marta", "Wyślę ankietę."), ("marta", "Nie wyślę jej."), ("nikt", "Skreślam to.")])
        #expect(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "jednak wyśle ją dział obsługi") == nil)
        #expect(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Skreślam to") == nil)
        #expect(checker.withdrawal(kind: .mail, title: " ", quote: "Nie wyślę jej") == nil)
        #expect(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Nie wyślę jej")?.utterance == 2)
    }

    /// A withdrawal whose title has no word ("___") names no promise: it is refused, so two cards without a title
    /// that one "Nie wyślę jej" would otherwise match both keep standing (cx419f 4).
    @Test func aWithdrawalWithoutATitleTakesNothingBack() throws {
        let checker = guardOver([
            ("marta", "Wyślę ankietę."), ("marta", "Wyślę ofertę."), ("marta", "Nie wyślę jej."),
        ])
        let kept = checker.check([mail("Wyślę ankietę", title: ""), mail("Wyślę ofertę", title: "")]).kept
        #expect(kept.count == 2)
        let withdrawal = checker.withdrawal(kind: .mail, title: "___", quote: "Nie wyślę jej")
        #expect(withdrawal == nil)
        #expect(ActionMerger.merge(kept, withdrawing: withdrawal.map { [$0] } ?? []).count == 2)
    }

    /// Codex cx419g 5: a title is compared as the guard compares it (`ActionText.title`), so signs around it do not
    /// hide the promise from the withdrawal that names it; the card is taken back, not left asking.
    @Test func aWithdrawalTakesBackAPromiseWhoseTitleHasSigns() throws {
        let checker = guardOver([
            ("marta", "Wyślę raport."), ("marta", "Raportu jednak nie wyślę."),
        ])
        let kept = checker.check([mail("Wyślę raport", title: "_Raport_")]).kept
        #expect(kept.count == 1)
        let withdrawal = try #require(
            checker.withdrawal(kind: .mail, title: "Raport", quote: "Raportu jednak nie wyślę"))
        #expect(ActionMerger.merge(kept, withdrawing: [withdrawal]).isEmpty)
        let outcome = ActionMerger.outcome(
            of: kept, withdrawing: [withdrawal], reported: [ActionMerger.Reported(.mail, "_Raport_")])
        #expect(outcome.takenBack == 1 && outcome.idleWithdrawals == 0)
        #expect(outcome.actions.isEmpty)
    }

    /// Only the owner's own withdrawal counts, and only one said after the promise, in the same line too.
    @Test func aWithdrawalIsTheOwnersAndLater() throws {
        let checker = guardOver([
            ("marta", "Ankiety nie wyślę. No dobra, wyślę ankietę jutro."), ("tomek", "Ja tego nie wyślę."),
            ("ola1", "Wyślę raport, a nie, jednak go nie wyślę."),
        ])
        let kept = checker.check([
            mail("wyślę ankietę jutro"), mail("Wyślę raport", title: "Raport"),
        ]).kept
        let before = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Ankiety nie wyślę"))
        let someoneElse = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Ja tego nie wyślę"))
        let sameLine = try #require(checker.withdrawal(kind: .mail, title: "Raport", quote: "jednak go nie wyślę"))
        let merged = ActionMerger.merge(kept, withdrawing: [before, someoneElse, sameLine])
        #expect(merged.map(\.proposal.title) == ["Ankieta"])
    }

    /// Words that take nothing back, that are about something else, or that are not later than the promise remove nothing.
    @Test func aWithdrawalMustTakeBackThisPromise() throws {
        let checker = guardOver([
            ("marta", "Wyślę ankietę klientom."), ("marta", "Wyślę ankietę, ale nie wyślę raportu."),
            ("marta", "Nie wyślę faktury."), ("marta", "Nie ma sprawy, ankietę wyślę jutro."),
            ("marta", "Super, dzięki."),
            ("marta", "Nie wiem, co z ankietą."), ("marta", "Nie dziś, ankietę wyślę w piątek."),
            ("marta", "Nie wyślę jej faktury."), ("marta", "Ankietę skreślam."),
        ])
        let promise = checker.check([mail("Wyślę ankietę klientom")]).kept
        func withdrawal(_ quote: String) -> ActionGuard.Withdrawal? {
            checker.withdrawal(kind: .mail, title: "Ankieta", quote: quote)
        }
        // The promise's own words, a thank-you, a question and a new day.
        for quote in [
            "Wyślę ankietę klientom", "Super, dzięki", "Nie ma sprawy, ankietę wyślę jutro", "Nie wiem, co z ankietą",
            "Nie dziś, ankietę wyślę w piątek",
        ] {
            #expect(withdrawal(quote) == nil, "\(quote)")
        }
        // Something else is taken back.
        for quote in ["nie wyślę raportu", "Nie wyślę faktury", "Nie wyślę jej faktury"] {
            let other = try #require(withdrawal(quote), "\(quote)")
            #expect(ActionMerger.merge(promise, withdrawing: [other]).count == 1, "\(quote)")
        }
        let own = try #require(withdrawal("Ankietę skreślam"))
        #expect(ActionMerger.merge(promise, withdrawing: [own]).isEmpty)
    }

    /// A withdrawal begins after the promise ends: words inside the promise's own quote are its context, not later news.
    @Test func aWithdrawalIsStrictlyLater() throws {
        let checker = guardOver([("marta", "Nie wyślę ankiety, albo dobra, wyślę ankietę, a nie, ankiety nie wyślę.")])
        let whole = checker.check([mail("Nie wyślę ankiety, albo dobra, wyślę ankietę")]).kept
        let inside = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Nie wyślę ankiety"))
        #expect(ActionMerger.merge(whole, withdrawing: [inside]).count == 1)
        let after = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "ankiety nie wyślę"))
        #expect(ActionMerger.merge(whole, withdrawing: [after]).isEmpty)
    }

    /// Every earlier mention goes with the one the withdrawal names, also when it used another verb.
    @Test func aWithdrawalTakesTheEarlierMentionsToo() throws {
        let checker = guardOver([
            ("marta", "Przygotuję ankietę."), ("marta", "Wyślę ankietę."), ("marta", "Nie wyślę jej jednak."),
        ])
        let kept = checker.check([mail("Przygotuję ankietę"), mail("Wyślę ankietę")]).kept
        let withdrawal = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: "Nie wyślę jej jednak"))
        #expect(ActionMerger.merge(kept, withdrawing: [withdrawal]).isEmpty)
    }

    /// Spike §4.5: the same promise with a later day keeps one card with the later day, phrase and quote.
    @Test func aLaterDayReplacesTheEarlierOne() {
        let checker = guardOver([
            ("marta", "Dobra, wyślę Tomkowi ankietę w poniedziałek."), ("tomek", "W poniedziałek mnie nie ma."),
            ("marta", "Aha, jednak to wyślę ją we wtorek."),
        ])
        // The model may list the later mention first.
        let merged = ActionMerger.merge(
            checker.check([
                mail("to wyślę ją we wtorek", title: "ANKIETA!", datePhrase: "we wtorek"),
                mail("wyślę Tomkowi ankietę w poniedziałek", to: ["Tomek"], datePhrase: "w poniedziałek"),
            ]).kept)
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.date == day(2026, 11, 24))
        #expect(merged.first?.proposal.datePhrase == "we wtorek")
        #expect(merged.first?.proposal.quote == "to wyślę ją we wtorek")
        #expect(merged.first?.utterance == 3)
        // What the later mention does not speak about stays.
        #expect(merged.first?.proposal.to.map(\.name) == ["Tomek"])
    }

    /// What the guard refused in the latest mention is not filled in again from an older one.
    @Test func aRefusedFieldStaysEmpty() throws {
        let link = "https://firma.example/a"
        let checker = guardOver([
            ("marta", "Jeśli Tomek się zgodzi, wyślę ankietę Tomkowi w piątek o czternastej, jest na \(link)."),
            ("marta", "Jednak wyślę ankietę w przyszły wtorek o trzeciej albo o czwartej."),
        ])
        let older = mail(
            "wyślę ankietę Tomkowi w piątek", description: "Ankieta dla Tomka", to: ["Tomek"], datePhrase: "w piątek",
            timePhrase: "o czternastej", condition: "Jeśli Tomek się zgodzi", links: [link])
        let newer = mail(
            "Wyślę ankietę w przyszły wtorek", description: "Dla 300 osób", to: ["Zbigniew"],
            datePhrase: "w przyszły wtorek", timePhrase: "o trzeciej albo o czwartej",
            condition: "jeśli zarząd pozwoli",
            links: ["https://tajne.example"])
        let alone = try #require(ActionMerger.merge(checker.check([older]).kept).first).proposal
        #expect(alone.date == day(2026, 11, 20))
        #expect(alone.time == "14:00")
        #expect(alone.condition == "Jeśli Tomek się zgodzi")
        #expect(alone.links == [link])

        let both = try #require(ActionMerger.merge(checker.check([older, newer]).kept).first)
        #expect(both.isConditional)
        let merged = both.proposal
        #expect(merged.date == nil)
        #expect(merged.datePhrase == "w przyszły wtorek")
        #expect(merged.time == nil)
        #expect(merged.to.isEmpty)
        #expect(merged.condition == nil)
        #expect(merged.links.isEmpty)
        // The later text stays, with its number to be checked, and the earlier one does not take its place.
        #expect(merged.description == "Dla 300 osób" && merged.uncheckedNumbers == ["300"])

        // A third mention that speaks about none of it does not reach past the refusal either.
        let third = guardOver([
            ("marta", "Wyślę ankietę w piątek."), ("marta", "Jednak wyślę ankietę w przyszły wtorek."),
            ("marta", "Wyślę ją."),
        ])
        let last = ActionMerger.merge(
            third.check([
                mail("Wyślę ankietę w piątek", datePhrase: "w piątek"),
                mail("Wyślę ankietę w przyszły wtorek", datePhrase: "w przyszły wtorek"), mail("Wyślę ją"),
            ]).kept)
        #expect(last.count == 1)
        #expect(last.first?.proposal.date == nil)
    }

    /// Spike §4.5: a reassignment keeps one ticket and the latest person; saying nothing keeps the person; a name
    /// nobody could place does not bring the old person back.
    @Test func aReassignmentKeepsTheLatestAssignee() {
        let checker = guardOver([
            ("marta", "Ticket na eksport dam Tomkowi."), ("marta", "Ticket na eksport założę jutro."),
            ("marta", "Ticket na eksport dam Kubie."),
        ])
        func assignee(_ proposals: [ActionGuard.Proposal]) -> [String?] {
            ActionMerger.merge(checker.check(proposals).kept).map(\.proposal.assignee?.name)
        }
        let tomek = mail("Ticket na eksport dam Tomkowi", title: "Eksport", kind: .task, assignee: "Tomek")
        let restated = mail("Ticket na eksport założę jutro", title: "Eksport", kind: .task)
        let kuba = mail("Ticket na eksport dam Kubie", title: "Eksport", kind: .task, assignee: "Kuba")
        #expect(assignee([tomek]) == ["Tomek"])
        #expect(assignee([tomek, restated]) == ["Tomek"])
        // Kuba takes no part, and nothing says whether it is the same ticket: Tomek's stays his, the other has nobody
        // and not the speaker, and both ask (decision of 2026-12-28).
        #expect(assignee([tomek, restated, kuba]) == ["Tomek", nil])
        let cards = ActionMerger.merge(checker.check([tomek, restated, kuba]).kept)
        #expect(cards.allSatisfy { $0.proposal.question == .withdrawalReported })
        // Said to be a correction, it is one ticket, no longer Tomek's and not the speaker's.
        let corrected = guardOver([
            ("marta", "Ticket na eksport dam Tomkowi."), ("marta", "Ticket na eksport jednak dam Kubie."),
        ])
        let one = ActionMerger.merge(
            corrected.check([
                tomek, mail("Ticket na eksport jednak dam Kubie", title: "Eksport", kind: .task, assignee: "Kuba"),
            ]).kept)
        #expect(one.map(\.proposal.assignee?.name) == [nil])
    }

    /// What the writer gave as the person in a later mention was refused and names nobody: the person of an earlier
    /// mention does not come back, and the card asks. Nor does that mention then count as one that named somebody, so
    /// the words after it still put the speaker on the card (both `!later.refused.contains(.assignee)`).
    @Test func aRefusedPersonIsNoGapAnEarlierPersonFills() {
        let checker = guardOver([
            ("marta", "Ticket na eksport dam Tomkowi."), ("marta", "Ticket na eksport jest do założenia."),
            ("marta", "Ticket na eksport założę jutro."),
        ])
        let tomek = mail("Ticket na eksport dam Tomkowi", title: "Eksport", kind: .task, assignee: "Tomek")
        let unread = mail("Ticket na eksport jest do założenia", title: "Eksport", kind: .task, assignee: "?")
        let mine = mail("Ticket na eksport założę jutro", title: "Eksport", kind: .task, assignee: "Marta")
        #expect(ActionMerger.merge(checker.check([tomek]).kept).map(\.proposal.assignee?.name) == ["Tomek"])
        let asked = ActionMerger.merge(checker.check([tomek, unread]).kept)
        #expect(asked.map(\.proposal.assignee?.name) == [nil])
        #expect(asked.first?.proposal.unreadable.contains(.assignee) == true)
        let after = ActionMerger.merge(checker.check([tomek, unread, mine]).kept)
        // Tomek and the speaker are different people, so nobody is in the field (decision of 2026-12-29).
        #expect(after.map(\.proposal.assignee?.name) == [nil])
        // No words named a person, whatever an earlier mention named.
        #expect(after.map(\.isAssigneeNamed) == [false])
    }

    /// A later mention that says nothing about the condition does not make the promise certain.
    @Test func aConditionalPromiseStaysConditional() throws {
        let checker = guardOver([("marta", "Jak Tomek pozwoli, wyślę ankietę."), ("marta", "Wyślę ankietę jutro.")])
        let later = mail("Wyślę ankietę jutro")
        for (condition, kept) in [("jak Tomek pozwoli", "Jak Tomek pozwoli"), ("za zgodą Tomka", nil)] {
            let first = mail("wyślę ankietę", condition: condition)
            let merged = ActionMerger.merge(checker.check([first, later]).kept)
            #expect(merged.count == 1)
            #expect(merged.first?.isConditional == true)
            #expect(merged.first?.proposal.condition == kept)
        }
        #expect(ActionMerger.merge(checker.check([later]).kept).first?.isConditional == false)
    }

    /// The inverse: the ticket went to Tomek and then its speaker takes it over. An ordinary promise does not say that.
    @Test(arguments: [
        ("To jednak ja wezmę ten ticket", "Marta"), ("Ticket na eksport zrobię jednak sama", "Marta"),
        ("Przypiszę go jednak sobie", "Marta"), ("I'll take it myself", "Marta"), ("I will do it then", "Marta"),
        ("Ticket na eksport założę jutro", "Tomek"), ("I'll take a look at the ticket", "Tomek"),
        ("Nie wezmę tego ticketu", "Tomek"),
    ])
    func aTaskTakenBackByItsSpeakerIsTheirs(_ later: String, _ expected: String) {
        let checker = guardOver([("marta", "Ticket na eksport dam Tomkowi."), ("marta", later + ".")])
        for proposed in ["Marta", nil] {
            let merged = ActionMerger.merge(
                checker.check([
                    mail("Ticket na eksport dam Tomkowi", title: "Eksport", kind: .task, assignee: "Tomek"),
                    mail(later, title: "Eksport", kind: .task, assignee: proposed),
                ]).kept)
            // Where the writer names the speaker after Tomek, the two mentions name different people and nobody
            // stands on the card, whatever the words (decision of 2026-12-29). A takeover the writer names nobody
            // for asks too; only words that are no takeover, with nobody named, keep the earlier person.
            let isEarlierAlone = expected == "Tomek" && proposed == nil
            #expect(merged.map(\.proposal.assignee?.name) == [isEarlierAlone ? "Tomek" : nil], "\(later)")
        }
    }

    /// A later mention without a date keeps the deadline an earlier one named, with the phrase it came from.
    @Test func aLaterMentionKeepsAnEarlierDeadline() {
        let checker = guardOver([("marta", "Wyślę ankietę do piątku."), ("marta", "Wyślę ankietę do biura.")])
        let merged = ActionMerger.merge(
            checker.check([
                mail("Wyślę ankietę do piątku", datePhrase: "do piątku"), mail("Wyślę ankietę do biura"),
            ]).kept)
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.date == day(2026, 11, 20))
        #expect(merged.first?.proposal.datePhrase == "do piątku")
        #expect(merged.first?.utterance == 2)
    }

    /// Different titles, kinds or owners are different actions, and an owner is a speaker, not a label.
    @Test func differentTasksStayApart() {
        let checker = guardOver([
            ("marta", "Ankieta pójdzie ode mnie."), ("marta", "Wyślę raport."), ("ola1", "Ankietę to ja roześlę."),
            ("ola2", "To ja wyślę ankietę."), ("nikt", "Albo ja wyślę ankietę."), ("nikt", "Dobrze, ja wyślę ankietę."),
        ])
        let kept = checker.check([
            mail("Ankieta pójdzie ode mnie"), mail("Wyślę raport", title: "Raport"), mail("Ankietę to ja roześlę"),
            mail("To ja wyślę ankietę"), mail("Albo ja wyślę ankietę"), mail("Dobrze, ja wyślę ankietę"),
        ]).kept
        #expect(kept.count == 6)
        #expect(kept.map(\.ownerID) == ["marta", "marta", "ola1", "ola2", nil, nil])
        #expect(ActionMerger.merge(kept).count == 6)
    }

    /// Titles are compared by `ActionText.title()` (spec rule 7): signs `fold` keeps (`_`, `@`, `.`, `:`) part no
    /// word, so the same promise written with and without an underscore is one card, and a withdrawal written the
    /// other way takes it back. Joining and taking back also need the same symbols (`ActionText.titleKey()`).
    @Test func titlesAreComparedByActionTextTitle() throws {
        let checker = guardOver([
            ("marta", "Wyślę raport nowy."), ("marta", "Raportu nowego jednak nie wyślę."),
        ])
        let kept = checker.check([
            mail("Wyślę raport nowy", title: "Raport_nowy"), mail("Wyślę raport nowy", title: "Raport nowy"),
        ]).kept
        #expect(kept.count == 2)
        #expect(ActionMerger.merge(kept).count == 1)
        let withdrawal = try #require(
            checker.withdrawal(kind: .mail, title: "Raport nowy", quote: "Raportu nowego jednak nie wyślę"))
        let underscored = checker.check([mail("Wyślę raport nowy", title: "Raport_nowy")]).kept
        #expect(ActionMerger.merge(underscored, withdrawing: [withdrawal]).isEmpty)
        #expect(ActionMerger.merge(kept, withdrawing: [withdrawal]).isEmpty)
    }

    /// Two windows of the transcript propose the same quote: one card, also when the speaker is unsure or there is no
    /// title; two promises without a title are not the same one.
    @Test func theSameQuoteTwiceIsOneAction() {
        let checker = guardOver([("nikt", "Albo ja wyślę ankietę."), ("marta", "Wyślę ankietę, a potem zadzwonię.")])
        let unsure = mail("Albo ja wyślę ankietę")
        #expect(ActionMerger.merge(checker.check([unsure, unsure]).kept).count == 1)
        let untitled = [mail("Wyślę ankietę, a", title: ""), mail("potem zadzwonię", title: "")]
        #expect(ActionMerger.merge(checker.check(untitled + untitled).kept).count == 2)
    }

    // MARK: Recipients

    /// One title for two people is two emails; the same people in another case or order are the same email.
    @Test func differentRecipientsAreDifferentCards() {
        let checker = guardOver([
            ("marta", "Wyślę ankietę Tomkowi."), ("marta", "Wyślę ankietę Kubie i Tomkowi."),
            ("marta", "Ankietę wyślę jutro."), ("marta", "Ankietę wyślę Tomkowi w piątek."),
            ("marta", "Ankietę dostanie Tomek i Kuba, wyślę."),
        ])
        func merged(_ proposals: [ActionGuard.Proposal]) -> [ActionGuard.Guarded] {
            ActionMerger.merge(checker.check(proposals).kept)
        }
        let tomek = mail("Wyślę ankietę Tomkowi", to: ["Tomek"])
        let both = mail("Wyślę ankietę Kubie i Tomkowi", to: ["Kuba", "Tomek"])
        let tomorrow = mail("Ankietę wyślę jutro", datePhrase: "jutro")
        let friday = mail("Ankietę wyślę Tomkowi w piątek", to: ["Tomkowi"], datePhrase: "w piątek")
        let again = mail("Ankietę dostanie Tomek i Kuba, wyślę", to: ["Tomek", "Kuba"])

        let cards = merged([tomek, both, tomorrow, friday, again])
        #expect(cards.map { Set($0.proposal.to.map(\.name)) } == [["Tomkowi"], ["Tomek", "Kuba"]])
        // "Jutro" was said after the mail to both, so it is that one's day.
        #expect(cards.map(\.proposal.date) == [day(2026, 11, 20), day(2026, 11, 19)])
        // A mention before the first recipient, whatever the order of the answer.
        #expect(merged([both, tomorrow]).count == 1)
        // Two days and no word that says which holds: two cards, both asking (decision of 2026-12-28).
        #expect(merged([friday, tomorrow]).map(\.proposal.date) == [day(2026, 11, 20), day(2026, 11, 19)])
        #expect(merged([friday, tomorrow]).allSatisfy { $0.proposal.question == .withdrawalReported })
    }

    /// A withdrawal that names a recipient takes back that card only, one that names nobody takes them all.
    @Test func aWithdrawalMayNameItsRecipient() throws {
        let checker = guardOver([
            ("marta", "Wyślę ankietę Tomkowi."), ("marta", "Wyślę ankietę Kubie."),
            ("marta", "Ankiety Kubie jednak nie wyślę."), ("marta", "Ankiety nie wyślę."),
        ])
        let kept = checker.check([
            mail("Wyślę ankietę Tomkowi", to: ["Tomek"]), mail("Wyślę ankietę Kubie", to: ["Kuba"]),
        ]).kept
        func left(_ quote: String) throws -> [[String]] {
            let withdrawal = try #require(checker.withdrawal(kind: .mail, title: "Ankieta", quote: quote))
            return ActionMerger.merge(kept, withdrawing: [withdrawal]).map { $0.proposal.to.map(\.name) }
        }
        #expect(try left("Ankiety Kubie jednak nie wyślę") == [["Tomek"]])
        #expect(try left("Ankiety nie wyślę") == [])
    }

    /// The app and the length of a meeting travel like the rest: the latest word, or the one before it.
    @Test func theTargetAndTheLengthTravel() {
        let checker = guardOver([
            ("marta", "Umówię ankietę na godzinę."), ("marta", "Ankietę umówię w piątek."),
            ("marta", "Ankietę umówię na 45 minut, zobacz https://x.example"),
        ])
        var long = mail("Umówię ankietę na godzinę", kind: .event)
        (long.target, long.durationMinutes) = (ConnectorID(rawValue: "google"), 60)
        var later = mail("Ankietę umówię w piątek", kind: .event)
        later.target = ConnectorID(rawValue: "microsoft")
        var wrong = mail("Ankietę umówię na 45 minut", description: "https://y.example", kind: .event)
        wrong.durationMinutes = 50

        let two = ActionMerger.merge(checker.check([long, later]).kept)
        #expect(two.map(\.proposal.target?.rawValue) == ["microsoft"])
        #expect(two.map(\.proposal.durationMinutes) == [60])
        #expect(two.map(\.hadContact) == [false])
        let checked = checker.check([long, wrong, later])
        #expect(checked.report.durationRemoved == 1)
        let three = ActionMerger.merge(checked.kept)
        #expect(three.map(\.proposal.durationMinutes) == [nil])
        #expect(three.map(\.hadContact) == [true])
        // A contact taken out of an older mention still counts for the card.
        var linked = mail("Umówię ankietę na godzinę", description: "https://y.example", kind: .event)
        linked.durationMinutes = 60
        #expect(ActionMerger.merge(checker.check([linked, later]).kept).map(\.hadContact) == [true])
    }

    /// Words without a recipient belong to the card spoken of last, also when the talk came back to the first one.
    @Test func aMentionWithoutARecipientFollowsTheLastCard() {
        let checker = guardOver([
            ("marta", "Wyślę ankietę Tomkowi."), ("marta", "Wyślę ankietę Kubie."),
            ("marta", "Ankietę wyślę Tomkowi mailem."), ("marta", "Ankietę wyślę jutro."),
        ])
        let cards = ActionMerger.merge(
            checker.check([
                mail("Wyślę ankietę Tomkowi", to: ["Tomek"]), mail("Wyślę ankietę Kubie", to: ["Kuba"]),
                mail("Ankietę wyślę Tomkowi mailem", to: ["Tomek"]),
                mail("Ankietę wyślę jutro", datePhrase: "jutro"),
            ]).kept)
        let days = Dictionary(uniqueKeysWithValues: cards.map { ($0.proposal.to.map(\.name), $0.proposal.date) })
        #expect(days == [["Tomek"]: day(2026, 11, 19), ["Kuba"]: nil])
    }
}
