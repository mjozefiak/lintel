#if DEBUG
import AppKit
import Foundation
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The preview's tabs (LIN-144): they stand in one row while they fit, and Actions still hands the keyboard to the
/// cards. The test process has no string catalog, so the Polish words are written here.
@MainActor
@Suite(.serialized)
struct NotesPreviewTabsTests {
    @Test(
        "Polish tabs stand in one row where they fit, with and without Actions",
        arguments: TextSize.allCases, [true, false])
    func oneRow(textSize: TextSize, withActions: Bool) async throws {
        let titles = ["Notatki", "Akcje", "Moje notatki", "Transkrypt"].filter { withActions || $0 != "Akcje" }
        let tabs = titles.map { NotePreviewTabs.Tab(title: $0, isSelected: $0 == "Notatki", select: {}) }
        // 676 pt is what a window 1180 pt wide leaves the preview: room for every tab at every text size.
        let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
        let state = GalleryState(
            id: "tabs", summary: "test only", presentation: .window(width: 676, height: 120), variants: [variant]
        ) {
            AnyView(
                NotePreviewTabs(tabs: tabs, inset: 32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LintelBrand.windowBackground))
        }
        let bitmap = try await GalleryRenderer.render(state, variant)
        #expect(Self.rows(of: bitmap) == 1)
    }

    @Test("in an 880×560 window at Extra Large the three Polish tabs stand in one row")
    func smallestWindow() async throws {
        let textSize = TextSize.extraLarge
        // The preview is 378 pt wide there (`NotesPreviewHeaderTests`).
        let inset = NotePreviewView.sideMargin(width: 378, compact: false, textScale: textSize.scale) * textSize.scale
        let tight = NotePreviewView.isNarrow(width: 378, compact: false, textScale: textSize.scale)
        let tabs = ["Notatki", "Moje notatki", "Transkrypt"].map {
            NotePreviewTabs.Tab(title: $0, isSelected: $0 == "Notatki", select: {})
        }
        let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
        let state = GalleryState(
            id: "tabs-smallest", summary: "test only", presentation: .window(width: 378, height: 160),
            variants: [variant]
        ) {
            AnyView(
                NotePreviewTabs(tabs: tabs, inset: inset, tight: tight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LintelBrand.windowBackground))
        }
        #expect(Self.rows(of: try await GalleryRenderer.render(state, variant)) == 1)
    }

    @Test("pressing the Actions tab opens it and gives the keyboard to the cards")
    func actionsTakesTheKeyboard() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        let actions = try #require(rig.model.previewActions(for: ActionCards.note))
        let tabs = NotePreviewView.tabs(model: galleryModel(NotesExplorerGalleryCase()), actions: actions)
        // Actions stands after the notes and is named by its title, which VoiceOver reads.
        #expect(tabs.map(\.title).firstIndex(of: ActionStrings.tabTitle) == 1)
        let before = rig.model.keyboardRequests
        tabs[1].select()
        #expect(rig.model.isTabSelected)
        #expect(rig.model.keyboardRequests == before + 1)
    }

    /// How many lines of ink the picture holds.
    private static func rows(of bitmap: NSBitmapImageRep) -> Int {
        let background = bitmap.colorAt(x: 0, y: 0)
        var rows = 0
        var blank = Int.max / 2
        for y in 0..<bitmap.pixelsHigh {
            let inked = (0..<bitmap.pixelsWide).contains { bitmap.colorAt(x: $0, y: y) != background }
            // Two lines of tabs are far apart; a gap of a pixel or two is inside a letter.
            if inked, blank > 4 { rows += 1 }
            blank = inked ? 0 : blank + 1
        }
        return rows
    }
}
#endif
