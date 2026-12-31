import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import LintelApp

/// `openModels(packageID)` ends on the package's row. The pane is drawn inside the real Settings host, whose
/// scroll view is the one that moves, in the test's own off-screen panel.
@MainActor
@Suite("Models pane: the row that was asked for", .serialized)
struct ModelsPaneScrollTests {
    /// Enough rows that the last one is far below a short window.
    private static let catalog = (1...12).map {
        CatalogModel(id: "speech-\($0)", title: "Speech \($0)", kind: .speech, bytes: 100)
    }

    enum Asked: CaseIterable {
        /// The pane does not exist yet and takes the row when it appears.
        case beforeThePaneExists
        /// The model exists and already holds the row when the pane appears.
        case beforeThePaneAppears
        /// The pane is on screen.
        case whileThePaneIsShown
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    @Test(arguments: Asked.allCases)
    func thePaneScrollsToTheRow(asked: Asked) async throws {
        // The last row can only be shown by scrolling to the end.
        try await ask(for: Self.catalog.count - 1, asked: asked, endsAt: 0.8...1)
    }

    /// A row in the middle is brought to the top; the pane does not simply run to its end.
    @Test func aRowInTheMiddleEndsInTheMiddle() async throws {
        try await ask(for: 5, asked: .beforeThePaneExists, endsAt: 0.25...0.75)
    }

    private func ask(for index: Int, asked: Asked, endsAt: ClosedRange<CGFloat>) async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost([])
        await host.start()
        let settings = SettingsHostModel(host: host, reader: FakePermissionsReader())
        let inventory = FakeInventory(Self.catalog)
        // Reading a state from disk takes a moment, in which the view is updated. That moment is what is tested.
        inventory.afterStateRead = { _ in try? await Task.sleep(for: .milliseconds(5)) }
        let model = ModelsPaneModel(inventory: inventory, usages: { [] })
        let target = Self.catalog[index].id
        var pending: String? = asked == .beforeThePaneExists ? target : nil
        if asked == .beforeThePaneAppears { model.scrollTarget = target }

        let size = NSSize(width: 900, height: 320)
        let panel = OffScreenPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let takeScrollTarget: () -> String? = {
            defer { pending = nil }
            return pending
        }
        let content = NSHostingView(
            rootView: SettingsHost(
                model: settings, shellPane: { _ in AnyView(EmptyView()) },
                modelsPane: { AnyView(ModelsPane(model: model, takeScrollTarget: takeScrollTarget)) },
                selection: MainWindowRouter.modelsPaneID, onSelect: { _ in }, onBack: nil
            ).frame(width: size.width, height: size.height))
        panel.contentView = content
        panel.show()

        // How far down the pane is, as a part of what there is to scroll: the furthest of the scroll views to the
        // right of the sidebar, so it does not matter which of them does the moving.
        func position() -> CGFloat {
            let parts = scrollViews(in: content)
                .filter { $0.convert($0.bounds, to: nil).minX > 100 }
                .map { scrollView -> CGFloat in
                    let room = (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height
                    return room > 1 ? scrollView.contentView.bounds.minY / room : 0
                }
            return parts.max() ?? 0
        }

        if asked == .whileThePaneIsShown {
            await pollUntil("every state to be read") { inventory.reads >= Self.catalog.count }
            #expect(position() < 0.5, "the pane starts at the top")
            model.scrollTarget = target
        }
        // Asked for means taken from the router (`pending`) and, once it is done, cleared from the model.
        await pollUntil("the pane to scroll to the row") {
            pending == nil && model.scrollTarget == nil && inventory.reads >= Self.catalog.count
        }
        #expect(endsAt.contains(position()), "at \(position()) of the way down")
    }
}
