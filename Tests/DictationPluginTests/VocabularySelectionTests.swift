import AppKit
import LintelUI
import SwiftUI
import Testing

@testable import DictationPlugin

/// LIN-147 step 1b: in Lintel's own card a selected term is still tinted from one edge to the other, with its bar on
/// the leading edge.
@MainActor
@Suite struct VocabularySelectionTests {
    /// The narrowest card (546 pt), and the column.
    @Test(arguments: [546.0, 660.0]) func aSelectedVocabularyRowReachesBothEdges(width: CGFloat) throws {
        let rig = try VocabularyPanelModelTests.Rig(terms: VocabularyPanelModelTests.sample)
        #expect(try tintedPoints(rig.model, width: width) == (leading: 0, trailing: 0))
        // "Show" on a duplicate tints the row whether or not the list has the keyboard.
        rig.model.beginAdding()
        rig.model.fill(term: "AuthService", aliases: [], pending: "")
        rig.model.submit()
        rig.model.showDuplicate()
        let selected = try tintedPoints(rig.model, width: width)
        // The bar and the tint are about a row high.
        #expect(selected.leading > 15 && selected.trailing > 30, "\(selected)")
    }

    /// How many points of the two columns just inside the card's edges are drawn in a green of the selection.
    private func tintedPoints(_ model: VocabularyPanelModel, width: CGFloat) throws -> (leading: Int, trailing: Int) {
        let height: CGFloat = 600
        let host = NSHostingView(
            rootView: SettingsPane { VocabularySection(model: model) }
                .frame(width: width)
                .frame(height: height, alignment: .top)
                .background(LintelBrand.windowBackground))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / width
        func green(_ x: CGFloat) -> Int {
            let count = (0..<bitmap.pixelsHigh).count { y in
                guard let color = bitmap.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB) else { return false }
                // The card and the window are nearly grey; the bar and the tint lean to green.
                return color.greenComponent - color.redComponent > 0.03
            }
            return Int(CGFloat(count) / scale)
        }
        return (green(1.5), green(width - 3))
    }
}
