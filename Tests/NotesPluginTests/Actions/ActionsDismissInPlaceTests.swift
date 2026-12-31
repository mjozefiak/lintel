import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// "Dismiss" on a closed card (LIN-144): the model's side. The clicks on the drawn rows are in
/// `ActionsDismissRowViewTests`.
@MainActor
@Suite(
    "Notes: a closed action card dismissed where it stands", .hangGuard(after: .seconds(60)), .timeLimit(.minutes(5)))
struct ActionsDismissInPlaceTests {
    private let event = ActionCards.key("event")
    private let mail = ActionCards.key("mail")

    private var linear: ActionItem {
        var item = ActionCards.issue()
        item.connectorID = ConnectorID(rawValue: "linear")
        return item
    }

    /// A calendar event, an email and a Linear issue on the Actions tab, every card closed.
    private func closed() async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event(), ActionCards.mail(), linear], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if let open = rig.model.content.openKey { rig.model.toggle(open) }
        return (rig, task)
    }

    private func state(_ key: ActionKey, _ rig: ActionsRig) -> ActionState? {
        rig.model.content.items.first { $0.key == key }?.state
    }

    /// Far past every countdown, second by second: a countdown found late sends nothing, so one jump would prove
    /// nothing.
    private func waitLong(_ rig: ActionsRig) async {
        for _ in 0..<12 { rig.clock.advance(by: .seconds(1)) }
        await rig.model.reload()
    }

    @Test("one click dismisses once, opens no other card and leaves the card's place")
    func oneClick() async {
        let (rig, task) = await closed()
        await rig.model.dismissRow(event)?.value
        await rig.model.reload()
        #expect(rig.source.calls == [.dismiss(event)])
        #expect(rig.model.content.openKey == nil)
        #expect(state(event, rig) == .dismissed)
        #expect(rig.model.content.dismissedInPlace[event]?.state == .ready, "kept as it was")
        #expect(rig.model.content.items.map(\.key) == [event, mail, linear.key])
        #expect(rig.model.toastContent?.text == ActionStrings.toastDismissed)
        #expect(rig.model.toastContent?.canUndo == true)
        task.cancel()
    }

    @Test("two quick clicks in the same place are one dismissal")
    func doubleClick() async {
        let (rig, task) = await closed()
        let first = rig.model.dismissRow(event)
        #expect(rig.model.dismissRow(event) == nil, "a click while the first is under way does nothing")
        await first?.value
        #expect(rig.model.dismissRow(event) == nil, "a click on a card dismissed already does nothing")
        await rig.model.reload()
        #expect(rig.source.calls == [.dismiss(event)])
        #expect(rig.model.content.openKey == nil)
        #expect(rig.model.content.dismissedInPlace[event]?.state == .ready)
        task.cancel()
    }

    @Test("another card that is open stays open")
    func openCardStays() async {
        let (rig, task) = await closed()
        rig.model.toggle(mail)
        await rig.model.dismissRow(event)?.value
        #expect(rig.model.content.openKey == mail)
        task.cancel()
    }

    @Test("Undo, on the row and in the line at the bottom, brings the card back closed", arguments: [false, true])
    func undo(fromToast: Bool) async {
        let (rig, task) = await closed()
        await rig.model.dismissRow(event)?.value
        if fromToast {
            await rig.model.toastUndo()?.value
        } else {
            rig.model.handlers().restoreRow(event)
            await waitUntil { rig.model.content.dismissedInPlace.isEmpty }
        }
        await rig.model.reload()
        #expect(rig.source.calls == [.dismiss(event), .restore(event)])
        #expect(state(event, rig) == .ready)
        #expect(rig.model.content.openKey == nil, "closed, as it was")
        #expect(rig.model.content.dismissedInPlace.isEmpty)
        #expect(rig.model.toastContent == nil)
        task.cancel()
    }

    @Test("Undo on the row gives the card its state before the source is read again")
    func undoBeforeTheRead() async {
        let (rig, task) = await closed()
        await rig.model.dismissRow(event)?.value
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.readGate = gate
        rig.model.handlers().restoreRow(event)
        await waitUntil { rig.model.content.dismissedInPlace.isEmpty }
        #expect(state(event, rig) == .ready, "not the dismissed card in between")
        #expect(rig.model.content.openKey == nil)
        await gate.held.wait(atLeast: 1)
        gate.release()
        await waitUntil { rig.model.items.first { $0.key == event }?.revision == rig.source.item(event)?.revision }
        #expect(state(event, rig) == .ready)
        #expect(rig.model.content.openKey == nil)
        task.cancel()
    }

    @Test("a source that changes afterwards opens no card under the pointer")
    func laterChange() async {
        let (rig, task) = await closed()
        await rig.model.dismissRow(event)?.value
        rig.source.changeElsewhere(mail) { $0.title = "Card mail, renamed" }
        await waitUntil { rig.model.items.first { $0.key == mail }?.title == "Card mail, renamed" }
        #expect(rig.model.content.openKey == nil)
        task.cancel()
    }

    @Test("Dismiss and Undo send nothing to the calendar, mail or Linear, also after every countdown")
    func nothingIsSent() async {
        let (rig, task) = await closed()
        for key in [event, mail, linear.key] { await rig.model.dismissRow(key)?.value }
        await waitLong(rig)
        #expect(rig.source.calls == [.dismiss(event), .dismiss(mail), .dismiss(linear.key)])
        for key in [event, mail, linear.key] { await rig.model.restore(key)?.value }
        await waitLong(rig)
        #expect(
            rig.source.calls == [
                .dismiss(event), .dismiss(mail), .dismiss(linear.key), .restore(event), .restore(mail),
                .restore(linear.key),
            ])
        task.cancel()
    }

    @Test("a dismissal that fails leaves the card as it was and says that nothing changed")
    func failure() async {
        let (rig, task) = await closed()
        rig.source.dismissFails = true
        await rig.model.dismissRow(event)?.value
        #expect(state(event, rig) == .ready)
        #expect(rig.model.content.dismissedInPlace.isEmpty)
        #expect(rig.model.toastContent?.text == ActionStrings.nothingChanged)
        task.cancel()
    }

    @Test("an open card and Command-Delete go on as before: the next card opens and nothing is kept in place")
    func openCard() async {
        let (rig, task) = await closed()
        rig.model.toggle(event)
        await rig.model.dismissOpenCard()?.value
        #expect(rig.model.content.openKey == mail)
        #expect(rig.model.content.dismissedInPlace.isEmpty)
        task.cancel()
    }

    @Test("a card that counts down, runs, is done or was dismissed cannot be dismissed from its row")
    func finished() async {
        let states: [ActionState] = [
            .holding(until: .distantFuture), .running,
            .done(ActionReceiptSummary(line: "Added", completedAt: .distantPast)), .dismissed,
        ]
        for state in states {
            let rig = ActionsRig()
            var item = ActionCards.event()
            item.state = state
            rig.source.put([item], for: ActionCards.note)
            let task = await rig.follow(ActionCards.note)
            #expect(rig.model.dismissRow(event) == nil, "\(state)")
            #expect(rig.source.calls.isEmpty, "\(state)")
            task.cancel()
        }
    }

    @Test("another meeting and back shows the card as any dismissed one")
    func anotherNote() async {
        let (rig, task) = await closed()
        await rig.model.dismissRow(event)?.value
        task.cancel()
        rig.source.put([ActionCards.mail("b", note: ActionCards.other)], for: ActionCards.other)
        let other = await rig.follow(ActionCards.other)
        #expect(rig.model.content.dismissedInPlace.isEmpty)
        other.cancel()
    }
}
