import AppKit
import LintelUI
import SwiftUI

/// An editable text that is as tall as its words, so the whole value shows. It is measured by the same text layout
/// that draws it: SwiftUI's plain `TextField` sizes itself apart from the AppKit field under it, which cut letters
/// and last lines in the pictures of the cards.
struct ActionTextView: NSViewRepresentable {
    let text: String
    let font: NSFont
    /// Return adds no line, and a pasted line break becomes a space.
    var isSingleLine = false
    var minimumLines = 1
    var label: String
    /// What the user typed; a text set from outside is not reported back.
    var typed: @MainActor (String) -> Void
    var editingChanged: @MainActor (Bool) -> Void = { _ in }
    /// A new number puts the cursor here.
    var focusRequest: Int?
    @Environment(\.actionsApproveKey) private var approveKey
    @Environment(\.notesContentHidden) private var isHidden

    /// The height of the text at a width, at least `minimumLines` tall.
    @MainActor static func height(of text: String, font: NSFont, width: CGFloat, minimumLines: Int) -> CGFloat {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let least = manager.defaultLineHeight(for: font) * CGFloat(minimumLines)
        return ceil(max(manager.usedRect(for: container).height, least))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        // TextKit 1, the layout `height(of:font:width:minimumLines:)` measures with.
        let view = ActionNSTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        // Only SwiftUI frames it. A text view that sizes itself does so before the field has its new height, moves
        // itself to keep its top there, and in the app stayed a line lower.
        view.isVerticallyResizable = false
        return view
    }

    static func dismantleNSView(_ view: NSTextView, coordinator: Coordinator) {
        coordinator.endHistory()
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.parent = self
        (view as? ActionNSTextView)?.approveKey = approveKey
        // Hidden content takes no text from anywhere: not Paste of the menu, dictation, a drag or undo (LIN-144).
        // The card heard of composed words as they were typed.
        if isHidden, view.hasMarkedText() { view.unmarkText() }
        view.isEditable = !isHidden
        if view.string != text {
            view.string = text
            // Typed into the text as it was, the history fits no other one.
            context.coordinator.endHistory()
        }
        view.font = font
        view.textColor = LintelBrand.inkColor
        view.insertionPointColor = LintelBrand.inkColor
        view.setAccessibilityLabel(label)
        guard let focusRequest, focusRequest != context.coordinator.focused else { return }
        context.coordinator.focused = focusRequest
        // The view may not be in its window yet.
        Task { @MainActor in
            view.window?.makeFirstResponder(view)
            view.scrollToVisible(view.bounds)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let proposed = proposal.width, proposed.isFinite, proposed > 0 else { return nil }
        // AppKit may give the view a whole number of points: measured no wider than that, it never needs more lines.
        let width = proposed.rounded(.down)
        return CGSize(
            width: proposed,
            height: Self.height(of: text, font: font, width: width, minimumLines: minimumLines))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ActionTextView
        /// The last focus request taken.
        var focused: Int?
        /// This text's own. The window's would outlive the view, whose Undo it does not hold on to: after another
        /// card, Command-Z would call a view that is gone.
        let history = UndoManager()
        /// Offered while the content is hidden. The text is only read then, and an Undo of its own history would still
        /// take a step of it and change nothing.
        private let noHistory = UndoManager()

        init(_ parent: ActionTextView) {
            self.parent = parent
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            parent.isHidden ? noHistory : history
        }

        /// Ends the history. Inside its own Undo or Redo only a turn later: Foundation answers it there with an
        /// exception.
        func endHistory() {
            guard history.isUndoing || history.isRedoing else { return history.removeAllActions() }
            DispatchQueue.main.async { [history] in history.removeAllActions() }
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.editingChanged(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.editingChanged(false)
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            if parent.isSingleLine, view.string.contains(where: \.isNewline) {
                view.string = view.string.split(whereSeparator: \.isNewline).joined(separator: " ")
                endHistory()
            }
            parent.typed(view.string)
        }

        /// Tab moves on, as in any form; a single line takes no Return.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(textView)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(textView)
                return true
            case #selector(NSResponder.insertNewline(_:)),
                #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                return parent.isSingleLine
            default:
                return false
            }
        }
    }
}

/// Command-Return approves the open card also while the cursor is in one of its texts.
private final class ActionNSTextView: NSTextView {
    var approveKey: (@MainActor () -> Void)?

    /// A new line is typed before the field has room for it, so the scroll AppKit asks for then stops short of it.
    override func setFrameSize(_ newSize: NSSize) {
        let grows = newSize.height > frame.height
        super.setFrameSize(newSize)
        guard grows, window?.firstResponder === self else { return }
        // A turn later: what scrolls is not as tall yet.
        Task { @MainActor in scrollRangeToVisible(selectedRange()) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard isReturn, window?.firstResponder === self, let approveKey,
            event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
        else { return super.performKeyEquivalent(with: event) }
        approveKey()
        return true
    }
}
