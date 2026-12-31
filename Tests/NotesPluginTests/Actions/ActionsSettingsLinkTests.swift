import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import NotesPlugin

/// The quiet "Action Settings" on the Actions tab of a meeting: the way to the switch that stops the search, from
/// whatever the tab says, the cards included.
@MainActor
@Suite("Notes: the link to the actions' settings", .serialized, .timeLimit(.minutes(1)))
struct ActionsSettingsLinkTests {
    private static let link = "Action Settings"

    /// The tab of the note in a window that is never shown, read and pressed the way VoiceOver does it.
    private func buttons(of view: some View, _ read: ([StartElement]) -> Void) {
        _ = NSApplication.shared
        func assistive(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }
        assistive(true)
        let size = NSSize(width: 600, height: 900)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
            assistive(false)
        }
        read(StartElement(object: host).andBelow.filter { $0.role == "AXButton" })
    }

    private func tab(_ rig: ActionsRig) -> ActionsTabView {
        ActionsTabView(content: rig.model.content, handlers: rig.model.handlers())
    }

    /// Cards, nothing found, a search under way, a search that failed.
    @Test(arguments: [
        ActionDetectionStatus.ready(count: 1), .empty, .finding, .failed, .needsWriter(asked: false),
    ])
    func theLinkStandsInTheStateAndOpensTheActionsCard(status: ActionDetectionStatus) async {
        let rig = ActionsRig()
        let items = status == .ready(count: 1) ? [ActionCards.mail()] : []
        rig.source.put(items, for: ActionCards.note, status: status)
        // A meeting that only waits for a writer has a button of its own on the tab.
        if status == .needsWriter(asked: false) { rig.source.offer = .anthropic }
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        buttons(of: tab(rig)) { buttons in
            let links = buttons.filter { $0.names.contains(Self.link) }
            #expect(links.count == 1, "\(buttons.flatMap(\.names))")
            links.first?.press()
        }

        #expect(rig.settings.routes == [.showActionsSettings("meetings")])
        #expect(rig.settings.plain == 0)
    }

    @Test("under the cards its letters start where the cards do, also in the narrow layout", arguments: [false, true])
    func theLinkLinesUpWithTheCards(narrow: Bool) async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note, status: .ready(count: 1))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        let view = narrow ? AnyView(tab(rig).lintelCompactButtons()) : AnyView(tab(rig))

        buttons(of: view) { buttons in
            let link = buttons.first { $0.names.contains(Self.link) }
            let frame = (link?.object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            // The window stands at -20 000; the button's letters are 12 pt inside its own edge.
            #expect(frame.map { ($0.minX + 20_000).rounded() } == -12, "\(String(describing: frame))")
        }
    }

    @Test("where the tab already has a button to the same card, the link is not said a second time")
    func theStatesOwnButtonIsEnough() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: true))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        buttons(of: tab(rig)) { buttons in
            #expect(buttons.contains { $0.names.contains("Open Settings") }, "\(buttons.flatMap(\.names))")
            #expect(!buttons.contains { $0.names.contains(Self.link) }, "\(buttons.flatMap(\.names))")
        }
    }

    @Test("hidden content takes the link with the rest of the tab, and nothing draws it again")
    func hiddenContentTakesTheLinkToo() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note, status: .ready(count: 1))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        buttons(of: tab(rig).hiddenContent(true)) { buttons in
            #expect(!buttons.contains { $0.names.contains(Self.link) }, "\(buttons.flatMap(\.names))")
        }
        // A control the keyboard still reaches under the blur does nothing.
        buttons(of: tab(rig).environment(\.notesContentHidden, true)) { buttons in
            let links = buttons.filter { $0.names.contains(Self.link) }
            #expect(links.count == 1, "\(buttons.flatMap(\.names))")
            links.first?.press()
        }

        #expect(rig.settings.routes.isEmpty && rig.settings.plain == 0)
    }
}
