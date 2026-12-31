import LintelKit
import Testing

@testable import NotesPlugin

/// The tab of a meeting that waits although an assistant is chosen, and its way to Settings.
@MainActor
@Suite("Notes: a meeting whose actions wait", .timeLimit(.minutes(1)))
struct ActionsWaitingTests {
    @Test("the offer is read with the status, and one click asks for this note with the named assistant")
    func oneClickForThisNote() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: false))
        rig.source.offer = .anthropic
        let following = await rig.follow(ActionCards.note)
        #expect(rig.model.content.searchOffer == .anthropic)
        #expect(rig.source.calls.isEmpty)

        rig.source.offer = nil
        await rig.model.findActions(with: .anthropic)?.value
        #expect(rig.source.calls == [.findActions(ActionCards.note, .anthropic)])
        #expect(rig.model.content.searchOffer == nil)
        following.cancel()
    }

    @Test("Open Settings asks for the Actions card of the note's plugin, or opens Settings when no one takes that")
    func openSettingsAtTheCard() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: true))
        let following = await rig.follow(ActionCards.note)
        rig.model.handlers().openSettings()
        #expect(rig.settings.routes == [.showActionsSettings("meetings")])
        #expect(rig.settings.plain == 0)

        rig.settings.takesRoutes = false
        rig.model.handlers().openSettings()
        #expect(rig.settings.plain == 1)
        following.cancel()
    }
}
