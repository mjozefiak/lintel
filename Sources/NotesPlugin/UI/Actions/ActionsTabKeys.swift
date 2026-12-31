import AppKit
import SwiftUI

/// Command-Return, Command-Delete and the digits of the Actions tab, only while the tab has the keyboard:
/// Command-Delete in the note list still deletes a note, and in a text it still deletes to the start of the line.
/// While the content is hidden none of them does anything, and a text of the tab takes no key (LIN-144).
struct ActionsTabKeys<Content: View>: View {
    let model: ActionsModel
    /// Where AppKit says a popover is gone. A test posts on its own, out of reach of other windows' popovers.
    var popovers: NotificationCenter = .default
    @ViewBuilder var content: Content
    @FocusState private var isFocused: Bool
    @State private var place = ActionsTabPlace()
    @Environment(\.notesContentHidden) private var isHidden
    @Environment(\.actionsEscapeLeavesText) private var escapeLeavesText

    /// What the tab does once Esc left one of its texts: it takes the keyboard back.
    private var leftText: (@MainActor () -> Void)? {
        guard escapeLeavesText else { return nil }
        return { isFocused = true }
    }

    var body: some View {
        content
            .environment(\.actionsApproveKey) { [model] in model.approveOpenCard() }
            .environment(\.actionsTabPlace, place)
            .background(ActionsTabPlaceReader(place: place, isHidden: isHidden, leftText: leftText))
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onChange(of: model.keyboardRequests, initial: true) { isFocused = true }
            // A date's popover says it is closed before it is gone, and the keyboard is nowhere once it is.
            .onReceive(popovers.publisher(for: NSPopover.didCloseNotification)) { _ in
                // A turn later, the click that closed it has reached what it was on.
                Task { if place.takesKeyboardBack() { isFocused = true } }
            }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers == .command else { return .ignored }
                // A date waits for a second digit before the card hears of the first, so the card would go as it was.
                if isHidden || place.isPopoverOpen { return .handled }
                model.approveOpenCard()
                return .handled
            }
            .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                guard !isHidden, press.modifiers.isEmpty, place.takesDigits(keyWindow: NSApp.keyWindow),
                    let number = Int(press.characters), model.pickCandidate(number) != nil
                else { return .ignored }
                return .handled
            }
            // `.delete` alone is not what the Delete key of a Mac sends.
            .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")], phases: .down) { press in
                guard press.modifiers == .command else { return .ignored }
                if isHidden || place.isPopoverOpen { return .handled }
                // In a text it deletes to the start of the line.
                guard !place.isTypedIn else { return .ignored }
                model.dismissOpenCard()
                return .handled
            }
    }
}

/// The window the tab is in, and whether a popover of its card is open. A date opens in one, which is a window of its
/// own, and SwiftUI offers the keys typed there to the tab first.
@MainActor
final class ActionsTabPlace {
    weak var window: NSWindow?
    private var popovers: Set<UUID> = []
    /// A popover of the card was closed and the tab has not had the keyboard since.
    private var owesKeyboard = false

    /// The popovers say so themselves (`tellsActionsTab`): other windows of the system may hang on the tab's window too.
    var isPopoverOpen: Bool { !popovers.isEmpty }

    func popover(_ id: UUID, isOpen: Bool) {
        if isOpen { popovers.insert(id) } else if popovers.remove(id) != nil { owesKeyboard = true }
    }

    /// Whether the keyboard is the tab's to take now that a popover is gone: once for each closing, and not from a
    /// text or a control the user went to.
    func takesKeyboardBack() -> Bool {
        guard owesKeyboard, !isPopoverOpen else { return false }
        owesKeyboard = false
        return window != nil && !isTypedIn
    }

    /// Whether the keyboard is in a text, a date or another control of the window that is typed in.
    var isTypedIn: Bool {
        if window?.firstResponder is NSText { return true }
        var view = window?.firstResponder as? NSView
        while let current = view {
            if current is NSControl { return true }
            view = current.superview
        }
        return false
    }

    /// Whether a digit means a person of the question: not while something is typed in, and not while a popover of
    /// the card is open.
    func takesDigits(keyWindow: NSWindow?) -> Bool {
        guard let window, keyWindow === window, !isPopoverOpen else { return false }
        return !isTypedIn
    }
}

private struct ActionsTabPlaceReader: NSViewRepresentable {
    let place: ActionsTabPlace
    let isHidden: Bool
    let leftText: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView(place: place)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.isHiddenContent = isHidden
        view.leftText = leftText
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: Void) {
        view.isHiddenContent = false
        view.leftText = nil
    }

    final class ReaderView: NSView {
        private let place: ActionsTabPlace

        init(place: ActionsTabPlace) {
            self.place = place
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        /// While it is `true` the tab's texts take nothing: a key monitor keeps the keys away, and the text with the
        /// keyboard is only read, so what comes without a key (Paste of the menu, dictation, emoji, a drag, undo)
        /// is refused too. The text keeps the keyboard: the cursor and the words are where they were when the
        /// content is shown again.
        var isHiddenContent = false {
            didSet {
                guard isHiddenContent != oldValue else { return }
                if isHiddenContent {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                        // AppKit calls a local monitor on the main thread; `NSEvent` is not `Sendable`.
                        nonisolated(unsafe) let event = event
                        let kept = MainActor.assumeIsolated { self?.takes(event) ?? false }
                        return kept ? nil : event
                    }
                } else if let monitor {
                    NSEvent.removeMonitor(monitor)
                    self.monitor = nil
                }
                watchFocus()
            }
        }
        private var monitor: Any?
        private var focus: NSKeyValueObservation?

        /// Set in the full window, where Esc goes back to the list: in a text of the tab the first Esc only leaves
        /// the text, and this gives the tab the keyboard.
        var leftText: (@MainActor () -> Void)? {
            didSet {
                if leftText != nil, escape == nil {
                    escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                        // AppKit calls a local monitor on the main thread; `NSEvent` is not `Sendable`.
                        nonisolated(unsafe) let event = event
                        let left = MainActor.assumeIsolated { self?.leaves(event) ?? false }
                        return left ? nil : event
                    }
                } else if leftText == nil, let escape {
                    NSEvent.removeMonitor(escape)
                    self.escape = nil
                }
            }
        }
        private var escape: Any?

        private func leaves(_ event: NSEvent) -> Bool {
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                !isHiddenContent, let window, event.window === window,
                let text = window.firstResponder as? NSTextView,
                // Esc of words still being composed is the input method's.
                !text.hasMarkedText(), isOfTheTab(text)
            else { return false }
            window.makeFirstResponder(nil)
            leftText?()
            return true
        }

        /// The text made read-only, to be made editable again.
        private weak var held: NSTextView?

        private func watchFocus() {
            focus =
                isHiddenContent
                ? window?.observe(\.firstResponder) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.holdFocusedText() }
                } : nil
            holdFocusedText()
        }

        private func holdFocusedText() {
            let text = window?.firstResponder as? NSTextView
            if let held, held !== text || !isHiddenContent {
                // A field editor is the window's: the next field it serves must be able to type.
                held.isEditable = true
                held.allowsUndo = true
                self.held = nil
            }
            // A card's own texts see to themselves (`ActionTextView`); the boxes are typed in the window's field
            // editor, which only this can reach.
            guard isHiddenContent, let text, text.isFieldEditor, text.isEditable, isOfTheTab(text) else { return }
            guard text.hasMarkedText() else { return hold(text) }
            // Words still being composed are kept as they stand: committed as an input method commits them, so the
            // box's binding hears of them, and outside the view update that hides the content.
            Task { [weak self, weak text] in
                guard let self, let text, isHiddenContent, text.hasMarkedText() else { return }
                let range = text.markedRange()
                text.insertText((text.string as NSString).substring(with: range), replacementRange: range)
                hold(text)
            }
        }

        /// Also without its Undo: an Undo of a text that is only read takes its step and changes nothing, and the next
        /// one then works on a text that step no longer fits.
        private func hold(_ text: NSTextView) {
            text.isEditable = false
            text.allowsUndo = false
            held = text
        }

        private func isOfTheTab(_ text: NSText) -> Bool {
            // A text scrolled out of sight is still the tab's: then its scroll view says where it is.
            let place: NSView = text.enclosingScrollView ?? text
            // The search field over the tab is not in the tab's scroll view, though a scrolled tab reaches under it.
            guard enclosingScrollView.map(place.isDescendant(of:)) ?? true else { return false }
            return place.convert(place.bounds, to: nil).intersects(convert(bounds, to: nil))
        }

        /// Whether the monitor keeps `event`: one that would type in a text of the tab or work on it. Tab leaves
        /// the text, which changes nothing. The app's own commands (hiding itself, quitting, closing) are not kept.
        private func takes(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, let text = window.firstResponder as? NSText,
                isOfTheTab(text)
            else { return false }
            if event.keyCode == 48, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                if let held, held === text {
                    // A box's own Tab, which a read-only field editor does not take: it is let through, and the
                    // editor is held again a turn later in case the keyboard stayed.
                    held.isEditable = true
                    Task { [weak self] in self?.holdFocusedText() }
                    return false
                }
                // A field editor serves its field: the keyboard goes on from the field.
                let from = (text.delegate as? NSView) ?? text
                if event.modifierFlags.contains(.shift) {
                    window.selectPreviousKeyView(from)
                } else {
                    window.selectNextKeyView(from)
                }
                return true
            }
            guard event.modifierFlags.contains(.command) else { return true }
            // Return, Delete, forward Delete and the arrows, then cut, copy, paste, undo and select all.
            let codes: Set<UInt16> = [36, 76, 51, 117, 123, 124, 125, 126]
            let letters: Set<String> = ["x", "c", "v", "z", "a"]
            return codes.contains(event.keyCode)
                || letters.contains(event.charactersIgnoringModifiers?.lowercased() ?? "")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place.window = window
            watchFocus()
        }
    }
}

extension View {
    /// Tells the Actions tab whether this view's popover is open, so the tab's keys leave the card alone.
    func tellsActionsTab(popoverIsOpen: Bool) -> some View {
        modifier(ActionsPopoverReport(isOpen: popoverIsOpen))
    }
}

private struct ActionsPopoverReport: ViewModifier {
    let isOpen: Bool
    @State private var id = UUID()
    @Environment(\.actionsTabPlace) private var place

    func body(content: Content) -> some View {
        content
            .onChange(of: isOpen, initial: true) { place?.popover(id, isOpen: isOpen) }
            .onDisappear { place?.popover(id, isOpen: false) }
    }
}

extension EnvironmentValues {
    /// Where the tab around this view is; `nil` outside the Actions tab.
    @Entry var actionsTabPlace: ActionsTabPlace?
    /// What Command-Return does in a text of an action card.
    @Entry var actionsApproveKey: (@MainActor () -> Void)?
    /// Esc in a text of the tab leaves the text (the full window).
    @Entry var actionsEscapeLeavesText = false
}
