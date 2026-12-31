import AppKit
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp

/// The content runs under the title bar in both modes (LIN-144), drawn here in the real window.
@MainActor @Suite struct MainWindowTitleStripTests {
    /// Marks where a section's view is put.
    private final class SectionView: NSView {}

    private struct SectionProbe: NSViewRepresentable {
        func makeNSView(context: Context) -> SectionView { SectionView() }
        func updateNSView(_ view: SectionView, context: Context) {}
    }

    private func views<Found: NSView>(_ type: Found.Type, in view: NSView) -> [Found] {
        view.subviews.flatMap { ($0 as? Found).map { [$0] } ?? views(type, in: $0) }
    }

    /// The Workspace window of the shell with one section, off the display.
    private func makeController(hidesSidebar: Bool = false) -> MainWindowController {
        let section = WorkspaceSection(
            id: "notes", title: "Notes", symbolName: "doc", order: 0, makeView: { AnyView(SectionProbe()) },
            hidesSidebar: { hidesSidebar })
        let controller = MainWindowController(
            settings: InMemorySettingsStore(), sections: { [section] }, settingsPanes: { ["general"] },
            screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] }, frameAutosaveName: nil,
            makeContent: { state, sections in
                guard state.mode == .workspace else { return AnyView(EmptyView()) }
                return AnyView(
                    MainWorkspaceView(sections: sections, section: sections[0], select: { _ in }, openSettings: {}))
            })
        controller.makeWindow = OffScreenShellWindow.holding
        controller.activatesApp = false
        return controller
    }

    private func resize(_ window: NSWindow, to size: NSSize) {
        window.setFrame(NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), display: false)
    }

    /// How far below the top of the window a view's upper edge is.
    private func distanceFromTop(of view: NSView, in window: NSWindow) -> CGFloat {
        window.frame.height - view.convert(view.bounds, to: nil).maxY
    }

    /// Whether the sidebar's last point before `edge`, `top` points down, differs from the sidebar beside it. Drawn
    /// at 2x, so a window off the display (1x) does not blur the line.
    private func isLineDrawn(before edge: CGFloat, top: CGFloat, of view: NSView) throws -> Bool {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let line = try #require(bitmap.colorAt(x: Int(edge * 2) - 1, y: Int(top * 2)))
        let beside = try #require(bitmap.colorAt(x: Int(edge * 2) - 8, y: Int(top * 2)))
        return line != beside
    }

    struct Layout: Sendable {
        let width: CGFloat
        let hidesSidebar: Bool
        /// Where the section starts from the left: beside the sidebar, the rail, or nothing.
        let left: CGFloat
    }

    @Test(arguments: [
        Layout(width: 1180, hidesSidebar: false, left: 220), Layout(width: 880, hidesSidebar: false, left: 220),
        Layout(width: 600, hidesSidebar: false, left: 56), Layout(width: 880, hidesSidebar: true, left: 0),
    ])
    func theSectionStartsUnderTheTitleStripAndTheSidebarReachesTheTop(layout: Layout) async throws {
        let controller = makeController(hidesSidebar: layout.hidesSidebar)
        defer { controller.close() }
        await controller.showWorkspace("notes")?.value
        let window = try #require(controller.window)
        resize(window, to: NSSize(width: layout.width, height: 560))
        let content = try #require(window.contentView)
        #expect(content.frame.height == window.frame.height)

        let inset = MainWindowController.titleBarInset
        func isSettled() -> Bool {
            content.layoutSubtreeIfNeeded()
            guard let section = views(SectionView.self, in: content).first else { return false }
            return section.convert(section.bounds, to: nil).minX == layout.left
        }
        #expect(await pollUntil("the section starts at \(layout.left)", guard: .seconds(10)) { isSettled() })
        let section = try #require(views(SectionView.self, in: content).first)
        // Beside the wide sidebar the shell says where the section starts; elsewhere the window buttons are over it.
        let besideWideSidebar = layout.left == MainSidebar.width(windowWidth: 1180)
        #expect(
            distanceFromTop(of: section, in: window)
                == (besideWideSidebar ? MainWorkspaceView.insetBesideWideSidebar : inset))

        let sidebarRows = views(NSScrollView.self, in: content)
        if layout.hidesSidebar {
            #expect(sidebarRows.isEmpty)
            return
        }
        // No row of the sidebar is drawn, or scrolls, above the strip's lower edge.
        #expect(sidebarRows.map { distanceFromTop(of: $0, in: window) } == [inset])
        // Its line runs from the top of the window; the rail is narrower than the buttons, so it starts under them.
        let isRail = layout.left < 220
        #expect(try isLineDrawn(before: layout.left, top: 8, of: content) == !isRail)
        #expect(try isLineDrawn(before: layout.left, top: inset + 100, of: content))
    }

    @Test func theStripHoldsTheWindowButtonsAndStillDragsTheWindow() async throws {
        let controller = makeController()
        defer { controller.close() }
        await controller.showWorkspace("notes")?.value
        let window = try #require(controller.window)
        resize(window, to: MainWindowController.minimumSize)
        let content = try #require(window.contentView)
        let frameView = try #require(content.superview)
        content.layoutSubtreeIfNeeded()
        let inset = MainWindowController.titleBarInset

        #expect(window.frame.height - window.contentLayoutRect.maxY <= inset)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try #require(window.standardWindowButton(kind))
            #expect(window.frame.height - button.convert(button.bounds, to: nil).minY <= inset)
        }
        // A press beside the buttons, over the sidebar or over the section, finds nothing that keeps it: what is
        // under the pointer lets the window be moved by it. (No test drags a real window.)
        for x in [150.0, 400.0] {
            let pressed = try #require(frameView.hitTest(NSPoint(x: x, y: window.frame.height - 10)))
            #expect(pressed.mouseDownCanMoveWindow)
        }
    }

    @Test func switchingModesKeepsTheWindowFrame() async throws {
        let controller = makeController()
        defer { controller.close() }
        await controller.showWorkspace("notes")?.value
        let window = try #require(controller.window)
        resize(window, to: NSSize(width: 900, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = window.frame
        await controller.showSettings("general")?.value
        #expect(window.frame == frame)
        await controller.showWorkspace("notes")?.value
        #expect(window.frame == frame)
    }
}
