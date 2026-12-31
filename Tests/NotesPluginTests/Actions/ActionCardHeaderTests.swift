import AppKit
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

@MainActor
struct ActionCardHeaderTests {
    private func height(width: CGFloat, _ size: TextSize, _ item: ActionItem, _ context: ActionCardContext) -> CGFloat {
        NSHostingView(
            rootView: ActionCardHeader(presentation: ActionCardPresentation(item, context))
                .lintelTextSize(size)
                .frame(width: width)
        ).fittingSize.height
    }

    /// 256 pt is what the card has at Extra Large in a window 880 pt wide.
    @Test("a narrow card keeps its title readable: the state goes under it")
    func theTitleIsNotSqueezed() {
        let states: [(ActionItem, ActionCardContext)] = [
            (ActionsFixtures.mail(state: .running), ActionsFixtures.mailContext()),
            (ActionsFixtures.failed(ActionsFixtures.jira(), .unsupportedField("x")), ActionsFixtures.jiraContext()),
        ]
        for (item, context) in states {
            // The title and the line under it in at most three lines each, and the state in at most two.
            #expect(height(width: 256, .extraLarge, item, context) < 8 * 22 * TextSize.extraLarge.scale / 1.3)
        }
    }

    @Test("a Linear card wears the ticket, as every task of a tracker does")
    func aLinearCardWearsTheTicket() {
        let presentation = ActionCardPresentation(ActionsFixtures.linear(), ActionsFixtures.context("Linear"))
        #expect(presentation.symbol == "ticket")
    }

    @Test("a card with room keeps the state beside the title")
    func theStateStaysBeside() {
        let item = ActionsFixtures.mail(state: .running)
        let context = ActionsFixtures.mailContext()
        #expect(height(width: 560, .medium, item, context) == ActionIcon.headerSize)
        #expect(height(width: 200, .medium, item, context) > ActionIcon.headerSize)
    }
}
