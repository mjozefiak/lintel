import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// What a source says about a card besides its questions (LIN-59): a sentence, a refused access, the app's address.
@MainActor
@Suite("Notes: what an app says about an action", .timeLimit(.minutes(1)))
struct ActionsNoticeTests {
    private let event = ActionCards.key("event")

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>, ActionCardPresentation) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task, rig.model.content.presentation(of: item))
    }

    @Test("a refused access is said on the card, and its button opens the calendar pane of System Settings")
    func accessRefused() async {
        var item = ActionCards.event()
        item.state = .notConnected
        item.needsSystemSettings = true
        let (rig, task, card) = await shown(item)
        #expect(card.status.text == ActionStrings.statusNeedsAccess)
        #expect(card.notices.contains { $0.title == ActionStrings.calendarDeniedTitle })
        #expect(card.buttons.first?.id == .openSystemSettings)
        rig.model.cardHandlers(event).openSystemSettings()
        #expect(rig.opened.last?.absoluteString.hasSuffix("Privacy_Calendars") == true)
        task.cancel()
    }

    @Test("Open <App> is offered only with an address, and opens it")
    func openApp() async throws {
        var item = ActionCards.event()
        item.state = .failed(.unknownOutcome)
        let (_, task, without) = await shown(item)
        #expect(!without.buttons.contains { $0.id == .openApp })
        task.cancel()

        let url = try #require(URL(string: "ical://"))
        item.appLink = LintelKit.ActionLink(title: "Open", url: url)
        let (rig, other, with) = await shown(item)
        #expect(with.buttons.contains { $0.id == .openApp })
        rig.model.cardHandlers(event).openApp()
        #expect(rig.opened == [url])
        other.cancel()
    }

    @Test("a card that comes back from its countdown with a sentence is open, so it is read")
    func backWithASentence() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event(), ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        await rig.model.approveOpenCard()?.value
        #expect(rig.model.openKey == ActionCards.key("mail"))

        rig.source.changeElsewhere(event) {
            $0.state = .ready
            $0.notice = "The account changed."
        }
        await waitUntil { rig.model.openKey == event }
        #expect(rig.model.toastContent == nil)
        task.cancel()
    }
}
