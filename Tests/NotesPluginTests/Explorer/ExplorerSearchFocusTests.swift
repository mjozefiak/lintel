import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The magnifying glass of the explorer's search field puts the cursor in the field (left over from LIN-144 part 1).
/// The click is an event sent to the test's own off-screen panel; nothing on the screen is touched.
@MainActor
@Suite("Notes: the search field's magnifying glass")
struct ExplorerSearchFocusTests {
    /// Says it has the keyboard, which SwiftUI's tap gesture needs, without taking it from anyone.
    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    private func model() -> NotesWorkspaceModel {
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([ScriptedNoteSource("meetings", items: [])])),
                pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), sourceSetChanges: { stream }))
    }

    /// One half of a click, sent to the panel itself.
    private func send(_ type: NSEvent.EventType, to window: NSWindow, at point: NSPoint) {
        if let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        {
            window.sendEvent(event)
        }
    }

    private func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    @Test func aClickOnTheGlassPutsTheCursorInTheField() async {
        let size = NSSize(width: 300, height: 60)
        let panel = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSHostingView(
            rootView: ExplorerSearchField(model: model()).frame(width: size.width, height: size.height))
        panel.contentView = content
        panel.showAsKey()
        // AppKit may give a new key window's first field the cursor, so it is taken away once the field is there.
        await pollUntil("the field to be laid out") { textField(in: content) != nil }
        panel.makeFirstResponder(nil)
        #expect(!(panel.firstResponder is NSText), "the field has the cursor before any click")

        // The glass sits 10 pt of outer margin and 12 pt of padding from the left, in the middle of the row.
        let glass = NSPoint(x: 29, y: size.height / 2)
        await pollUntil("the field to take the cursor") {
            if panel.firstResponder is NSText { return true }
            // SwiftUI has a turn after each half of the click; a click that comes before the gesture is installed, or
            // while another window has the keyboard, is simply made again.
            await SharedMouse.hold {
                panel.takeKey()
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    send(type, to: panel, at: glass)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            return panel.firstResponder is NSText
        }
    }
}
