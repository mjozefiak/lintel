import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// An approved action that waits: the countdown with Undo, the line at the bottom of the window, and which card opens
/// next (LIN-59).
@MainActor
@Suite("Notes: an approved action that waits", .timeLimit(.minutes(1)))
struct ActionsHoldTests {
    private let mail = ActionCards.key("mail")
    private let event = ActionCards.key("event")

    /// The event open on the Actions tab, approved: it waits six seconds.
    private func approved() async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event(), ActionCards.mail()], for: ActionCards.note)
        rig.source.holdDeadline = rig.clock.date()().addingTimeInterval(6)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        await rig.model.approveOpenCard()?.value
        return (rig, task)
    }

    private func tick(_ rig: ActionsRig, _ duration: Duration) async {
        await rig.clock.waitForSleepers(1, dueWithin: .seconds(1))
        rig.clock.advance(by: duration)
    }

    @Test("approving counts down with Undo and opens the next waiting card")
    func countdown() async {
        let (rig, task) = await approved()
        #expect(rig.model.content.openKey == mail)
        #expect(rig.model.toastContent?.canUndo == true)
        #expect(rig.model.toastContent?.text.contains("6") == true)

        await tick(rig, .seconds(1))
        await waitUntil { rig.model.toastContent?.text.contains("5") == true }
        #expect(rig.model.content.contexts[event]?.now == rig.clock.date()())
        task.cancel()
    }

    @Test("Undo in the last second reaches the source, and the card is open again")
    func lastSecond() async {
        let (rig, task) = await approved()
        await tick(rig, .seconds(5))
        await waitUntil { rig.model.toastContent?.text.contains("1") == true }

        await rig.model.toastUndo()?.value
        #expect(rig.source.calls.last == .undo(event))
        #expect(rig.model.toastContent == nil)
        // A read already under way takes the one asked for after Undo, so the state may follow a moment later.
        await waitUntil { rig.model.items.first { $0.key == event }?.state == .ready }
        #expect(rig.model.content.openKey == event)
        task.cancel()
    }

    @Test("the toast outlives another card, the tab and the note, then says what was done and goes")
    func toastStays() async {
        let (rig, task) = await approved()
        rig.model.toggle(mail)
        rig.model.selectTab(false)
        task.cancel()
        rig.source.put([ActionCards.mail("b", note: ActionCards.other)], for: ActionCards.other)
        let other = await rig.follow(ActionCards.other)
        #expect(rig.model.toastContent?.canUndo == true)

        rig.source.changeElsewhere(event) {
            $0.state = .done(
                ActionReceiptSummary(line: "Added", completedAt: Date(timeIntervalSinceReferenceDate: 6)))
        }
        await tick(rig, .seconds(7))
        await waitUntil { rig.model.toastContent?.canUndo == false }
        #expect(rig.model.toastContent?.text == ActionStrings.toastAddedToCalendar)

        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(6))
        await waitUntil { rig.model.toastContent == nil }
        other.cancel()
    }

    @Test("a dismissed action can be brought back from the toast")
    func dismissAndRestore() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event(), ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value

        await rig.model.dismissOpenCard()?.value
        #expect(rig.source.calls == [.dismiss(event)])
        #expect(rig.model.content.openKey == mail)
        #expect(rig.model.toastContent?.text == ActionStrings.toastDismissed)

        await rig.model.toastUndo()?.value
        #expect(rig.source.calls.last == .restore(event))
        #expect(rig.model.content.openKey == event)
        #expect(rig.model.toastContent == nil)
        task.cancel()
    }

    @Test("an approval that throws says that nothing changed, without the error")
    func nothingChanged() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event()], for: ActionCards.note)
        rig.source.approveFails = true
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value

        await rig.model.approveOpenCard()?.value
        #expect(rig.model.toastContent?.text == ActionStrings.nothingChanged)
        #expect(rig.model.toastContent?.canUndo == false)
        #expect(rig.model.content.openKey == event)
        task.cancel()
    }

    @Test("Command-Return and Command-Delete do nothing while the Actions tab is not chosen")
    func keysOutsideTheTab() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        rig.model.toggle(event)

        await rig.model.approveOpenCard()?.value
        await rig.model.dismissOpenCard()?.value
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }
}
