import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The main button of a card that still asks is tinted exactly while its press would start nothing.
@MainActor
@Suite("Notes: the main button of a card that asks", .timeLimit(.minutes(1)))
struct ActionsTintedButtonTests {
    private let when = ActionFieldID(rawValue: "when")
    private let to = ActionFieldID(rawValue: "to")

    /// A card of each kind that asks and has no one click.
    nonisolated enum Asking: CaseIterable {
        case mail, event, task, record, message, tool
    }

    private func asking(_ kind: Asking) -> ActionItem {
        var item =
            switch kind {
            case .mail: ActionCards.mail("card")
            case .event: ActionCards.event("card")
            case .task, .record, .message, .tool: ActionCards.issue("card")
            }
        switch kind {
        case .record: (item.kind, item.layout) = (.record, .native(.record))
        case .message: (item.kind, item.layout) = (.message, .native(.message))
        case .tool: (item.kind, item.layout) = (.tool, .native(.tool))
        default: break
        }
        item.questions = [ActionQuestion(kind: .unconfirmedCondition)]
        item.state = .needsYou
        return item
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

    private func open(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != item.key { rig.model.toggle(item.key) }
        return (rig, task)
    }

    private func shown(_ rig: ActionsRig) throws -> ActionCardPresentation {
        rig.model.content.presentation(of: try #require(rig.model.items.first))
    }

    @Test("a click and Command-Return send nothing and the card says what it asks", arguments: Asking.allCases)
    func startsNothing(_ kind: Asking) async throws {
        let item = asking(kind)
        let (rig, task) = await open(item)
        let card = try shown(rig)
        let button = try primary(card)
        #expect(card.isTinted(button) && button.isEnabled)
        #expect(card.waitsFor == ActionStrings.conditionTitle)

        await rig.model.approve(item.key, revision: item.revision, accountID: nil)?.value
        #expect(try shown(rig).context.askedClick?.count == 1)
        await rig.model.openAsDraft(item.key, revision: item.revision, accountID: nil)?.value
        #expect(try shown(rig).context.askedClick?.count == 2)
        await rig.model.approveOpenCard()?.value
        #expect(try shown(rig).context.askedClick?.count == 3)
        #expect(rig.source.calls.isEmpty)
        #expect(rig.model.items.first?.state == .needsYou)
        task.cancel()
    }

    @Test("once the question is answered the button is full and sends")
    func answered() async throws {
        let item = asking(.task)
        let (rig, task) = await open(item)
        rig.source.changeElsewhere(item.key) {
            $0.questions = []
            $0.state = .ready
        }
        await waitUntil { rig.model.items.first?.state == .ready }
        let card = try shown(rig)
        #expect(!card.isTinted(try primary(card)))
        #expect(card.waitsFor == nil)
        await rig.model.approveOpenCard()?.value
        #expect(rig.source.calls == [.approve(item.key, revision: "2", account: nil)])
        task.cancel()
    }

    @Test("a button that names what it confirms is full, and so is the draft that takes the file")
    func clickAnswers() throws {
        var event = ActionCards.event()
        event.questions = [ActionQuestion(kind: .unconfirmedDate, field: when)]
        event.state = .needsYou
        let confirm = presentation(event)
        #expect(try primary(confirm).confirms == when)
        #expect(!confirm.isTinted(try primary(confirm)))

        var mail = ActionCards.mail()
        mail.questions = [ActionQuestion(kind: .missingFile)]
        mail.state = .needsYou
        let file = presentation(mail)
        #expect(try primary(file).id == .openAsDraft)
        #expect(!file.isTinted(try primary(file)))

        // The file and something else: the draft does not answer the rest.
        mail.questions.append(ActionQuestion(kind: .unconfirmedCondition))
        let both = presentation(mail)
        #expect(both.isTinted(try primary(both)))
    }

    @Test("text that waits in a box tints the button: the first press adds it and sends nothing")
    func textWaits() async throws {
        let item = ActionCards.mail()
        let (rig, task) = await open(item)
        #expect(!(try shown(rig)).isTinted(try primary(shown(rig))))
        rig.model.typeEntry("bo@example.com", of: to, on: item.key)
        let card = try shown(rig)
        #expect(card.isTinted(try primary(card)))
        #expect(card.waitsFor == nil)
        #expect(rig.model.approveOpenCard() == nil)
        await waitUntil { rig.model.items.first?.revision == "2" }
        #expect(rig.source.calls.count == 1)
        #expect(
            rig.source.calls.allSatisfy { call in
                if case .edit(item.key, to, _) = call { true } else { false }
            })
        let after = try shown(rig)
        #expect(!after.isTinted(try primary(after)))
        task.cancel()
    }

    @Test("the other buttons of a card that asks stay as they are")
    func others() throws {
        let card = presentation(asking(.task))
        #expect(card.buttons.filter { !$0.isPrimary }.allSatisfy { !card.isTinted($0) })
        let signIn = ActionButton(id: .signIn, title: "Sign in", isPrimary: true)
        #expect(!card.isTinted(signIn))
    }
}
