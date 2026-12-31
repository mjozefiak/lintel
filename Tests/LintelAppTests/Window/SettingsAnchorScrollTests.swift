import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp

/// A card of a plugin's pane that a route asked for is brought into view. The pane is drawn inside the real Settings
/// host, whose scroll view is the one that moves, in the test's own off-screen panel.
@MainActor
@Suite("Settings: the card a route asked for", .serialized)
struct SettingsAnchorScrollTests {
    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    @Test(arguments: [false, true])
    func thePaneScrollsToTheCard(alreadyShown: Bool) async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost([])
        await host.start()
        let pane = SettingsPluginPane(
            id: "meetings", title: "Meetings", symbolName: "doc",
            view: AnyView(
                SettingsPane {
                    ForEach(0..<30, id: \.self) { index in
                        Section {
                            if index == 25 {
                                Text(verbatim: "Actions").lintelSettingsAnchor("card")
                            } else {
                                Text(verbatim: "Row \(index)")
                            }
                        }
                    }
                }), order: 0)
        let settings = SettingsHostModel(host: host, reader: FakePermissionsReader(), panes: { [pane] })
        let target = SettingsScrollTarget()
        if !alreadyShown { target.name = "card" }

        let size = NSSize(width: 900, height: 320)
        let panel = OffScreenPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSHostingView(
            rootView: SettingsHost(
                model: settings, shellPane: { _ in AnyView(EmptyView()) }, scrollTarget: target,
                selection: "meetings", onSelect: { _ in }, onBack: nil
            ).frame(width: size.width, height: size.height))
        panel.contentView = content
        panel.show()

        func position() -> CGFloat {
            let parts = scrollViews(in: content)
                .filter { $0.convert($0.bounds, to: nil).minX > 100 }
                .map { scrollView -> CGFloat in
                    let room = (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height
                    return room > 1 ? scrollView.contentView.bounds.minY / room : 0
                }
            return parts.max() ?? 0
        }

        if alreadyShown {
            await pollUntil("the pane to be laid out") { !scrollViews(in: content).isEmpty }
            #expect(position() < 0.5, "the pane starts at the top")
            target.name = "card"
        }
        await pollUntil("the pane to scroll to the card") { target.name == nil }
        #expect(position() > 0.6, "at \(position()) of the way down")
    }
}
