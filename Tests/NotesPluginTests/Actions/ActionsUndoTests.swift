import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// Undo of a finished card (LIN-59): offered only where the source says it can remove, and never for a mail.
@MainActor
@Suite("Notes: undo of a finished action", .timeLimit(.minutes(1)))
struct ActionsUndoTests {
    private let key = ActionCards.key("event")

    private func done(_ item: ActionItem, canUndo: Bool) -> ActionItem {
        var item = item
        item.state = .done(ActionReceiptSummary(line: "Created", completedAt: Date(timeIntervalSinceReferenceDate: 0)))
        item.canUndo = canUndo
        return item
    }

    private func shown(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func card(_ rig: ActionsRig) throws -> ActionCardPresentation {
        rig.model.content.presentation(of: try #require(rig.model.items.first))
    }

    @Test("offered only on a finished card the source can remove, never on a mail")
    func offered() async throws {
        for (item, expected) in [
            (done(ActionCards.event(), canUndo: true), true), (done(ActionCards.event(), canUndo: false), false),
            (done(ActionCards.mail("event"), canUndo: true), false), (ActionCards.event(), false),
        ] {
            let (rig, task) = await shown(item)
            #expect(try card(rig).offersUndo == expected)
            task.cancel()
        }
    }

    @Test("off while it runs, and after it the card waits for approval again, open")
    func undone() async throws {
        let (rig, task) = await shown(done(ActionCards.event(), canUndo: true))
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.undoGate = gate
        let undo = rig.model.undo(key)
        await gate.held.wait(atLeast: 1)
        #expect(try card(rig).context.isUndoing)
        #expect(rig.model.undo(key) == nil)
        gate.release()
        await undo?.value
        await waitUntil { rig.model.items.first?.state == .ready }
        #expect(rig.source.calls == [.undo(key)])
        #expect(rig.model.openKey == key)
        #expect(try card(rig).context.isUndoing == false)
        task.cancel()
    }

    @Test("what changed in the app since is named as that, on the card that stays finished")
    func changedSince() async throws {
        let (rig, task) = await shown(done(ActionCards.event(), canUndo: true))
        rig.source.undoFindsChanges = true
        await rig.model.undo(key)?.value
        await rig.model.reload()
        let context = try card(rig).context
        #expect(context.undoFailure == ActionStrings.undoChanged(app: context.appName))
        #expect(context.undoFailure != ActionStrings.undoFailed)
        #expect(rig.model.toastContent == nil)

        // Another reason at the next try is said as that reason.
        rig.source.undoFindsChanges = false
        rig.source.undoFails = true
        await rig.model.undo(key)?.value
        #expect(try card(rig).context.undoFailure == ActionStrings.undoFailed)
        task.cancel()
    }

    @Test("one that did not work is said on the card, which stays finished, until the next try")
    func notUndone() async throws {
        let (rig, task) = await shown(done(ActionCards.event(), canUndo: true))
        rig.source.undoFails = true
        await rig.model.undo(key)?.value
        await rig.model.reload()
        #expect(try card(rig).context.undoFailure == ActionStrings.undoFailed)
        #expect(try card(rig).offersUndo)
        #expect(rig.model.toastContent == nil)

        rig.source.undoFails = false
        await rig.model.undo(key)?.value
        #expect(try card(rig).context.undoFailure == nil)
        task.cancel()
    }
}
