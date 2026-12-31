import AppKit
import Testing

@testable import LintelUI

@Suite struct BrandContrastTests {
    // Worst-case backgrounds under the glass panel, from the brand design: light glass over a dark wallpaper and
    // dark glass over a light one, and the selected row (the accent tint over that glass).
    private let lightGlass: UInt32 = 0xE1DFDC
    private let darkGlass: UInt32 = 0x2D2924
    private var lightSelected: UInt32 {
        BrandPalette.blend(BrandPalette.accentLight, alpha: LintelBrand.selectionTintAlpha.light, over: lightGlass)
    }
    private var darkSelected: UInt32 {
        BrandPalette.blend(BrandPalette.accentDark, alpha: LintelBrand.selectionTintAlpha.dark, over: darkGlass)
    }

    @Test func accentTextIsReadableOnTheGlassAndOnTheSelectedRow() {
        #expect(BrandPalette.contrast(BrandPalette.accentTextLight, lightGlass) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.accentTextLight, lightSelected) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.accentTextDark, darkGlass) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.accentTextDark, darkSelected) >= 4.5)
    }

    @Test func theAccentAsAGraphicHasThreeToOne() {
        // The caret, the selection bar and the level bars.
        #expect(BrandPalette.contrast(BrandPalette.accentLight, lightGlass) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.accentLight, lightSelected) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.accentDark, darkGlass) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.accentDark, darkSelected) >= 3)
    }

    @Test func textOnAnAccentFillIsReadable() {
        // Primary buttons and the selected filter chip.
        #expect(BrandPalette.contrast(BrandPalette.onAccentLight, BrandPalette.accentLight) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.onAccentDark, BrandPalette.accentDark) >= 4.5)
    }

    /// Hum is a graphic (spec `2026-12-23-hum-pills`, "Accessibility"): its body 3:1 against the pill's glass, its
    /// eyes 3:1 against the body. The colours are read from the drawing, so another tone there is measured here.
    @Test func humsBodyAndEyesHaveThreeToOne() throws {
        let idle = try #require(HumSmallGeometry.elements(for: .idle))
        let body = try #require(idle.first { $0.role == .still }).tone
        let eyes = try #require(idle.first { $0.role == .eye }).tone
        for (dark, glass) in [(false, lightGlass), (true, darkGlass)] {
            #expect(BrandPalette.contrast(body.hex(dark: dark), glass) >= 3, "body, dark=\(dark)")
            #expect(BrandPalette.contrast(eyes.hex(dark: dark), body.hex(dark: dark)) >= 3, "eyes, dark=\(dark)")
        }
    }

    /// Amber on Hum's green has almost no contrast, so the dot stands on a disc of the window colour: a graphic,
    /// 3:1 against that disc in both themes. The colours are the ones the pill draws.
    @MainActor @Test func theAmberDotHasThreeToOneOnItsRing() throws {
        func hex(_ color: NSColor) throws -> UInt32 {
            let srgb = try #require(color.usingColorSpace(.sRGB))
            func channel(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
            return channel(srgb.redComponent) << 16 | channel(srgb.greenComponent) << 8 | channel(srgb.blueComponent)
        }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            var colours: (dot: UInt32, ring: UInt32)?
            appearance.performAsCurrentDrawingAppearance {
                colours = try? (hex(PillDot.fill), hex(PillDot.ring))
            }
            let drawn = try #require(colours)
            #expect(BrandPalette.contrast(drawn.dot, drawn.ring) >= 3, "\(name.rawValue)")
        }
    }

    @Test func theBrandSurfacesKeepTheInkReadable() {
        #expect(BrandPalette.contrast(BrandPalette.inkLight, BrandPalette.surfaceLight) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.inkDark, BrandPalette.surfaceDark) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.accentTextLight, BrandPalette.surfaceLight) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.accentTextDark, BrandPalette.surfaceDark) >= 4.5)
    }

    /// The status colours are graphics (banner icons, status dots), so they need 3:1 against the window
    /// backgrounds they sit on: the system window fill and the brand surfaces.
    @Test func eachStatusColourHasThreeToOneOnItsBackground() {
        let lightWindow: UInt32 = 0xECECEC
        let darkWindow: UInt32 = 0x323232
        let pairs: [(name: String, light: UInt32, dark: UInt32)] = [
            ("ok", BrandPalette.statusOkLight, BrandPalette.statusOkDark),
            ("attention", BrandPalette.statusAttentionLight, BrandPalette.statusAttentionDark),
            ("error", BrandPalette.statusErrorLight, BrandPalette.statusErrorDark),
        ]
        for pair in pairs {
            for background in [lightWindow, BrandPalette.surfaceLight, lightGlass] {
                #expect(BrandPalette.contrast(pair.light, background) >= 3, "status.\(pair.name) light")
            }
            for background in [darkWindow, BrandPalette.surfaceDark, darkGlass] {
                #expect(BrandPalette.contrast(pair.dark, background) >= 3, "status.\(pair.name) dark")
            }
        }
    }

    @Test func theStatusTokensKeepTheirValues() {
        #expect(BrandPalette.statusOkLight == 0x1E8E3E && BrandPalette.statusOkDark == 0x32D74B)
        #expect(BrandPalette.statusAttentionLight == 0xB25E00 && BrandPalette.statusAttentionDark == 0xFF9F0A)
        #expect(BrandPalette.statusErrorLight == 0xD70015 && BrandPalette.statusErrorDark == 0xFF6961)
    }
}

/// The tinted primary button of a card that still asks: `accentText` on `windowSelectionTint`, over the card and
/// over the window (a card without a box).
@MainActor @Suite struct TintedButtonContrastTests {
    @Test func theTintedButtonTakesTheseTwoColours() {
        #expect(LintelPrimaryButtonStyle(isTinted: true).appearance.text == LintelBrand.accentText)
        #expect(LintelPrimaryButtonStyle(isTinted: true).appearance.fill == LintelBrand.windowSelectionTint)
        #expect(LintelPrimaryButtonStyle().appearance.fill == LintelBrand.accent)
    }

    @Test func itsWordsAreReadableInBothAppearances() {
        let tint = BrandPalette.windowSelectionTintAlpha
        for (name, surface, accent, text, alpha) in [
            ("light card", BrandPalette.cardLight, BrandPalette.accentLight, BrandPalette.accentTextLight, tint.light),
            (
                "light window", BrandPalette.windowLight, BrandPalette.accentLight, BrandPalette.accentTextLight,
                tint.light
            ),
            ("dark card", BrandPalette.cardDark, BrandPalette.accentDark, BrandPalette.accentTextDark, tint.dark),
            ("dark window", BrandPalette.windowDark, BrandPalette.accentDark, BrandPalette.accentTextDark, tint.dark),
        ] {
            let button = BrandPalette.blend(accent, alpha: alpha, over: surface)
            #expect(BrandPalette.contrast(text, button) >= 4.5, "\(name)")
        }
    }
}

/// The main window's sidebars: they sit on the window colour (`--win`), the selected row is `windowSelectionTint`
/// over it, its label, icon and count `accentText`.
@MainActor @Suite struct SidebarContrastTests {
    private let cases: [(String, UInt32, UInt32, UInt32, Double)] = [
        (
            "light", BrandPalette.windowLight, BrandPalette.accentLight, BrandPalette.accentTextLight,
            BrandPalette.windowSelectionTintAlpha.light
        ),
        (
            "dark", BrandPalette.windowDark, BrandPalette.accentDark, BrandPalette.accentTextDark,
            BrandPalette.windowSelectionTintAlpha.dark
        ),
    ]

    @Test func theSelectedRowLabelIsReadableInBothAppearances() {
        for (name, window, accent, text, alpha) in cases {
            let row = BrandPalette.blend(accent, alpha: alpha, over: window)
            #expect(BrandPalette.contrast(text, row) >= 4.5, "\(name) label")
            // The selected row's icon and the accent as a graphic.
            #expect(BrandPalette.contrast(accent, row) >= 3, "\(name) icon")
        }
    }

    /// `secondaryText` is under 4.5:1 on the selected row, so the count beside the label is `accentText` there.
    @Test func theCountOnTheSelectedRowIsReadableInBothAppearances() {
        #expect(SidebarRow.countColor(isSelected: true) == LintelBrand.accentText)
        #expect(SidebarRow.countColor(isSelected: false) == LintelBrand.secondaryText)
        for (name, window, accent, text, alpha) in cases {
            let row = BrandPalette.blend(accent, alpha: alpha, over: window)
            #expect(BrandPalette.contrast(text, row) >= 4.5, "\(name) count")
        }
    }

    /// The Record button while a recording runs: neutral `fill` (not the selected row's tint), `ink` word,
    /// `accentText` wave; in the rail an `accentText` symbol on the same `fill`.
    @Test func theRecordingButtonIsReadableInBothAppearances() {
        let colors = SidebarRecordButton.colors(for: .recording)
        #expect(colors.background == LintelBrand.fill)
        #expect(colors.word == LintelBrand.ink)
        #expect(colors.wave == LintelBrand.accentText)
        for (name, window, accentText, ink, fill, alpha) in [
            (
                "light", BrandPalette.windowLight, BrandPalette.accentTextLight, BrandPalette.inkLight,
                BrandPalette.fillLight, BrandPalette.fillAlpha.light
            ),
            (
                "dark", BrandPalette.windowDark, BrandPalette.accentTextDark, BrandPalette.inkDark,
                BrandPalette.fillDark, BrandPalette.fillAlpha.dark
            ),
        ] {
            let button = BrandPalette.blend(fill, alpha: alpha, over: window)
            #expect(BrandPalette.contrast(ink, button) >= 4.5, "\(name) word")
            #expect(BrandPalette.contrast(accentText, button) >= 4.5, "\(name) wave")
        }
    }

    /// The `--side` fill is still under `ink` and `secondaryText` elsewhere: the Notes status bar, the note
    /// inspector, the window layouts' windows and the welcome screen's step rail.
    @Test func theTextOnTheSidebarFillIsReadable() {
        #expect(BrandPalette.contrast(BrandPalette.inkLight, BrandPalette.sidebarLight) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.inkDark, BrandPalette.sidebarDark) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextLight, BrandPalette.sidebarLight) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextDark, BrandPalette.sidebarDark) >= 4.5)
    }

    /// Unselected labels are `ink` and group labels, icons, counts and "Off" are `secondaryText` on the window.
    @Test func theSidebarTextIsReadable() {
        #expect(BrandPalette.contrast(BrandPalette.inkLight, BrandPalette.windowLight) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.inkDark, BrandPalette.windowDark) >= 7)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextLight, BrandPalette.windowLight) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextDark, BrandPalette.windowDark) >= 4.5)
    }
}

/// The Notes list's selected row (`windowSelectionTint` over the window): every line of it is `ink`, a found word of a
/// search too, which carries the same tint once more. `secondaryText` is under 4.5:1 there.
@Suite struct SelectedNoteRowContrastTests {
    @Test func theTextOfASelectedRowAndItsFoundWordAreReadable() {
        for (name, window, accent, ink, secondary, alpha) in [
            (
                "light", BrandPalette.windowLight, BrandPalette.accentLight, BrandPalette.inkLight,
                BrandPalette.secondaryTextLight, BrandPalette.windowSelectionTintAlpha.light
            ),
            (
                "dark", BrandPalette.windowDark, BrandPalette.accentDark, BrandPalette.inkDark,
                BrandPalette.secondaryTextDark, BrandPalette.windowSelectionTintAlpha.dark
            ),
        ] {
            let row = BrandPalette.blend(accent, alpha: alpha, over: window)
            let found = BrandPalette.blend(accent, alpha: alpha, over: row)
            #expect(BrandPalette.contrast(ink, row) >= 4.5, "\(name) row")
            #expect(BrandPalette.contrast(ink, found) >= 4.5, "\(name) found word")
            // Why the row does not keep the grey of the other rows.
            #expect(BrandPalette.contrast(secondary, row) < 4.5, "\(name) grey")
        }
    }
}

@Suite struct StatusBannerContrastTests {
    // The banner is the prototype's `.bn`: `--card` over `--win`. The grouped form's sections (the system fill
    // over `--win`, captured) are listed too, since the status colours appear there as well.
    private let lightCards: [UInt32] = [BrandPalette.cardLight, BrandPalette.windowLight, 0xF2F1ED]
    private let darkCards: [UInt32] = [BrandPalette.cardDark, BrandPalette.windowDark, 0x2F2B25]
    private let pairs: [(name: String, light: UInt32, dark: UInt32)] = [
        ("ok", BrandPalette.statusOkLight, BrandPalette.statusOkDark),
        ("attention", BrandPalette.statusAttentionLight, BrandPalette.statusAttentionDark),
        ("error", BrandPalette.statusErrorLight, BrandPalette.statusErrorDark),
    ]

    /// The filled status circle is a graphic: 3:1 against the card it sits on.
    @Test func eachStatusCircleHasThreeToOneOnTheBannerCard() {
        for pair in pairs {
            for card in lightCards {
                #expect(BrandPalette.contrast(pair.light, card) >= 3, "status.\(pair.name) light")
            }
            for card in darkCards {
                #expect(BrandPalette.contrast(pair.dark, card) >= 3, "status.\(pair.name) dark")
            }
        }
    }

    /// The glyph cut into the circle (`onStatus`) keeps 3:1 against every status fill.
    @Test func theGlyphHasThreeToOneOnEachStatusCircle() {
        for pair in pairs {
            #expect(BrandPalette.contrast(BrandPalette.onStatusLight, pair.light) >= 3, "status.\(pair.name) light")
            #expect(BrandPalette.contrast(BrandPalette.onStatusDark, pair.dark) >= 3, "status.\(pair.name) dark")
        }
    }

    /// The neutral circle is `secondaryText` (prototype `.bn .g`, `--sec`) with the `onStatus` glyph: 3:1 for
    /// the circle on the card and for the glyph on the circle, in both appearances.
    @Test func theNeutralCircleAndItsGlyphHaveThreeToOne() {
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextLight, BrandPalette.cardLight) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextDark, BrandPalette.cardDark) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.onStatusLight, BrandPalette.secondaryTextLight) >= 3)
        #expect(BrandPalette.contrast(BrandPalette.onStatusDark, BrandPalette.secondaryTextDark) >= 3)
    }

    /// The banner's detail line is `secondaryText` on `--card`.
    @Test func theDetailTextIsReadableOnTheCard() {
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextLight, BrandPalette.cardLight) >= 4.5)
        #expect(BrandPalette.contrast(BrandPalette.secondaryTextDark, BrandPalette.cardDark) >= 4.5)
    }

    @Test func theGlyphTokensKeepTheirValues() {
        #expect(BrandPalette.onStatusLight == 0xFFFFFF && BrandPalette.onStatusDark == 0x161310)
    }
}

/// The Notes comment cards (prototype `.th`) sit on the window colour; a resolved card adds the `fill` tint and no
/// longer fades its text, so every text colour on it must still be 4.5:1.
@Suite struct CommentCardContrastTests {
    @Test func textOnOpenAndResolvedCardsIsReadableInBothAppearances() {
        let cases: [(String, UInt32, UInt32, UInt32, UInt32, UInt32, Double)] = [
            (
                "light", BrandPalette.windowLight, BrandPalette.fillLight, BrandPalette.inkLight,
                BrandPalette.secondaryTextLight, BrandPalette.accentTextLight, BrandPalette.fillAlpha.light
            ),
            (
                "dark", BrandPalette.windowDark, BrandPalette.fillDark, BrandPalette.inkDark,
                BrandPalette.secondaryTextDark, BrandPalette.accentTextDark, BrandPalette.fillAlpha.dark
            ),
        ]
        for (name, window, fill, ink, secondary, accent, alpha) in cases {
            let resolved = BrandPalette.blend(fill, alpha: alpha, over: window)
            for (surface, background) in [("open", window), ("resolved", resolved)] {
                #expect(BrandPalette.contrast(ink, background) >= 4.5, "\(name) \(surface) ink")
                #expect(BrandPalette.contrast(secondary, background) >= 4.5, "\(name) \(surface) secondary")
                #expect(BrandPalette.contrast(accent, background) >= 4.5, "\(name) \(surface) action link")
            }
        }
    }
}

/// A switched-off button of an action card stays readable (`lintelReadableDisabledButtons()`): `secondaryText` on the
/// `fill` tint, over the card and over the window.
@Suite struct DisabledButtonContrastTests {
    @Test func theWordsOfASwitchedOffButtonAreReadable() {
        let light = [BrandPalette.cardLight, BrandPalette.windowLight]
        let dark = [BrandPalette.cardDark, BrandPalette.windowDark]
        for surface in light {
            let fill = BrandPalette.blend(BrandPalette.fillLight, alpha: BrandPalette.fillAlpha.light, over: surface)
            #expect(BrandPalette.contrast(BrandPalette.secondaryTextLight, fill) >= 4.5)
        }
        for surface in dark {
            let fill = BrandPalette.blend(BrandPalette.fillDark, alpha: BrandPalette.fillAlpha.dark, over: surface)
            #expect(BrandPalette.contrast(BrandPalette.secondaryTextDark, fill) >= 4.5)
        }
    }
}
