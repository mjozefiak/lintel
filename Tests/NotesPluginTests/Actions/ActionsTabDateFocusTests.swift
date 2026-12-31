import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// The keys of the Actions tab are the tab's again once the popover of a card's date is gone. The keys are events sent
/// to the test's own off-screen panel. The popover is stood in for by what it tells the tab and by the notification
/// AppKit posts when it is gone: a popover of its own would be a window of the system.
@MainActor
@Suite("Notes: the keyboard of the Actions tab after a date", .serialized, .timeLimit(.minutes(1)))
struct ActionsTabDateFocusTests {
    enum Pressed: CaseIterable { case approve, dismiss, digit }

    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    @MainActor @Observable
    final class Opener {
        var isOpen = false
    }

    /// A date's button without its popover, and a text of the card beside it.
    private struct Content: View {
        let opener: Opener
        @State private var text = "Review"

        var body: some View {
            VStack {
                Text(verbatim: "24 December").tellsActionsTab(popoverIsOpen: opener.isOpen)
                TextField("", text: $text)
            }
            .padding(20)
        }
    }

    private static let assignee = ActionFieldID(rawValue: "assignee")

    /// The tab with one open card, and a question on it when a digit is to answer it.
    @MainActor private struct Stage {
        let rig = ActionsRig()
        let opener = Opener()
        let panel: KeyPanel
        private let popovers = NotificationCenter()
        private var following: Task<Void, Never>?

        init(asking: Bool = false) async {
            var item = ActionCards.event("task")
            item.kind = .task
            if asking {
                item.fields = [
                    ActionField(
                        id: ActionsTabDateFocusTests.assignee, label: .verbatim("Assignee"), type: .people,
                        value: .people([]))
                ]
                item.questions = [
                    ActionQuestion(
                        kind: .owner, field: ActionsTabDateFocusTests.assignee,
                        candidates: [ActionSpeaker.Candidate(id: "1", name: "Ola Nowak")])
                ]
                item.state = .needsYou
            }
            rig.source.put([item], for: ActionCards.note)
            following = await rig.follow(ActionCards.note)
            await rig.model.selectTab(true)?.value
            if rig.model.openKey != item.key { rig.model.toggle(item.key) }
            panel = KeyPanel(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 120),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            // A digit counts only in `NSApp.keyWindow`, which only the system sets.
            panel.takesRealKeyboard = asking
            panel.contentView = NSHostingView(
                rootView: ActionsTabKeys(model: rig.model, popovers: popovers) { [opener] in Content(opener: opener) })
            panel.showAsKey()
            panel.takeKey()
            await pollUntil("the tab to take the keyboard") { [panel] in panel.firstResponder !== panel }
        }

        func finish() {
            following?.cancel()
            panel.close()
        }

        /// Opens the date and closes it, up to where it has said so and is not gone yet.
        func openAndClose() async throws {
            opener.isOpen = true
            try await Task.sleep(for: .milliseconds(100))
            opener.isOpen = false
            try await Task.sleep(for: .milliseconds(300))
        }

        /// What AppKit posts once a popover is gone.
        func popoverIsGone() {
            popovers.post(name: NSPopover.didCloseNotification, object: nil)
        }

        func field(_ view: NSView? = nil) -> NSTextField? {
            guard let view = view ?? panel.contentView else { return nil }
            if let found = view as? NSTextField { return found }
            return view.subviews.lazy.compactMap { field($0) }.first
        }

        func send(_ pressed: Pressed) {
            let (text, code, flags): (String, UInt16, NSEvent.ModifierFlags) =
                switch pressed {
                case .approve: ("\r", 36, .command)
                // What the Delete key of a Mac sends.
                case .dismiss: ("\u{7F}", 51, .command)
                case .digit: ("1", 18, [])
                }
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { return }
            if flags.contains(.command), panel.performKeyEquivalent(with: event) { return }
            panel.sendEvent(event)
        }

        func heard(_ pressed: Pressed) -> Bool {
            switch (pressed, rig.source.calls.first) {
            case (.approve, .approve?), (.dismiss, .dismiss?): true
            case (.digit, .edit(_, ActionsTabDateFocusTests.assignee, _)?): true
            default: false
            }
        }
    }

    @Test("closing the date gives the tab its keys back", arguments: Pressed.allCases)
    func keysComeBack(_ pressed: Pressed) async throws {
        let stage = await Stage(asking: pressed == .digit)
        defer { stage.finish() }
        try await stage.openAndClose()
        // The keyboard is nowhere, as the running app leaves it.
        #expect(stage.panel.makeFirstResponder(nil))
        stage.popoverIsGone()
        await pollUntil("the key to reach the card", guard: .seconds(5)) {
            if !stage.rig.source.calls.isEmpty { return true }
            // A digit counts only in the app's key window, and a test of another suite may have taken that and
            // closed its window. This gives back the window's standing, not the focus the test is about.
            if !stage.panel.isKeyWindow { stage.panel.takeKey() }
            stage.send(pressed)
            return false
        }
        #expect(stage.heard(pressed), "\(stage.rig.source.calls)")
    }

    /// The click that closes a popover can be one into a text of the card: the keyboard stays where the click went.
    @Test("a text the user clicked into keeps the keyboard")
    func aClickedTextKeepsTheKeyboard() async throws {
        let stage = await Stage()
        defer { stage.finish() }
        try await stage.openAndClose()
        #expect(stage.panel.makeFirstResponder(try #require(stage.field())))
        let editor = stage.panel.firstResponder
        stage.popoverIsGone()
        // Whatever the closing starts has had its turns.
        try await Task.sleep(for: .milliseconds(300))
        #expect(stage.panel.firstResponder === editor)
    }
}
