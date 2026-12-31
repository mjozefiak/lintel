import LintelKit
import Testing

@testable import MeetingsPlugin

/// Findings 6 to 10 of the review of PR #396 and the rows of its probe table about who does a task, what takes a
/// promise back, and names and addresses.
@Suite struct ActionReviewPeopleTests {
    private func meeting(_ lines: [String], guests: [ActionGuard.Guest] = []) -> ActionGuard {
        ActionGuard(
            meeting: ActionGuard.Meeting(
                date: ActionTestFixtures.day(2026, 12, 9),
                speakers: [
                    ActionTestFixtures.speaker("natalia", "Natalia", isSelf: true, channel: .mic),
                    ActionTestFixtures.speaker("tomek", "Tomek"),
                ],
                utterances: lines.enumerated().map {
                    ActionTestFixtures.utterance($0.offset + 1, "Natalia", $0.element)
                },
                inviteGuests: guests))
    }

    private func proposal(
        _ quote: String, title: String, to: [String] = [], assignee: String? = nil, emails: [String] = [],
        datePhrase: String? = nil
    ) -> ActionGuard.Proposal {
        ActionGuard.Proposal(
            kind: .task, quote: quote, speaker: "Natalia", title: title,
            assignee: assignee.map { ActionPerson(name: $0) },
            to: to.map { ActionPerson(name: $0) }, toEmails: emails, datePhrase: datePhrase)
    }

    // MARK: Who does it

    struct Assigned: Sendable, CustomTestStringConvertible {
        var line: String
        /// `nil`: nobody is on the card.
        var kept: String?
        var testDescription: String { line }

        init(_ line: String, _ kept: String?) {
            self.line = line
            self.kept = kept
        }
    }

    private func assignee(_ line: String) -> String? {
        meeting([line]).check([proposal(line, title: "Ticket", assignee: "Tomek")]).kept.first?.proposal.assignee?.name
    }

    /// Finding 8 and the rows that were right: no assignment is read from a question. The writer names Tomek; where the
    /// words do not bear that out, the card asks.
    @Test(arguments: [
        Assigned("Nie wiem czy Tomek założy ticket.", nil),
        Assigned("Nie wiem, czy Tomek założy ticket.", nil),
        Assigned("Kolega Tomek założy ticket czy ja?", nil),
        Assigned("Tomek założy ticket, czy ja?", nil),
        Assigned("I don't know if Tomek will file the ticket.", nil),
        Assigned("Not sure whether Tomek will file the ticket.", nil),
        Assigned("Tomek założy ticket.", "Tomek"),
        Assigned("Powiem Tomkowi, żeby założył ticket.", nil),
        Assigned("Założę ticket dla Tomka.", "Tomek"),
        Assigned("Tomek nie założy ticketu, zrobię to sama.", nil),
        Assigned("Tomek załatwi ten ticket.", nil),
        Assigned("I'll ask Tomek to file the ticket.", nil),
        Assigned("Tomek will never file it, I'll do it.", nil),
        Assigned("Tomek would file it, but he has no time.", nil),
        Assigned("Jak Tomek nie założy, to ja założę.", nil),
        // A condition of its own line, which the review calls debatable.
        Assigned("If Tomek will file the bug, fine.", nil),
    ])
    func whoDoesIt(_ assigned: Assigned) {
        #expect(assignee(assigned.line) == assigned.kept)
    }

    // MARK: Withdrawals

    struct Later: Sendable, CustomTestStringConvertible {
        var promise: String
        var line: String
        var testDescription: String { line }

        init(_ promise: String, _ line: String) {
            self.promise = promise
            self.line = line
        }
    }

    private static let english = "I'll send the report to Leo."
    private static let polish = "Wyślę raport Tomkowi."

    private func isRemoved(_ later: Later) -> Bool {
        let checker = meeting([later.promise, later.line])
        let title = later.promise == Self.english ? "Send the report" : "Wysłać raport"
        let kept = checker.check([proposal(later.promise, title: title)]).kept
        #expect(kept.count == 1)
        let withdrawal = checker.withdrawal(kind: .task, title: title, quote: later.line)
        return ActionMerger.merge(kept, withdrawing: [withdrawal].compactMap { $0 }).isEmpty
    }

    /// Finding 7: words that do not take a promise back.
    @Test(arguments: [
        Later(english, "I'll drop the report in the shared folder too."),
        Later(english, "I can't wait to see the report."),
        Later(english, "I can't send the report before Friday."),
        Later(polish, "Nie mogę się doczekać tego raportu."),
        Later(polish, "Nie wyślę raportu dzisiaj."),
        Later(polish, "Nie wyślę raportu bez twojej zgody."),
        Later(polish, "Faktury jednak nie wyślę."),
    ])
    func thePromiseStays(_ later: Later) {
        #expect(!isRemoved(later))
    }

    @Test(arguments: [
        Later(polish, "Jednak nie wyślę tego raportu."),
        Later(polish, "Jednak raport wyśle dział obsługi."),
        Later(english, "Forget the report."),
        Later(english, "Drop it, I won't send the report."),
    ])
    func thePromiseIsRemoved(_ later: Later) {
        #expect(isRemoved(later))
    }

    /// "Strictly later" for one line (a mutation that survived): a withdrawal inside the quote of a promise takes back
    /// neither that promise nor the one before it.
    @Test func aWithdrawalInsideThePromiseDoesNotReachBack() throws {
        let first = "Przygotuję raport w piątek."
        let second = "Wyślę raport, chyba że nie wyślę go."
        let checker = meeting([first, second])
        let kept = checker.check([
            proposal(first, title: "Raport", datePhrase: "w piątek"), proposal(second, title: "Raport"),
        ]).kept
        let withdrawal = try #require(checker.withdrawal(kind: .task, title: "Raport", quote: "nie wyślę go"))
        let merged = ActionMerger.merge(kept, withdrawing: [withdrawal])
        #expect(merged.count == 1)
        // It asks, without the day of the older promise.
        #expect(merged.first?.proposal.date == nil && merged.first?.proposal.question == .withdrawalReported)
    }

    /// Beside a reported withdrawal only the people come from an older mention, and the question is about them.
    @Test func noLinkOrConditionComesFromAPromiseThatWasTakenBack() throws {
        let first = "Wyślę raport https://example.com/r, jeśli prawnik się zgodzi."
        var old = proposal(first, title: "Raport", assignee: "Natalia")
        (old.links, old.condition) = (["https://example.com/r"], "jeśli prawnik się zgodzi")
        let later = proposal("Wyślę raport.", title: "Raport", assignee: "Natalia")
        let kept = meeting([first, "Wyślę raport."]).check([old, later]).kept
        func merged(_ reported: [ActionMerger.Reported]) throws -> ActionGuard.Guarded {
            let actions = ActionMerger.outcome(of: kept, withdrawing: [], reported: reported).actions
            #expect(actions.count == 1)
            return try #require(actions.first)
        }
        let plain = try merged([])
        #expect(plain.proposal.links == ["https://example.com/r"] && plain.proposal.condition != nil)
        #expect(plain.proposal.unreadable.isEmpty && plain.proposal.question == nil)
        let asks = try merged([.init(.task, "raport")])
        #expect(asks.proposal.links.isEmpty && asks.proposal.condition == nil && asks.isConditional)
        #expect(asks.proposal.unreadable == [.assignee] && asks.proposal.question == .withdrawalReported)
        // With nobody on such a card, whose task it is is stored as a question of its own, or a change of another
        // field would leave a ready card with nobody on it.
        var card = asks
        card.proposal.target = ConnectorID(rawValue: "google")
        #expect(try !#require(ActionCardContent.content(of: card, timeZone: .gmt)).flags.ownerUnknown)
        card.proposal.assignee = nil
        #expect(try #require(ActionCardContent.content(of: card, timeZone: .gmt)).flags.ownerUnknown)
        // The withdrawal is all this card asks about.
        #expect(!plain.asksBesides && !asks.asksBesides)
    }

    /// What the guard already asked about is remembered beside a reported withdrawal.
    @Test func anOtherQuestionIsRememberedBesideAReportedWithdrawal() throws {
        var kept = meeting(["Wyślę raport."]).check([proposal("Wyślę raport.", title: "Raport")]).kept
        try #require(kept.count == 1)
        kept[0].proposal.unreadable = [.date]
        kept[0].proposal.target = ConnectorID(rawValue: "google")
        let actions = ActionMerger.outcome(of: kept, withdrawing: [], reported: [.init(.task, "raport")]).actions
        #expect(actions.map(\.asksBesides) == [true])
        // And it reaches what is stored for the card.
        let stored = try actions.map { try #require(ActionCardContent.content(of: $0, timeZone: .gmt)) }
        #expect(stored.map(\.flags.asksBesides) == [true])
    }

    @Test func theQuestionIsAboutThePeopleOfItsKind() {
        #expect(ActionGuard.peopleField(of: .event) == .participants)
        #expect(ActionGuard.peopleField(of: .task) == .assignee)
        #expect(ActionGuard.peopleField(of: .mail) == .to && ActionGuard.peopleField(of: .message) == .to)
    }

    /// Finding 9, a question for the owner: two recipients under one title are two cards until it is answered, so no
    /// promise is lost without a sign.
    @Test func twoPromisesWithOneTitleAreTwoCards() {
        let lines = ["Wyślę raport Annie w piątek.", "Wyślę raport Tomkowi w poniedziałek."]
        let kept = meeting(lines).check([
            proposal(lines[0], title: "Wysłać raport", to: ["Anna"], datePhrase: "w piątek"),
            proposal(lines[1], title: "Wysłać raport", to: ["Tomek"], datePhrase: "w poniedziałek"),
        ]).kept
        #expect(ActionMerger.merge(kept).map { $0.proposal.to.map(\.name) } == [["Anna"], ["Tomek"]])
    }

    // MARK: Names and addresses

    struct Named: Sendable, CustomTestStringConvertible {
        var line: String
        var name: String
        var guest: String
        var testDescription: String { "\(line) \(name)/\(guest)" }

        init(_ line: String, _ name: String, _ guest: String = "") {
            self.line = line
            self.name = name
            self.guest = guest
        }
    }

    private func recipient(_ named: Named) -> ActionPerson? {
        let guests =
            named.guest.isEmpty ? [] : [ActionGuard.Guest(name: named.guest, address: "guest@firma.example")]
        // One short line is no evidence of the meeting's language, so an English one gets a second.
        let isEnglish = named.line.hasPrefix("I") || named.line.hasPrefix("Maybe")
        let filler = isEnglish ? ["We will talk about the plan and the budget for the next quarter later."] : []
        let checker = meeting([named.line] + filler, guests: guests)
        return checker.check([
            proposal(named.line, title: "Raport", to: [named.name], emails: guests.map(\.address))
        ]).kept.first?.proposal.to.first
    }

    /// Finding 6: another first name gets no address, whichever way the model writes it.
    @Test(arguments: [
        Named("I'll send it to Paula tomorrow.", "Paula", "Paul Smith"),
        Named("I'll send it to Erica tomorrow.", "Erica", "Eric Smith"),
        Named("I'll send it to Anne tomorrow.", "Anne", "Ann Smith"),
        Named("I'll send it to Simone.", "Simone", "Simon Smith"),
        Named("Wyślę to Karoli jutro.", "Karola", "Karol Nowak"),
        Named("Wyślę to Danieli.", "Daniela", "Daniel Nowak"),
        Named("I'll send the notes to Paula Smith.", "Paula Smith", "Paul Smith"),
        Named("I'll send it to Chris tomorrow.", "Chris", "Christine Smith"),
        Named("I'll send it to Paula tomorrow.", "Paul", "Paul Smith"),
    ])
    func anotherPersonsAddressIsNotGiven(_ named: Named) {
        #expect(recipient(named)?.address == nil)
    }

    @Test(arguments: [
        Named("Wyślę to Karolowi jutro.", "Karol", "Karol Nowak"),
        Named("Wyślę to Marcie.", "Marta", "Marta Nowak"),
        Named("Wyślę raport Annie.", "Anna", "Anna Nowak"),
        Named("I'll send it to Paul tomorrow.", "Paul", "Paul Smith"),
    ])
    func theNamedGuestKeepsTheAddress(_ named: Named) {
        #expect(recipient(named)?.address == "guest@firma.example")
    }

    /// An English name that is an ordinary word too, at the start of a clause or in small letters, is nobody.
    @Test(arguments: [
        Named("Will do, I'll send the report tomorrow.", "Will", "Will Smith"),
        Named("I'll send it, will do.", "Will", "Will Smith"),
        Named("Sure, Will do.", "Will", "Will Smith"),
        Named("Will you send it?", "Will", "Will Smith"),
        Named("I will send the report tomorrow.", "Will", "Will Smith"),
        Named("Mark my words, I'll send the report.", "Mark", "Mark Jones"),
        Named("I'll mark it as done and send the file.", "Mark", "Mark Jones"),
        Named("I'll send the bill to Anna.", "Bill", "Bill Ford"),
        Named("Grace period ends Friday, I'll send the report.", "Grace", "Grace Lee"),
        Named("Hope this helps, I'll send the report.", "Hope", "Hope King"),
        Named("I hope this helps, I'll send it.", "Hope", "Hope King"),
        Named("May I send the report?", "May", "May Chen"),
        Named("I'll send the report. Will do.", "Will"),
    ])
    func anOrdinaryWordNamesNobody(_ named: Named) {
        #expect(recipient(named) == nil)
    }

    @Test(arguments: [
        Named("Will, can you send it?", "Will", "Will Smith"),
        Named("I'll email Mark about the contract.", "Mark", "Mark Jones"),
        Named("I'll tell Grace.", "Grace", "Grace Lee"),
        Named("Tell Grace I'll send it.", "Grace", "Grace Lee"),
        Named("I'll send it, thanks, Will.", "Will", "Will Smith"),
        Named("I'll send the bill to Bill.", "Bill", "Bill Ford"),
        Named("Will Smith gets the report from me.", "Will", "Will Smith"),
        Named("Will Smith gets the report from me.", "Will Smith", "Will Smith"),
        Named("I'll send it to Mr. Bill.", "Bill", "Bill Ford"),
        Named("Wyślę to Markowi jutro.", "Mark", "Mark Jones"),
        Named("Wyślę to do Grace jutro.", "Grace", "Grace Lee"),
    ])
    func aNameWrittenAsOneIsKept(_ named: Named) {
        #expect(recipient(named)?.name == named.name)
        #expect(recipient(named)?.address == "guest@firma.example")
    }

    /// The English rule also where the guests' names are collected (a mutation that survived): "Paula Smith" is not
    /// Paul Smith.
    @Test func anotherCaseOfAGuestsNameIsAnotherPersonInEnglish() {
        #expect(
            recipient(Named("I'll send it to Paula Smith tomorrow, and Paul can wait.", "Paul Smith", "Paul Smith"))?
                .address == nil)
        #expect(
            recipient(Named("I'll send it to Paul Smith tomorrow.", "Paul Smith", "Paul Smith"))?.address
                == "guest@firma.example")
    }

    /// A role or a team is written in small letters and still was said.
    @Test(arguments: [
        Named("Wyślę to działowi obsługi.", "dział obsługi"),
        Named("Wyślę to klientowi.", "klient"),
        Named("I'll send it to the support team later today.", "support team"),
        // One of the words that are also names, inside a role said as one.
        Named("I'll send it to the art director later today.", "art director"),
    ])
    func aRoleThatWasSaidIsKept(_ named: Named) {
        #expect(recipient(named)?.name == named.name)
    }

    /// A short word that only begins like a name names nobody.
    @Test(arguments: [
        Named("Wyślę raport jutro, ale jak będzie gotowy.", "Jan"),
        Named("Wyślę raport jutro, ale jak będzie gotowy.", "Ala"),
        Named("Ale jak będzie gotowy, wyślę raport.", "Ala"),
        Named("I'll send it, maybe Monday.", "Max"),
        Named("Maybe I'll send it Monday.", "Max"),
        Named("Wyślę raport piątego marca.", "Marcin"),
    ])
    func aNameNobodySaidIsNotKept(_ named: Named) {
        #expect(recipient(named) == nil)
    }

    /// Finding 10: a spoken address without its ending is masked and removed like the others.
    @Test(arguments: [
        "anna małpa gmail", "anna małpa outlook", "anna małpa wp", "anna małpa onet",
        "anna małpa o2", "anna małpa icloud", "anna małpa gmail kropka com", "anna małpa wp pl",
        "anna małpa interia", "anna małpa yahoo", "anna małpa hotmail", "anna małpa proton", "anna małpa tlen",
        "anna małpa interia pl",
    ])
    func aSpokenAddressWithoutADotIsRemoved(_ address: String) {
        let line = "Wyślę raport na \(address) jutro."
        let kept = meeting([line]).check([
            ActionGuard.Proposal(
                kind: .mail, quote: line, speaker: "Natalia", title: "Raport na \(address)", description: address)
        ]).kept.first?.proposal
        #expect(kept?.quote == "Wyślę raport na anna@… jutro")
        #expect(kept?.title == "Raport na")
        #expect(kept?.description == "")
    }

    /// "Anna at gmail" without an ending stays, a known limit: "at" is mostly a preposition.
    @Test(arguments: [
        "Look at Gmail tomorrow.", "Wyślę raport na anna at gmail jutro.", "Jestem na wp.pl od rana.",
        "Sprawdzę to w Outlooku.", "Look at Yahoo tomorrow.", "Mam konto na Interii.", "Brakuje nam tlenu.",
        "Send it through Proton at noon.", "Kupię tlen do spawania.",
    ])
    func aProviderAloneIsNoAddress(_ line: String) {
        #expect(ActionContacts.scrubbed(line).addresses == 0)
    }
}
