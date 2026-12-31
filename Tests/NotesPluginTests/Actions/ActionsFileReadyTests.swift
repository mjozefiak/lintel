import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// A mail that is ready although a file is still to be added (question 88): every place that can approve it shows that,
/// and the only way out is the draft.
@MainActor
@Suite("Notes: a ready mail with a file", .timeLimit(.minutes(1)))
struct ActionsFileReadyTests {
    private let mail = ActionCards.key("mail")

    private var readyWithFile: ActionItem {
        var item = ActionCards.mail()
        item.questions = [ActionQuestion(kind: .missingFile, names: ["list.pdf"])]
        item.state = .ready
        return item
    }

    private var account: ActionAccount {
        ActionAccount(
            id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "me@example.com")
    }

    private func presentation(_ item: ActionItem) -> ActionCardPresentation {
        var context = ActionCardContext(appName: "Google", account: account)
        context.missingFile = "list.pdf"
        context.automations = [ActionAutomation(id: "hook", name: "Hook")]
        return ActionCardPresentation(item, context)
    }

    @Test("it reads ready, offers the draft alone and says the file in the button and in the note")
    func card() throws {
        let card = presentation(readyWithFile)
        #expect(card.status.text == ActionStrings.statusReady)
        #expect(card.buttons.map(\.id) == [.openAsDraft, .dismiss])
        #expect(card.buttons.first?.title == ActionStrings.buttonDraftAddFile)
        #expect(card.buttons.first?.isPrimary == true)
        #expect(card.webhooks.isEmpty && card.keysLine == nil)
        #expect(card.notices.contains { $0.id == "file" })
    }

    @Test("a card that still asks about its file keeps the plain draft button")
    func asking() {
        var item = readyWithFile
        item.state = .needsYou
        let card = presentation(item)
        #expect(card.status.text == ActionStrings.statusNeedsYou)
        #expect(card.buttons.first?.title == ActionStrings.buttonOpenAsDraft)
    }

    private func open() async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([readyWithFile], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    /// The tab's button, the inbox's and Command-Return: the three places that can open such a mail.
    enum Place: CaseIterable { case tab, inbox, commandReturn }

    @Test("every place that opens it answers the file first and then opens the draft", arguments: Place.allCases)
    func everyPlace(_ place: Place) async throws {
        let (rig, task) = await open()
        switch place {
        case .tab:
            rig.model.cardHandlers(mail).openAsDraft()
        case .inbox:
            rig.model.inboxCardHandlers(mail) { _, _ in }.openAsDraft()
        case .commandReturn:
            if rig.model.openKey != mail { rig.model.toggle(mail) }
            await rig.model.approveOpenCard()?.value
        }
        await waitUntil { rig.model.isIdle }
        #expect(rig.source.calls.first == .confirmNeededFile(mail))
        #expect(
            rig.source.calls.allSatisfy {
                switch $0 {
                case .confirmNeededFile, .openAsDraft: true
                default: false
                }
            })
        #expect(rig.source.calls.count == 2)
        task.cancel()
    }
}
