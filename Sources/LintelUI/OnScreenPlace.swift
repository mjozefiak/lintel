import AppKit
import SwiftUI

/// Whether one place of a window is on screen at this moment. The view that draws the place puts `OnScreenMarker`
/// behind it, and whoever is about to rely on the user seeing something there asks `isOnScreen`: no observation and
/// no timer, so a closed window or a view that left the hierarchy can never answer from an old reading.
@MainActor
public final class OnScreenPlace {
    weak var view: NSView?

    public init() {}

    /// Marked, in a window that is shown, not miniaturised and not wholly covered.
    public var isOnScreen: Bool { view.map { Self.isShown($0) } ?? false }

    /// The same answer for a view that asks about itself, at its window's own signals.
    public static func isShown(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        return isShown(
            visible: window.isVisible, miniaturised: window.isMiniaturized,
            occlusion: window.occlusionState, hidden: view.isHiddenOrHasHiddenAncestor)
    }

    /// Marked, in the window that has the keyboard. Another window of the app that has it, like the search panel,
    /// is not this one.
    public var isInKeyWindow: Bool { view?.window?.isKeyWindow == true }

    /// Any doubt is "no": what was to be said is then said somewhere else too.
    static func isShown(visible: Bool, miniaturised: Bool, occlusion: NSWindow.OcclusionState, hidden: Bool) -> Bool {
        visible && !miniaturised && !hidden && occlusion.contains(.visible)
    }
}

/// Marks where an `OnScreenPlace` is. It draws nothing and takes no clicks.
public struct OnScreenMarker: NSViewRepresentable {
    private let place: OnScreenPlace

    public init(_ place: OnScreenPlace) {
        self.place = place
    }

    public func makeNSView(context: Context) -> NSView {
        let view = MarkerView()
        place.view = view
        return view
    }

    public func updateNSView(_ view: NSView, context: Context) {
        place.view = view
    }

    private final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
