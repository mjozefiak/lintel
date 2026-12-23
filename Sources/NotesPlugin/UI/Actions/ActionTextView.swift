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
        let view = NSTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.parent = self
        if view.string != text { view.string = text }
        view.font = font
        view.textColor = LintelBrand.inkColor
        view.insertionPointColor = LintelBrand.inkColor
        view.setAccessibilityLabel(label)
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

        init(_ parent: ActionTextView) {
            self.parent = parent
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
