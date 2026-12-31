import AppKit
import SwiftUI
import Testing

@testable import LintelUI

@MainActor
struct LineFieldTests {
    private final class Log {
        var submitted = 0
        var text = "https://p"
    }

    private func fields(_ view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
    }

    private func hosted(_ log: Log, size: CGFloat) throws -> (NSWindow, NSTextField) {
        let view = LintelLineField("", text: Binding(get: { log.text }, set: { log.text = $0 }))
            .textFieldStyle(.plain).font(.system(size: size)).onSubmit { log.submitted += 1 }
        let host = NSHostingView(rootView: view.frame(width: 200))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 60)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, try #require(fields(host).first))
    }

    @Test("the field is as tall as AppKit needs for its letters", arguments: [11, 13, 15, 15.6] as [CGFloat])
    func nothingIsCut(_ size: CGFloat) throws {
        let (_, field) = try hosted(Log(), size: size)
        #expect(field.frame.height >= field.cell?.cellSize.height ?? .infinity)
    }

    @Test("Return submits, and a pasted line break becomes a space")
    func staysOneLine() throws {
        let log = Log()
        let (window, field) = try hosted(log, size: 13)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: log.text.count, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(log.submitted == 1)
        #expect(log.text == "https://p")
        editor.insertText(
            "\nsecond", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        #expect(!log.text.contains("\n"), "\(log.text.debugDescription)")
        #expect(log.text.hasSuffix("second"))
    }
}
