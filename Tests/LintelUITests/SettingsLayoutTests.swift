import Foundation
import Testing

@testable import LintelUI

@Suite("Settings layout")
struct SettingsLayoutTests {
    @Test func cardsAreTheColumnMinusTheInsets() {
        #expect(SettingsLayout.mainCardWidth == SettingsLayout.mainColumnWidth - 2 * SettingsLayout.cardInset)
    }

    /// The cards are the prototype's 640 pt (`layout.settingsContent`).
    @Test func theCardsMatchThePrototype() {
        #expect(SettingsLayout.mainCardWidth == 640)
    }

    /// The pane title is the type scale's screen title (LIN-144).
    @MainActor @Test func thePaneTitleIsTheScreenTitle() {
        for size in TextSize.allCases {
            #expect(size.paneTitleFont == size.lintelFont(.screenTitle))
        }
        #expect(TextSize.medium.pointSize(.screenTitle) == 25)
        #expect(LintelTextStyle.screenTitle.weight == .semibold)
    }
}
