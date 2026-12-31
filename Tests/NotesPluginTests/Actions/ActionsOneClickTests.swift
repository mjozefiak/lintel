import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The one click of a card whose only question is a proposal that stands in one field (LIN-124).
@MainActor
@Suite("Notes: one click for a card with one proposal", .timeLimit(.minutes(1)))
struct ActionsOneClickTests {
    private let event = ActionCards.key("event")
    private let mail = ActionCards.key("mail")
    private let when = ActionFieldID(rawValue: "when")
    private let to = ActionFieldID(rawValue: "to")

    private func asking(_ item: ActionItem, _ questions: [ActionQuestion]) -> ActionItem {
        var item = item
        item.questions = questions
        item.state = .needsYou
        return item
    }

    private var timedEvent: ActionItem {
        asking(ActionCards.event(), [ActionQuestion(kind: .unconfirmedDate, field: when)])
    }

    private var dayTask: ActionItem {
        var item = ActionCards.issue()
        item.fields.append(
            ActionField(
                id: ActionFieldID(rawValue: "due"), label: .verbatim("Due"), type: .date,
                value: .date(.day(year: 2027, month: 1, day: 8))))
        return asking(item, [ActionQuestion(kind: .unconfirmedDate, field: ActionFieldID(rawValue: "due"))])
    }

    private var personMail: ActionItem {
        asking(ActionCards.mail(), [ActionQuestion(kind: .unconfirmedPerson, field: to, names: ["Ada"])])
    }

    private func presentation(
        _ item: ActionItem, _ change: (inout ActionCardContext) -> Void = { _ in }
    ) -> ActionCardPresentation {
        var context = ActionCardContext(appName: "Jira", account: nil)
        change(&context)
        return ActionCardPresentation(item, context)
    }

    private func primary(_ presentation: ActionCardPresentation) throws -> ActionButton {
        try #require(presentation.buttons.first { $0.isPrimary })
    }

    @Test("the main button says what it confirms and what it then does")
    func titles() throws {
        let time = presentation(timedEvent)
        #expect(try primary(time).confirms == when)
        #expect(
            try primary(time).title == ActionStrings.buttonConfirm(timedEvent.fields[1].value, then: time.approveTitle))
        #expect(time.keysLine?.contains(try primary(time).title) == true)

        let day = presentation(dayTask)
        #expect(try primary(day).title.hasPrefix("Confirm Day & "))
        #expect(try primary(time).title.hasPrefix("Confirm Time & "))

        // No mail account: the draft is the card's way out, and it names what it confirms too.
        let person = presentation(personMail)
        #expect(try primary(person).id == .openAsDraft)
        #expect(try primary(person).title == "Confirm Person & \(ActionStrings.buttonOpenAsDraft)")
    }

    @Test("the mail that can also be sent keeps its plain draft button")
    func secondaryDraft() throws {
        let account = ActionAccount(
            id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "me@example.com")
        let card = presentation(personMail) { $0.account = account }
        #expect(try primary(card).id == .approve && primary(card).confirms == to)
        let draft = try #require(card.buttons.first { $0.id == .openAsDraft })
        #expect(draft.confirms == nil && draft.title == ActionStrings.buttonOpenAsDraft)
    }

    /// Everything that leaves the card with its plain button.
    nonisolated enum Plain: CaseIterable {
        case twoQuestions, withdrawn, condition, file, noDay, dayOnEvent, noAddress, twoPeople, leftOutPerson
        case unnamedPerson, outdatedName, requiredEmpty, invalidField, disconnected, accessDenied, notAsking
    }

    @Test("a card that asks more, or has no proposal, has no one click", arguments: Plain.allCases)
    func noShortcut(_ plain: Plain) throws {
        var item = timedEvent
        var change: (inout ActionCardContext) -> Void = { _ in }
        switch plain {
        case .twoQuestions: item.questions.append(ActionQuestion(kind: .missingFile))
        case .withdrawn: item.questions = [ActionQuestion(kind: .withdrawnPromise)]
        case .condition: item.questions = [ActionQuestion(kind: .unconfirmedCondition)]
        case .file: item.questions = [ActionQuestion(kind: .missingFile)]
        case .noDay: item.fields[1].value = .empty
        case .dayOnEvent: item.fields[1].value = .date(.day(year: 2027, month: 1, day: 8))
        case .noAddress, .twoPeople, .leftOutPerson, .unnamedPerson:
            item = personMail
            let ada = ActionPerson(name: "Ada", address: "ada@example.com")
            if plain == .noAddress { item.fields[0].value = .people([ActionPerson(name: "Ada")]) }
            if plain == .twoPeople {
                item.fields[0].value = .people([ada, ActionPerson(name: "Bo", address: "b@x.pl")])
            }
            if plain == .leftOutPerson { item.questions[0].leftOut = ["Bo"] }
            if plain == .unnamedPerson { item.questions[0].names = [] }
        case .outdatedName: item.questions = [ActionQuestion(kind: .outdatedName, field: when, names: ["Ada"])]
        case .requiredEmpty: item.fields[0] = requiredTitle("")
        case .invalidField: change = { [when] in $0.invalidFields = [when] }
        case .disconnected: change = { $0.isDisconnected = true }
        case .accessDenied: change = { $0.accessDenied = true }
        case .notAsking: item.state = .ready
        }
        let card = presentation(item, change)
        #expect(card.oneClickField == nil)
        #expect(card.buttons.allSatisfy { $0.confirms == nil })
    }

    private func requiredTitle(_ text: String) -> ActionField {
        ActionField(
            id: ActionFieldID(rawValue: "title"), label: .verbatim("Title"), type: .text, value: .text(text),
            isRequired: true)
    }

    private func open(
        _ item: ActionItem, connectors: any ActionConnectors = EveryAppConnected()
    ) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig(connectors: connectors)
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func click(_ rig: ActionsRig, _ handlers: ActionCardHandlers, _ field: ActionFieldID) async {
        handlers.confirmAndRun(field, false)
        await waitUntil { rig.model.isIdle }
    }

    @Test("one click sends the field and the revision that were shown, and a second one is not taken")
    func oneClick() async throws {
        let (rig, task) = await open(timedEvent)
        let handlers = rig.model.cardHandlers(event)
        handlers.confirmAndRun(when, false)
        handlers.confirmAndRun(when, false)
        await waitUntil { rig.model.isIdle }
        #expect(rig.source.calls == [.confirmAndApprove(event, when, revision: "1", account: nil)])
        #expect(rig.model.items.first?.state != .needsYou)
        task.cancel()
    }

    @Test("a card changed since it was shown keeps its question and shows the change")
    func changedMeanwhile() async throws {
        let (rig, task) = await open(timedEvent)
        let handlers = rig.model.cardHandlers(event)
        rig.source.changeElsewhere(event) { $0.fields[0].value = .text("Another title") }
        await waitUntil { rig.model.items.first?.revision == "2" }
        await click(rig, handlers, when)
        #expect(rig.source.calls == [.confirmAndApprove(event, when, revision: "1", account: nil)])
        let shown = try #require(rig.model.items.first)
        #expect(shown.state == .needsYou && shown.questions == timedEvent.questions)
        #expect(shown.fields[0].value == .text("Another title"))
        task.cancel()
    }

    @Test("Command-Return is the same click as the button")
    func commandReturn() async throws {
        let (rig, task) = await open(timedEvent)
        if rig.model.openKey != event { rig.model.toggle(event) }
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls == [.confirmAndApprove(event, when, revision: "1", account: nil)])
        task.cancel()
    }

    @Test("with the card's app not connected there is no one click and Command-Return sends nothing")
    func commandReturnDisconnected() async throws {
        let (rig, task) = await open(timedEvent, connectors: NoConnectors())
        if rig.model.openKey != event { rig.model.toggle(event) }
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }

    @Test("Command-Return on a draft-only card confirms and opens the draft")
    func commandReturnDraft() async throws {
        let (rig, task) = await open(personMail)
        if rig.model.openKey != mail { rig.model.toggle(mail) }
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls == [.confirmAndDraft(mail, to, revision: "1", account: nil)])
        task.cancel()
    }
}

/// Nothing but the answer that every app is connected.
private struct EveryAppConnected: ActionConnectors {
    private let none = NoConnectors()

    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        ConnectionStatusSummary(state: .connected, appName: "Calendar")
    }
    func preferredMailAccount() async -> ActionAccount? { nil }
    func targets() async -> [ActionTarget] { [] }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        await none.execute(draft, context: context)
    }
    func changes() -> AsyncStream<Void> { none.changes() }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution { await none.openDraft(draft) }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        await none.sendToAutomation(draft, context: context, automation: automation)
    }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        await none.prepareSuggestion(proposal)
    }
}
