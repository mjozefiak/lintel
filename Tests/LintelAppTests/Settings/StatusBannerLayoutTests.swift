import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp

/// The Settings status banner keeps its text readable: the buttons move under it when its column gets too narrow
/// (LIN-144, the wider capsule buttons squeezed it to a letter a line).
@MainActor @Suite("Status banner layout")
struct StatusBannerLayoutTests {
    private nonisolated final class Seen: @unchecked Sendable {
        var arrangement: StatusBanner.Arrangement?
    }

    /// The banner of the Dictation pane with nothing set up, in Polish: the longest one with two buttons.
    private static var banner: StatusDerivation.Banner {
        StatusDerivation.Banner(
            level: .attention, title: "2 rzeczy do zrobienia",
            detail: "Model mowy nie jest zainstalowany. Dostępność: brak zgody. Zezwól w Ustawieniach systemu.",
            actions: [
                SettingsStatusAction(title: "Pobierz w Modelach", destination: .enablePlugin),
                SettingsStatusAction(title: "Otwórz Ustawienia systemu", destination: .enablePlugin),
            ])
    }

    /// The banner's width in an 880 pt window at Extra Large: the sidebar and the column's margins leave this much.
    private static let windowOf880AtExtraLarge: CGFloat = 546
    /// The same in the smallest window (600 pt).
    private static let smallestWindowAtExtraLarge: CGFloat = 266

    private func lay(width: CGFloat, _ textSize: TextSize) -> (StatusBanner.Arrangement?, CGSize) {
        let seen = Seen()
        let view = StatusBanner(banner: Self.banner, isBusy: false) { _ in }
            .environment(\.lintelTextSize, textSize)
            .onPreferenceChange(StatusBanner.ArrangementKey.self) { seen.arrangement = $0 }
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        return (seen.arrangement, size)
    }

    @Test func inAnOrdinaryWindowAtMediumTheButtonsStayBesideTheText() {
        let (arrangement, _) = lay(width: SettingsLayout.formColumnWidth, .medium)
        #expect(arrangement == .beside)
    }

    @Test func inTheSmallestWindowAtExtraLargeTheBannerKeepsItsWidth() {
        let (arrangement, size) = lay(width: Self.smallestWindowAtExtraLarge, .extraLarge)
        #expect(arrangement == .stacked)
        #expect(size.width == Self.smallestWindowAtExtraLarge, "\(size)")
    }

    @Test func atExtraLargeInAnOrdinaryNarrowWindowTheButtonsGoUnderTheText() {
        let (arrangement, size) = lay(width: Self.windowOf880AtExtraLarge, .extraLarge)
        #expect(arrangement == .below)
        // Under the text the banner is a few lines high; squeezed beside the buttons the text made it a tall column.
        #expect(size.height < 200, "\(size)")
        #expect(size.width == Self.windowOf880AtExtraLarge, "\(size)")
    }

    @Test func whereTheButtonsDoNotFitInARowTheyStack() {
        let (arrangement, size) = lay(width: 360, .extraLarge)
        #expect(arrangement == .stacked)
        #expect(size.width == 360, "\(size)")
    }
}
