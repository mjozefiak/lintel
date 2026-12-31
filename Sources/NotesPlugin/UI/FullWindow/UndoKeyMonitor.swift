import AppKit
import SwiftUI

/// ⌘Z in this view's window while no text has the keyboard: the handler takes back a change that is not text (a
/// speaker's name) and returns `true`, which consumes the key. ⇧⌘Z goes to `redo` the same way. A field or an editor
/// keeps its own. A key monitor, because nothing in the responder chain has the focus then (like
/// `EscapeKeyMonitor`).
struct UndoKeyMonitor: NSViewRepresentable {
    let handler: @MainActor () -> Bool
    var redo: @MainActor () -> Bool = { false }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.view = view
        context.coordinator.handler = handler
        context.coordinator.redo = redo
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handler = handler
        context.coordinator.redo = redo
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var handler: (@MainActor () -> Bool)?
        var redo: (@MainActor () -> Bool)?
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // AppKit calls a local monitor on the main thread; `NSEvent` is not `Sendable`, so it is carried over.
                nonisolated(unsafe) let event = event
                let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
                return consumed ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func consumes(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            guard event.charactersIgnoringModifiers?.lowercased() == "z",
                modifiers == .command || modifiers == [.command, .shift],
                let window = view?.window, event.window === window, !(window.firstResponder is NSText)
            else { return false }
            return (modifiers == .command ? handler?() : redo?()) ?? false
        }
    }
}
