import Foundation
import Testing

/// A test never shows a window on a screen and never takes the keyboard from another app, so it orders windows in
/// and makes them key only through `LintelTestWindows`. This reads the test sources. It cannot see what app code
/// does: a test gives that its windows through the `makeWindow` parameters and the like.
@Suite struct TestWindowSourceTests {
    /// May call AppKit's own ordering, and why.
    private static let ownOrdering = [
        "LintelAppTests/Support/OffScreenShellWindow.swift": "the app's window class, kept off screen"
    ]

    /// May take the real keyboard (off every screen), and why.
    private static let realKeyboard = [
        "NotesPluginTests/Actions/ActionsHiddenKeysTests.swift": "NSApplication.sendEvent and NSApp.keyWindow",
        "NotesPluginTests/Actions/ActionsFullWindowTests.swift": "NSApplication.sendEvent",
        "NotesPluginTests/Actions/ActionsTabDigitTests.swift": "a digit counts only in NSApp.keyWindow",
        "NotesPluginTests/Actions/ActionsTabDateFocusTests.swift": "a digit counts only in NSApp.keyWindow",
    ]

    private static var ordering: Regex<Substring> {
        /\.(?:orderFront\w*|orderWindow|makeKey\w*|beginSheet\w*|runModal)\(|\.order\(\.(?:above|below)|NSApp(?:lication\.shared)?\.activate\(/
    }

    private static var takingKeyboard: Regex<Substring> { /\.takesRealKeyboard\s*=[^=]/ }

    /// Every match of the patterns has one of these. A line is looked at with a regex only then: over every line of
    /// every test source a regex takes about a minute.
    private static let orderingWords = ["order", "makeKey", "beginSheet", "runModal", "activate"]

    private static func orders(_ line: String) -> Bool {
        orderingWords.contains { line.range(of: $0) != nil } && line.contains(ordering)
    }

    private static func takesKeyboard(_ line: String) -> Bool {
        line.range(of: "takesRealKeyboard") != nil && line.contains(takingKeyboard)
    }

    /// The lines of every test source outside `LintelTestWindows` that are not comments, by path under `Tests/`.
    private func sources() throws -> [String: [String]] {
        let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let enumerator = try #require(FileManager.default.enumerator(atPath: tests.path))
        var result: [String: [String]] = [:]
        for case let path as String in enumerator
        where path.hasSuffix(".swift") && !path.hasPrefix("LintelTestWindows/") {
            let text = try String(contentsOf: tests.appending(path: path), encoding: .utf8)
            result[path] = text.split(separator: "\n").map(String.init)
                .filter { !$0.drop(while: \.isWhitespace).hasPrefix("//") }
        }
        return result
    }

    @Test func onlyTheHelperOrdersWindowsInAndMakesThemKey() throws {
        let sources = try sources()
        #expect(sources.count > 100, "the scan found the test sources")
        for (path, lines) in sources where Self.ownOrdering[path] == nil {
            for line in lines where Self.orders(line) {
                Issue.record("\(path) uses LintelTestWindows for this: \(line)")
            }
        }
    }

    @Test func onlyTheListedTestsTakeTheRealKeyboard() throws {
        let taking = try sources().filter { $0.value.contains(where: Self.takesKeyboard) }
        #expect(Set(taking.keys) == Set(Self.realKeyboard.keys))
    }

    /// The patterns still find what they look for. The samples are cut so the scan does not find them here.
    @Test func thePatternsSeeTheCalls() {
        let calls = [
            "window.orderFront" + "Regardless()", "panel.makeKey" + "AndOrderFront(nil)", "window.makeKey" + "()",
            "NSApp.activate" + "()", "NSApplication.shared.activate" + "()", "parent.beginSheet" + "(window)",
            "window.order" + "(.above, relativeTo: 0)",
        ]
        for call in calls { #expect(Self.orders(call), "\(call)") }
        #expect(!Self.orders("orderFront: { _ in }"))
        #expect(Self.takesKeyboard("panel.takesRealKeyboard" + " = true"))
    }
}
