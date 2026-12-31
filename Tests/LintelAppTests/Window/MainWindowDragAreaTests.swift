#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp
@testable import NotesPlugin

extension NSWindow {
    /// Whether a press at `x`, `top` points under the window's upper edge, is one on the empty space that drags the
    /// window. AppKit's own answer, from the area it hands to the window server; a test is the only place that asks.
    @MainActor func dragsAt(x: CGFloat, top: CGFloat) throws -> Bool {
        let selector = NSSelectorFromString("_shouldZoomInDragRegionAtLocation:")
        try #require(responds(to: selector), "AppKit no longer answers this; find another way to ask")
        typealias Ask = @convention(c) (AnyObject, Selector, NSPoint) -> Bool
        let ask = unsafeBitCast(method(for: selector), to: Ask.self)
        return ask(self, selector, NSPoint(x: x, y: frame.height - top))
    }
}

/// The empty space of the title bar drags the window, over the sidebars too, in both modes (LIN-144). A fill that
/// reaches under the title bar and takes hits keeps a press for itself, which a hit test does not show.
@MainActor @Suite(.serialized) struct MainWindowDragAreaTests {
    nonisolated struct Layout: Sendable, CustomTestStringConvertible {
        let settings: Bool
        let width: CGFloat
        /// Points of the title bar with nothing on them: beside and between the window buttons, over the sidebar
        /// and over the section.
        let empty: [NSPoint]
        /// A point of the sidebar's empty background under the title bar, from the top.
        let background: NSPoint
        var testDescription: String { "\(settings ? "settings" : "workspace") \(Int(width))" }

        static func points(_ xs: [CGFloat], _ top: CGFloat) -> [NSPoint] { xs.map { NSPoint(x: $0, y: top) } }
    }

    nonisolated static let layouts: [Layout] = [
        Layout(
            settings: false, width: 1180,
            empty: Layout.points([8, 27, 50, 80, 150, 210, 300, 700, 1_100], 16)
                + Layout.points([8, 40, 150, 700], 29),
            background: NSPoint(x: 100, y: 500)),
        // The rail: what is free beside and under the buttons, and the section.
        Layout(
            settings: false, width: 600,
            empty: Layout.points([8, 27, 50, 300, 500], 16) + Layout.points([8, 40, 300], 29),
            background: NSPoint(x: 28, y: 400)),
        Layout(
            settings: true, width: 1180,
            empty: Layout.points([8, 27, 50, 80, 150, 240, 300, 700, 1_100], 16)
                + Layout.points([8, 40, 150, 700], 29),
            background: NSPoint(x: 120, y: 690)),
    ]

    private final class Stage {
        let controller: MainWindowController
        private let environment: TestEnvironment
        var window: NSWindow { controller.window! }

        init(
            _ layout: Layout, height: CGFloat = 720, section view: AnyView = AnyView(Color.clear),
            hidesSidebar: @escaping @MainActor () -> Bool = { false }
        ) async throws {
            environment = try TestEnvironment()
            let host = environment.makeHost([])
            await host.start()
            let model = SettingsHostModel(host: host, reader: FakePermissionsReader(), panes: { [] })
            let section = WorkspaceSection(
                id: "notes", title: "Notes", symbolName: "doc", order: 0, makeView: { view },
                hidesSidebar: hidesSidebar)
            controller = MainWindowController(
                settings: InMemorySettingsStore(), sections: { [section] }, settingsPanes: { ["general"] },
                screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] }, frameAutosaveName: nil,
                makeContent: { state, sections in
                    guard state.mode == .workspace else {
                        return AnyView(
                            SettingsHost(
                                model: model, shellPane: { _ in AnyView(EmptyView()) }, selection: "general",
                                onSelect: { _ in }, onBack: {}))
                    }
                    return AnyView(
                        MainWorkspaceView(
                            sections: sections, section: sections[0], select: { _ in }, openSettings: {}))
                })
            controller.makeWindow = OffScreenShellWindow.holding
            controller.activatesApp = false
            await (layout.settings ? controller.showSettings("general") : controller.showWorkspace("notes"))?.value
            // On screen for AppKit, never for the person at the Mac.
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(NSRect(x: -10_000, y: -10_000, width: layout.width, height: height), display: true)
            await settle()
        }

        func close() {
            controller.close()
            environment.tearDown()
        }

        func settle(_ seconds: Double = 0.4) async {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        /// The view a press or a scroll at `point` (from the top) goes to.
        func hit(_ point: NSPoint) -> NSView? {
            window.contentView?.superview?.hitTest(NSPoint(x: point.x, y: window.frame.height - point.y))
        }
    }

    @Test(arguments: layouts) func theEmptyTitleBarDragsTheWindow(layout: Layout) async throws {
        let stage = try await Stage(layout)
        defer { stage.close() }
        await pollUntil("the drag area over the section", guard: .seconds(10)) {
            (try? stage.window.dragsAt(x: layout.width - 100, top: 16)) == true
        }
        for point in layout.empty {
            #expect(try stage.window.dragsAt(x: point.x, top: point.y), "x \(point.x), \(point.y) from the top")
        }
    }

    /// The sidebar's background takes no hits, and still a press or a scroll on it goes to the list of rows.
    @Test(arguments: layouts) func theSidebarsBackgroundStillScrolls(layout: Layout) async throws {
        let stage = try await Stage(layout)
        defer { stage.close() }
        let hit = try #require(stage.hit(layout.background))
        #expect(hit.enclosingScrollView != nil)
    }

    nonisolated struct Handle: Sendable, CustomTestStringConvertible {
        let inspector: Bool
        let width: CGFloat
        var testDescription: String { "\(inspector ? "inspector" : "list") \(Int(width))" }
    }

    /// A pane's width handle stays under the title bar, so it reaches neither the window buttons nor the strip: the
    /// window is still dragged just beside the handle's line up there. A handle that reaches up takes that away.
    @Test(arguments: [
        Handle(inspector: false, width: 1180), Handle(inspector: false, width: 880),
        Handle(inspector: false, width: 600), Handle(inspector: true, width: 1180),
    ])
    func aWidthHandleStaysUnderTheTitleBar(handle: Handle) async throws {
        let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID))
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        model.select(row: id)
        await model.loadPreview(id)
        if handle.inspector {
            model.open(id)
            await model.loadContent(id)
        }
        model.animationsDisabled = true
        // SwiftUI builds the accessibility tree, where the handle is found, only for an assistive client.
        asAnAssistiveClient(true)
        defer { asAnAssistiveClient(false) }
        let stage = try await Stage(
            Layout(settings: false, width: handle.width, empty: [], background: .zero),
            section: AnyView(NotesSectionView(model: model))
        ) { model.isFullWindow }
        defer { stage.close() }
        let name = handle.inspector ? "Inspector width" : "Explorer width"
        let content = try #require(stage.window.contentView)
        await pollUntil("the handle in the accessibility tree", guard: .seconds(10)) {
            ProbeElement(object: content).andBelow.contains { $0.name == name }
        }
        let element = try #require(
            ProbeElement(object: content).andBelow.first { $0.name == name }, "no handle named \(name)")
        let frame = try #require((element.object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue)
        let line = stage.window.convertFromScreen(frame).midX
        await pollUntil("the drag area over the section", guard: .seconds(10)) {
            (try? stage.window.dragsAt(x: line + 30, top: 16)) == true
        }
        // The handle is 9 points wide, around the line of 1.
        for off in [-4.0, -3, -2, 2, 3, 4] {
            for top in [16.0, 29] {
                #expect(try stage.window.dragsAt(x: line + off, top: top), "\(off) from the line, \(top) down")
            }
        }
    }

    private func asAnAssistiveClient(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    /// The real Notes section: the list and the note beside it, and one note filling the window with its inspector.
    @Test(arguments: [false, true]) func theEmptyTitleBarDragsTheWindowOverANote(fullWindow: Bool) async throws {
        let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID))
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        model.select(row: id)
        await model.loadPreview(id)
        if fullWindow {
            model.open(id)
            await model.loadContent(id)
        }
        model.animationsDisabled = true
        let stage = try await Stage(Self.layouts[0], section: AnyView(NotesSectionView(model: model))) {
            model.isFullWindow
        }
        defer { stage.close() }
        #expect(model.isFullWindow == fullWindow)
        if fullWindow { #expect(model.inspectorVisible && model.inspectorFits) }
        await pollUntil("the drag area over the section", guard: .seconds(10)) {
            (try? stage.window.dragsAt(x: 700, top: 16)) == true
        }
        // Across the whole bar; the lines between columns aside. Over one note that is the bar above its heading, the
        // note and the inspector. Beside the list the headings are up there (LIN-144), so it is the empty space
        // between and after them: heading, New note, the note's title and its buttons take their own presses.
        let empty: [CGFloat] =
            fullWindow ? [300, 420, 520, 700, 850, 950, 1_050, 1_150] : [360, 470, 850, 950, 1_165]
        for x in empty {
            for top in [16.0, 29] {
                #expect(try stage.window.dragsAt(x: x, top: top), "x \(x), \(top) from the top")
            }
        }
    }
}
#endif
