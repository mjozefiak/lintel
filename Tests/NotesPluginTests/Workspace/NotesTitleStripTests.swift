#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The line behind the list and the inspector reach the top of the window (LIN-144), in the real section view
/// placed under a title strip as the shell places it.
@MainActor @Suite struct NotesTitleStripTests {
    private static let strip: CGFloat = 34
    private static let size = NSSize(width: 1100, height: 600)

    /// The section under a strip; `told` is what the section is told about it.
    private func window(_ model: NotesWorkspaceModel, told: CGFloat) -> NSWindow {
        let view = NotesSectionView(model: model)
            .environment(\.lintelTitleStrip, told)
            .padding(.top, Self.strip)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(LintelBrand.windowBackground)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: Self.size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.appearance = NSAppearance(named: .aqua)
        return window
    }

    private func pixel(_ window: NSWindow, x: CGFloat, top: CGFloat) -> NSColor? {
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        // At 2x, so a window off the display (1x) does not blur a line of one point.
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // The second half of the point at `x`: inside a line that starts on a half point too.
        return bitmap.colorAt(x: Int(x * 2) + 1, y: Int(top * 2))
    }

    /// Whether the column `x` differs from the bare background at `top` points under the window's upper edge.
    private func differs(_ window: NSWindow, x: CGFloat, top: CGFloat, from background: CGFloat) -> Bool {
        pixel(window, x: x, top: top) != pixel(window, x: background, top: top)
    }

    private func listModel(hidden: Bool = false) async -> NotesWorkspaceModel {
        let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID))
        model.hidesContent = hidden
        await model.refresh()
        return model
    }

    @Test(arguments: [true, false])
    func theLineBehindTheListReachesTheTopOfTheWindow(told: Bool) async {
        let model = await listModel()
        let window = window(model, told: told ? Self.strip : 0)
        defer { window.close() }
        let line = model.paneWidth(.explorer, textScale: 1)
        let background = line + 8
        #expect(
            await pollUntil("the line is drawn", guard: .seconds(10)) {
                differs(window, x: line, top: Self.strip + 4, from: background)
            })
        #expect(differs(window, x: line, top: 4, from: background) == told)
    }

    @Test func theLineStopsUnderAStripOverTheList() async {
        let model = await listModel(hidden: true)
        #expect(!model.explorerStrips.isEmpty)
        let window = window(model, told: Self.strip)
        defer { window.close() }
        let line = model.paneWidth(.explorer, textScale: 1)
        let background = line + 8
        #expect(
            await pollUntil("the line is drawn", guard: .seconds(10)) {
                differs(window, x: line, top: Self.size.height - 100, from: background)
            })
        // Just under the title strip is the strip over the list, which the line must not cross.
        #expect(!differs(window, x: line, top: Self.strip + 3, from: background))
    }

    @Test(arguments: [true, false])
    func theInspectorReachesTheTopOfTheWindow(told: Bool) async {
        let model = await listModel()
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        model.open(id)
        await model.loadContent(id)
        let window = window(model, told: told ? Self.strip : 0)
        defer { window.close() }
        let width = model.paneWidth(.inspector, textScale: 1)
        let inside = Self.size.width - 6
        let line = Self.size.width - width
        let document: CGFloat = 8
        #expect(
            await pollUntil("the inspector is drawn", guard: .seconds(10)) {
                differs(window, x: inside, top: Self.size.height - 200, from: document)
            })
        // Its background, then the line on its leading edge.
        #expect(differs(window, x: inside, top: 4, from: document) == told)
        #expect(differs(window, x: line, top: 4, from: inside) == told)
    }
}
#endif
