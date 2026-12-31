import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// A digit names a person of the question only while the tab itself has the keyboard: in a date it is a part of the
/// date. The keys are events sent to the test's own off-screen panel; nothing on the screen is touched.
@MainActor
@Suite("Notes: a digit in the Actions tab", .timeLimit(.minutes(1)))
struct ActionsTabDigitTests {
    /// Takes the keyboard without activating the app: a digit counts only in `NSApp.keyWindow`, which only the
    /// system sets.
    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    @MainActor @Observable
    final class Opener {
        var isOpen = true
    }

    /// A date whose popover is open, without the popover: the picker is in the panel itself.
    private struct OpenDate: View {
        let opener: Opener

        var body: some View { DateContent().tellsActionsTab(popoverIsOpen: opener.isOpen) }
    }

    private struct DateContent: View {
        @State private var date = Date(timeIntervalSince1970: 1_798_070_400)

        var body: some View {
            DatePicker("Due", selection: $date, displayedComponents: .date).labelsHidden().padding(20)
        }
    }

    private let key = ActionCards.key("task")
    private let assignee = ActionFieldID(rawValue: "assignee")
    private let people = [
        ActionSpeaker.Candidate(id: "1", name: "Ola Nowak"), ActionSpeaker.Candidate(id: "2", name: "Łukasz Lis"),
    ]

    private func task() -> ActionItem {
        var item = ActionCards.event("task")
        item.kind = .task
        item.fields = [ActionField(id: assignee, label: .verbatim("Assignee"), type: .people, value: .people([]))]
        item.questions = [ActionQuestion(kind: .owner, field: assignee, candidates: people)]
        item.state = .needsYou
        return item
    }

    private func panel(_ view: some View, takesKeyboard: Bool = true) -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 80),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.takesRealKeyboard = takesKeyboard
        panel.contentView = NSHostingView(rootView: view)
        panel.showAsKey()
        return panel
    }

    private func datePicker(in view: NSView?) -> NSDatePicker? {
        guard let view else { return nil }
        if let picker = view as? NSDatePicker { return picker }
        return view.subviews.lazy.compactMap { datePicker(in: $0) }.first
    }

    private func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    private func type(
        _ digit: String, code: UInt16, with flags: NSEvent.ModifierFlags = [], in window: NSWindow
    ) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: digit,
                charactersIgnoringModifiers: digit, isARepeat: false, keyCode: code)
            {
                if type == .keyDown, flags.contains(.command), window.performKeyEquivalent(with: event) { continue }
                window.sendEvent(event)
            }
        }
    }

    @Test("typed in a date it picks nobody, and typed in the tab it picks the person with that number")
    func dateKeepsItsDigits() async throws {
        let rig = ActionsRig()
        rig.source.put([task()], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let panel = panel(ActionsTabKeys(model: rig.model) { DateContent() })
        defer { panel.close() }
        await pollUntil("the date to be laid out") { datePicker(in: panel.contentView) != nil }
        let picker = try #require(datePicker(in: panel.contentView))
        panel.takeKey()
        #expect(panel.makeFirstResponder(picker))
        type("1", code: 18, in: panel)

        // The tab takes the keyboard back, and the next digit is the only edit there is.
        await pollUntil("the second person to be picked") {
            if !rig.source.calls.isEmpty { return true }
            panel.takeKey()
            rig.model.toggle(key)
            if rig.model.openKey != key { rig.model.toggle(key) }
            await Task.yield()
            if panel.firstResponder !== picker { type("2", code: 19, in: panel) }
            return false
        }
        let person = ActionPerson(name: "Łukasz Lis", speakerID: "2")
        #expect(rig.source.calls.first == .edit(key, assignee, .people([person])))
    }

    @Test("Command-Return and Command-Delete leave the card alone while its date is open, and work once it is closed")
    func openDateIsNotApproved() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event("task")], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let opener = Opener()
        let panel = panel(ActionsTabKeys(model: rig.model) { OpenDate(opener: opener) })
        defer { panel.close() }
        await pollUntil("the date to be laid out") { datePicker(in: panel.contentView) != nil }
        let picker = try #require(datePicker(in: panel.contentView))
        panel.takeKey()
        #expect(panel.makeFirstResponder(picker))
        type("1", code: 18, in: panel)
        type("\r", code: 36, with: .command, in: panel)
        type("\u{7F}", code: 51, with: .command, in: panel)
        // Whatever the keys started is on its way before this.
        let title = ActionFieldID(rawValue: "title")
        await rig.model.change(key, .field(title, .text("Later")))?.value
        #expect(rig.source.calls == [.edit(key, title, .text("Later"))])

        opener.isOpen = false
        await pollUntil("the card to be approved") {
            if rig.source.calls.count > 1 { return true }
            panel.takeKey()
            panel.makeFirstResponder(picker)
            type("\r", code: 36, with: .command, in: panel)
            return false
        }
        guard case .approve? = rig.source.calls.dropFirst().first else {
            Issue.record("not approved: \(rig.source.calls)")
            return
        }
    }

    /// What the Delete key of a Mac sends is not the character of SwiftUI's `.delete`.
    @Test("Command-Delete with the Delete key dismisses the open card")
    func theDeleteKey() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event("task")], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let panel = panel(ActionsTabKeys(model: rig.model) { Text(verbatim: "Review") })
        defer { panel.close() }
        panel.takeKey()
        await pollUntil("the card to be dismissed") {
            if !rig.source.calls.isEmpty { return true }
            type("\u{7F}", code: 51, with: .command, in: panel)
            return false
        }
        #expect(rig.source.calls.first == .dismiss(key))
    }

    @Test("Command-Delete in a text of the tab stays the text's")
    func aTextKeepsItsDelete() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.event("task")], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let panel = panel(ActionsTabKeys(model: rig.model) { TextField("", text: .constant("Review")) })
        defer { panel.close() }
        await pollUntil("the text to be laid out") { textField(in: panel.contentView) != nil }
        panel.takeKey()
        #expect(panel.makeFirstResponder(try #require(textField(in: panel.contentView))))
        #expect(panel.firstResponder is NSText)
        type("\u{7F}", code: 51, with: .command, in: panel)
        // Whatever the keys started is on its way before this.
        let title = ActionFieldID(rawValue: "title")
        await rig.model.change(key, .field(title, .text("Later")))?.value
        #expect(rig.source.calls == [.edit(key, title, .text("Later"))])
    }

    @Test("a digit is the tab's own only in its window, with no popover open and nothing that is typed in")
    func whereADigitCounts() {
        let place = ActionsTabPlace()
        // The key window is handed to what is asked here.
        let tab = panel(Color.clear, takesKeyboard: false)
        let popover = panel(Color.clear, takesKeyboard: false)
        defer {
            popover.close()
            tab.close()
        }
        #expect(!place.takesDigits(keyWindow: tab), "the tab is in no window yet")
        place.window = tab
        #expect(place.takesDigits(keyWindow: tab))
        #expect(!place.takesDigits(keyWindow: popover) && !place.takesDigits(keyWindow: nil))

        // An open popover takes its keys even before it is the key window; another window of the system does not count.
        let id = UUID()
        place.popover(id, isOpen: true)
        #expect(!place.takesDigits(keyWindow: tab))
        place.popover(id, isOpen: false)
        tab.addChildWindow(popover, ordered: .above)
        #expect(place.takesDigits(keyWindow: tab))
        tab.removeChildWindow(popover)

        for control in [NSDatePicker(), NSTextField(string: "")] {
            tab.contentView?.addSubview(control)
            #expect(tab.makeFirstResponder(control))
            #expect(!place.takesDigits(keyWindow: tab))
            control.removeFromSuperview()
        }
    }
}
