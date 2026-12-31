import AppKit
import SwiftUI

/// The place of a plugin's Settings pane the shell was asked to show (`WorkspaceRoute.showActionsSettings`). The host
/// hands it to the pane in the environment; the card that has that name brings itself into view and clears it.
@MainActor
@Observable
public final class SettingsScrollTarget {
    public var name: String?

    public init() {}
}

extension EnvironmentValues {
    @Entry public var lintelSettingsScrollTarget: SettingsScrollTarget?
}

extension View {
    /// Names this card of a plugin's Settings pane, so a route can scroll to it.
    public func lintelSettingsAnchor(_ name: String) -> some View {
        modifier(SettingsAnchorModifier(name: name))
    }
}

private struct SettingsAnchorModifier: ViewModifier {
    let name: String
    @Environment(\.lintelSettingsScrollTarget) private var target

    func body(content: Content) -> some View {
        content.background {
            SettingsScrollAnchor(isWanted: target?.name == name) { target?.name = nil }
        }
    }
}

/// Behind a row or a card: brings it to the top of the outermost scroll view when asked. SwiftUI's `scrollTo` cannot
/// do it: a pane's `Form` is inside the Settings host's scroll view, which is the one that moves.
public struct SettingsScrollAnchor: NSViewRepresentable {
    let isWanted: Bool
    let done: () -> Void

    public init(isWanted: Bool, done: @escaping () -> Void) {
        self.isWanted = isWanted
        self.done = done
    }

    public func makeNSView(context: Context) -> AnchorView { AnchorView() }

    public func updateNSView(_ view: AnchorView, context: Context) {
        view.done = done
        view.isWanted = isWanted
    }

    public final class AnchorView: NSView {
        /// Left above the row, so it does not touch the edge of the scroll view.
        private static let margin: CGFloat = 10

        var done: () -> Void = {}
        var isWanted = false {
            didSet { if isWanted, !oldValue { scrollSoon() } }
        }

        /// The row may be asked for before it is in the window.
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if isWanted { scrollSoon() }
        }

        /// On the next turn of the main actor, when the pane has been laid out.
        private func scrollSoon() {
            Task { @MainActor [weak self] in self?.scroll() }
        }

        private func scroll() {
            guard isWanted, window != nil else { return }
            var outermost: NSScrollView?
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? NSScrollView { outermost = scrollView }
                ancestor = view.superview
            }
            guard let outermost, let document = outermost.documentView else { return }
            document.layoutSubtreeIfNeeded()
            let row = convert(bounds, to: document)
            var visible = outermost.contentView.bounds
            visible.origin.y =
                document.isFlipped ? row.minY - Self.margin : row.maxY + Self.margin - visible.height
            outermost.contentView.scroll(to: outermost.contentView.constrainBoundsRect(visible).origin)
            outermost.reflectScrolledClipView(outermost.contentView)
            done()
        }
    }
}
