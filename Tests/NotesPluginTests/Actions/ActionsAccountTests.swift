import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// Which account a mail card shows (LIN-59). A card that only opens a draft never offers to send.
@MainActor
@Suite("Notes: the account of a mail card", .timeLimit(.minutes(1)))
struct ActionsAccountTests {
    private let google = ActionAccount(
        id: "g", connectorID: ConnectorID(rawValue: "google.mail"), appName: "Google", address: "ada@example.com")

    @Test("with an account connected, a Google card sends from it and a draft card of this Mac still only opens")
    func sideBySide() async throws {
        let rig = ActionsRig(connectors: ConnectedMail(account: google))
        var sent = ActionCards.mail("google")
        sent.connectorID = google.connectorID
        rig.source.put([ActionCards.mail("draft"), sent], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value

        let cards = rig.model.content
        let draft = try #require(cards.items.first { $0.key == ActionCards.key("draft") })
        let account = try #require(cards.items.first { $0.key == ActionCards.key("google") })
        #expect(cards.presentation(of: draft).buttons.map(\.id) == [.openAsDraft, .dismiss])
        // A mail account is connected by now, so the card says nothing about having none.
        #expect(cards.presentation(of: draft).viaText == nil)
        #expect(cards.presentation(of: account).buttons.map(\.id) == [.approve, .openAsDraft, .dismiss])
        #expect(cards.presentation(of: account).buttons.first?.title == ActionStrings.buttonSend)

        rig.model.cardHandlers(draft.key).openAsDraft()
        await waitUntil { rig.model.isIdle }
        #expect(rig.source.calls.last == .openAsDraft(draft.key, revision: "1", account: nil))
        task.cancel()
    }
}

/// An app with one mail account connected.
struct ConnectedMail: ActionConnectors {
    let account: ActionAccount
    private let none = NoConnectors()

    func preferredMailAccount() async -> ActionAccount? { account }
    func targets() async -> [ActionTarget] { [] }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        await none.execute(draft, context: context)
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        await none.status(of: connector)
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
