import AppKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The format bar's Comment button keeps one line at any width of the editor: the shortcut hint gives way first,
/// then the word, and the symbol stays with the button's name.
@MainActor @Suite("Notes: the format bar in a narrow editor", .serialized)
struct NoteFormatBarTests {
    /// Where the button named "Comment" is drawn in a bar `width` points wide, in the window's coordinates.
    private func comment(width: CGFloat, textSize: TextSize) throws -> (button: CGRect, bar: CGRect) {
        _ = NSApplication.shared
        assistive(true)
        defer { assistive(false) }
        let bar = NoteFormatBar(
            controller: NoteEditorController(pasteboard: RecordingPasteboard()), canComment: true, onComment: {}
        )
        .lintelTextSize(textSize)
        .frame(width: width)
        let size = NSSize(width: width, height: 33.75 * textSize.scale)
        let host = NSHostingView(rootView: bar)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        let found = elements(under: host).first { $0.name == "Comment" }
        return (try #require(found).frame, window.frame)
    }

    /// SwiftUI builds its accessibility tree only while an assistive client asks for it. This says one does.
    private func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    private func elements(under object: NSObject) -> [(name: String, frame: CGRect)] {
        func ask(_ method: String) -> Any? {
            let selector = NSSelectorFromString(method)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        var found: [(name: String, frame: CGRect)] = []
        if let name = ask("accessibilityLabel") as? String, !name.isEmpty,
            object.responds(to: NSSelectorFromString("accessibilityFrame")),
            let frame = object.value(forKey: "accessibilityFrame") as? NSValue
        {
            found.append((name, frame.rectValue))
        }
        let below = (ask("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        return found + below.flatMap { elements(under: $0) }
    }

    /// The narrowest editor is the full window at its smallest width, 600 points; the narrower widths leave the word
    /// no room at all.
    @Test(
        "the Comment button stays on one line and inside the bar",
        arguments: [TextSize.medium, .extraLarge], [460, 520, 600, 900] as [CGFloat])
    func oneLine(_ textSize: TextSize, _ width: CGFloat) throws {
        let found = try comment(width: width, textSize: textSize)
        #expect(found.button.height <= 25 * textSize.scale + 1, "\(found.button)")
        #expect(found.button.maxX <= found.bar.maxX + 0.5, "\(found.button)")
        #expect(found.button.width >= 16, "\(found.button)")
    }

    @Test("a wide bar keeps the word and the shortcut", arguments: [TextSize.medium, .extraLarge])
    func wide(_ textSize: TextSize) throws {
        let found = try comment(width: 900, textSize: textSize)
        #expect(found.button.width >= 100 * textSize.scale, "\(found.button)")
    }
}
