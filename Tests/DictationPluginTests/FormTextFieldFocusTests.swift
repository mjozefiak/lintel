import AppKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import DictationPlugin

/// A field of the dictionary form that is asked to take the keyboard takes it, also when it is not in a window yet.
@MainActor
@Suite("Dictation: the dictionary form's field takes the keyboard")
struct FormTextFieldFocusTests {
    private func field(in view: NSView) -> FocusReportingTextField? {
        if let field = view as? FocusReportingTextField { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }

    @Test func aFieldAskedBeforeItIsInAWindowTakesTheKeyboardThere() async {
        _ = NSApplication.shared
        final class Heard { var focused = false }
        let heard = Heard()
        let size = NSSize(width: 200, height: 40)
        let content = NSHostingView(
            rootView: FormTextField(
                text: .constant(""), placeholder: "", accessibilityLabel: "Write as", size: 13, wantsFocus: true,
                focusTick: 1, onFocusChange: { heard.focused = $0 }
            )
            .frame(width: size.width, height: size.height))
        content.frame = NSRect(origin: .zero, size: size)
        content.layoutSubtreeIfNeeded()
        await pollUntil("the field to be made") { field(in: content) != nil }
        // The request is put off by one turn of the run loop; that turn passes with no window.
        await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } }
        #expect(content.window == nil)
        let window = OffScreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        await pollUntil("the field to take the keyboard", guard: .seconds(10)) { heard.focused }
    }
}
