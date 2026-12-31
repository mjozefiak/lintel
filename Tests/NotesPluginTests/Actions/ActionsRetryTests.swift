import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// "Try Again" repeats exactly what failed (LIN-59): a draft that did not open never becomes a send.
@MainActor
@Suite("Notes: trying a failed card again", .hangGuard(after: .seconds(60)), .timeLimit(.minutes(5)))
struct ActionsRetryTests {
    private let key = ActionCards.key("mail")
    private let google = ActionAccount(
        id: "g", connectorID: ConnectorID(rawValue: "google.mail"), appName: "Google", address: "ada@example.com")

    private func mail(state: ActionState = .ready) -> ActionItem {
        var item = ActionCards.mail()
        item.connectorID = google.connectorID
        item.state = state
        return item
    }

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig(connectors: ConnectedMail(account: google))
        rig.source.put([item], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != item.key { rig.model.toggle(item.key) }
        return (rig, following)
    }

    private func approvals(_ rig: ActionsRig) -> Int {
        rig.source.calls.count { if case .approve = $0 { true } else { false } }
    }

    private func drafts(_ rig: ActionsRig) -> Int {
        rig.source.calls.count { if case .openAsDraft = $0 { true } else { false } }
    }

    @Test("after a draft that did not open, also before the next read, it opens a draft and approves nothing")
    func draftAgain() async {
        let (rig, following) = await shown(mail())
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.readGate = gate
        rig.source.draftAnswer = .failed(.serverError)
        let click = rig.model.openAsDraft(key, revision: "1", accountID: google.id)
        await gate.held.wait(atLeast: 1)
        await waitUntil { rig.model.isIdle && rig.model.content.contexts[key]?.draftFailure != nil }

        rig.source.draftAnswer = nil
        let again = rig.model.approveOpenCard()
        gate.release()
        await click?.value
        await again?.value
        #expect(again != nil)
        #expect(drafts(rig) == 2)
        #expect(approvals(rig) == 0)
        following.cancel()
    }

    @Test("after an approval that failed it approves")
    func approveAgain() async {
        let (rig, following) = await shown(mail())
        rig.source.approveAnswer = .failed(.serverError)
        await rig.model.approveOpenCard()?.value
        rig.source.approveAnswer = nil
        rig.source.put([mail(state: .failed(.serverError))], for: ActionCards.note)
        await rig.model.reload()
        await rig.model.tryAgain(key)?.value
        #expect(approvals(rig) == 2)
        #expect(drafts(rig) == 0)
        following.cancel()
    }

    @Test("after a restart a failed mail names both ways, and each does what it says")
    func afterRestart() async throws {
        for state in [ActionState.failed(.serverError), .unknownOutcome] {
            for send in [true, false] {
                let (rig, following) = await shown(mail(state: state))
                let card = rig.model.content.presentation(of: try #require(rig.model.items.first))
                #expect(card.buttons.map(\.id) == [.approve, .openAsDraft, .dismiss], "\(state)")
                #expect(card.buttons.first?.title == ActionStrings.buttonSend)
                #expect(card.buttons.filter { !$0.isEnabled }.isEmpty)
                let warning = ActionStrings.errorUnconfirmed(ActionAppName(name: card.context.appName).object)
                let warned = card.notices.contains { $0.title == warning }
                #expect(warned == (state == .unknownOutcome))
                #expect(rig.source.calls.isEmpty)

                let handlers = rig.model.cardHandlers(key)
                if send { handlers.approve() } else { handlers.openAsDraft() }
                await waitUntil { rig.model.isIdle }
                #expect(approvals(rig) == (send ? 1 : 0), "\(state)")
                #expect(drafts(rig) == (send ? 0 : 1), "\(state)")
                following.cancel()
            }
        }
    }

    @Test("a mail that may be out offers no way to send until the Sent folder was checked, then an ordinary approval")
    func sentCheck() async throws {
        for state in [ActionState.unknownOutcome, .needsYou, .ready, .failed(.unknownOutcome), .failed(.offline)] {
            var item = mail(state: state)
            item.unconfirmedEarlierTry = true
            item.questions = [ActionQuestion(kind: .unconfirmedSend)]
            let (rig, following) = await shown(item)
            let card = rig.model.content.presentation(of: try #require(rig.model.items.first))
            #expect(card.buttons.map(\.id).filter { $0 != .openApp } == [.confirmNotSent, .dismiss], "\(state)")
            #expect(card.buttons.allSatisfy { !$0.isPrimary || $0.id == .openApp }, "\(state)")
            #expect(card.webhooks.isEmpty)
            #expect(card.notices.first { $0.id == "sent" }?.title == ActionStrings.sentCheckTitle(card.context.appName))
            #expect(card.notices.allSatisfy { $0.id != "earlier" })
            let warning = ActionStrings.errorUnconfirmed(ActionAppName(name: card.context.appName).object)
            #expect(card.notices.allSatisfy { $0.title != warning }, "\(state)")

            // Command-Return presses nothing, and a retry from anywhere else sends nothing.
            await rig.model.approveOpenCard()?.value
            await rig.model.tryAgain(key)?.value
            #expect(approvals(rig) == 0 && drafts(rig) == 0)
            #expect(!rig.source.calls.contains(.confirmNotSent(key)))

            rig.model.cardHandlers(key).confirmNotSent()
            await waitUntil { rig.model.isIdle && rig.model.items.first?.questions == [] }
            #expect(rig.source.calls.contains(.confirmNotSent(key)))
            #expect(approvals(rig) == 0 && drafts(rig) == 0, "the answer sends nothing")
            await rig.model.approveOpenCard()?.value
            #expect(approvals(rig) == 1)
            following.cancel()
        }
    }

    @Test("a ticket that may be there can be tried again, and also says it is not there before an ordinary approval")
    func issueCheck() async throws {
        let states: [ActionState] = [
            .unknownOutcome, .ready, .failed(.unknownOutcome), .failed(.offline), .signInExpired,
        ]
        for state in states {
            var item = ActionCards.issue()
            item.state = state
            item.unconfirmedEarlierTry = true
            item.questions = [ActionQuestion(kind: .unconfirmedIssue)]
            let (rig, following) = await shown(item)
            let card = rig.model.content.presentation(of: try #require(rig.model.items.first))
            let way: ActionButton.ID =
                switch state {
                case .ready: .approve
                case .signInExpired: .signIn
                default: .tryAgain
                }
            #expect(card.buttons.map(\.id).filter { $0 != .openApp } == [way, .confirmNotSent, .dismiss], "\(state)")
            #expect(card.buttons.first { $0.id == .confirmNotSent }?.isPrimary == false)
            #expect(card.buttons.first { $0.id == .confirmNotSent }?.title == ActionStrings.buttonIssueNotThere)
            let warning = ActionStrings.errorUnconfirmed(ActionAppName(name: card.context.appName).object)
            let notices = card.notices.filter { $0.title == warning }
            #expect(notices.map(\.text) == [ActionStrings.issueCheckText], "\(state)")

            rig.model.cardHandlers(item.key).confirmNotSent()
            await waitUntil { rig.model.isIdle && rig.model.items.first?.questions == [] }
            #expect(rig.source.calls.contains(.confirmNotSent(item.key)))
            #expect(approvals(rig) == 0, "the answer sends nothing")
            await rig.model.approveOpenCard()?.value
            #expect(approvals(rig) == 1)
            following.cancel()
        }
    }

    @Test("a ticket that counts down, runs, is made or was dismissed offers nothing to say")
    func issueCheckWithNothingOffered() {
        for state in [
            ActionState.holding(until: .distantFuture), .running,
            .done(ActionReceiptSummary(line: "Made", completedAt: .distantPast)), .dismissed,
        ] {
            var item = ActionCards.issue()
            item.state = state
            item.questions = [ActionQuestion(kind: .unconfirmedIssue)]
            let card = ActionCardPresentation(item, ActionCardContext(appName: "Jira"))
            #expect(card.buttons.allSatisfy { $0.id != .confirmNotSent }, "\(state)")
        }
    }

    @Test("an app macOS refused offers no way to send a mail that may be out")
    func sentCheckBeforeDenied() {
        var item = ActionCards.mail()
        item.state = .unknownOutcome
        item.questions = [ActionQuestion(kind: .unconfirmedSend)]
        var context = ActionCardContext(appName: "Mail")
        context.accessDenied = true
        context.account = google
        let card = ActionCardPresentation(item, context)
        #expect(card.buttons.map(\.id).filter { $0 != .openApp } == [.confirmNotSent, .dismiss])
    }

    @Test("Google's mail is named as Gmail where the Sent folder is")
    func sentFolderOfGmail() {
        var item = ActionCards.mail()
        item.connectorID = ConnectorID(rawValue: "google")
        item.state = .unknownOutcome
        item.questions = [ActionQuestion(kind: .unconfirmedSend)]
        let card = ActionCardPresentation(item, ActionCardContext(appName: "Google"))
        #expect(card.notices.first { $0.id == "sent" }?.title == ActionStrings.sentCheckTitle("Gmail"))
    }

    @Test("without an account only the draft is offered, and an earlier try that may have gone through is warned of")
    func draftOnly() {
        var draft = ActionCards.mail()
        draft.state = .failed(.serverError)
        draft.unconfirmedEarlierTry = true
        let card = ActionCardPresentation(draft, ActionCardContext(appName: "Mail"))
        #expect(card.buttons.map(\.id) == [.openAsDraft, .dismiss])
        #expect(card.buttons.first?.isPrimary == true)
        #expect(card.notices.contains { $0.id == "earlier" })
    }

    @Test("a card with a try that may have gone through warns once, wherever it offers to send, and only then")
    func earlierTry() {
        let states: [ActionState] = [
            .ready, .needsYou, .failed(.serverError), .failed(.offline), .failed(.rejected), .failed(.unknownOutcome),
            .unknownOutcome,
        ]
        for state in states {
            for tried in [true, false] {
                var item = ActionCards.mail()
                item.state = state
                item.unconfirmedEarlierTry = tried
                var context = ActionCardContext(appName: "Gmail")
                context.account = google
                let card = ActionCardPresentation(item, context)
                let warning = ActionStrings.errorUnconfirmed(ActionAppName(name: "Gmail").object)
                #expect(card.buttons.contains { [.approve, .openAsDraft, .tryAgain].contains($0.id) })
                // An outcome nobody knows says so itself, tried before or not.
                let unknown = state == .unknownOutcome || state == .failed(.unknownOutcome)
                #expect(card.notices.count { $0.title == warning } == (tried || unknown ? 1 : 0), "\(state) \(tried)")
            }
        }
    }

    @Test("a card with one way out repeats that one")
    func oneWay() {
        var draft = ActionCards.mail()
        draft.state = .failed(.serverError)
        var event = ActionCards.event()
        event.state = .failed(.serverError)
        #expect(ActionCardPresentation(draft, ActionCardContext(appName: "Mail")).retried == .draft)
        #expect(ActionCardPresentation(event, ActionCardContext(appName: "Calendar")).retried == .approve)
    }
}
