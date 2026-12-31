import AppKit
import Foundation
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI

@Suite("Settings layout")
struct SettingsLayoutTests {
    /// The banner stands in the same column as the pane (`settingsColumn()`): 660 pt, or the window less 24 pt on
    /// each side, and its edges are the edges of the cards.
    @MainActor @Test(arguments: [546, 583, 900] as [CGFloat])
    func bannerAndCardsShareTheirEdges(width: CGFloat) async {
        let seen = Edges()
        let view = VStack(spacing: 0) {
            // Stands in for the status banner: it takes the whole width it is offered, as the banner does.
            Color.clear.frame(height: 20)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    seen.banner = $0
                }
                .settingsColumn()
            SettingsPane {
                Section {
                    Color.clear.frame(height: 20)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .global)
                        } action: {
                            seen.row = $0
                        }
                }
            }
            .settingsColumn()
        }
        .frame(width: width)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 300)
        await pollUntil("both frames") {
            hosting.layoutSubtreeIfNeeded()
            return seen.banner != .zero && seen.row != .zero
        }
        let column = min(SettingsLayout.formColumnWidth, width - 2 * SettingsLayout.formSideMargin)
        #expect(seen.banner.width == column)
        // A card reaches one row inset past the content of its row on each side.
        #expect(seen.row.minX - SettingsLayout.rowInset == seen.banner.minX)
        #expect(seen.row.maxX + SettingsLayout.rowInset == seen.banner.maxX)
    }

    private final class Edges {
        var banner = CGRect.zero
        var row = CGRect.zero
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
