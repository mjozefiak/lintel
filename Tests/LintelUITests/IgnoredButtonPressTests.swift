import Foundation
import Testing

/// `SidebarRowAccessibilityTests` says why: `.accessibilityElement(children: .ignore)` leaves a button without its
/// press. This scan looks at each such element in the app and in the shared views on its own, so that a file may
/// hold both buttons and ignored elements that are not buttons. It reads the code as `swift format` writes it: the
/// modifiers of an expression share its indentation, or sit one step under it.
@Suite struct IgnoredButtonPressTests {
    private static let ignore = ".accessibilityElement(children: .ignore)"

    private struct Element {
        /// The line of the ignoring modifier, from 1.
        var line: Int
        /// The modifiers are on a `Button`.
        var isButton: Bool
        /// A `Button` is written inside the expression they are on.
        var holdsButtons: Bool
        /// The modifiers after the ignoring one.
        var modifiers: String

        var lacksPress: Bool {
            let press = modifiers.contains(/\.accessibilityAction\s*\{/)
            if isButton { return !press }
            return holdsButtons && !press && !modifiers.contains(".accessibilityActions {")
        }
    }

    private static func elements(in source: String) -> [Element] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        /// A line that goes on with the expression above it rather than starting one.
        func continues(_ line: String) -> Bool {
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || [".", "}", ")", "//"].contains { text.hasPrefix($0) }
        }
        return lines.indices.compactMap { index in
            guard lines[index].trimmingCharacters(in: .whitespaces) == ignore else { return nil }
            let level = indent(lines[index])
            var head = index
            while head > 0 {
                head -= 1
                let line = lines[head]
                if continues(line) || indent(line) > level { continue }
                break
            }
            var end = index + 1
            while end < lines.count {
                let deeper = indent(lines[end]) > level
                guard deeper || (indent(lines[end]) == level && continues(lines[end])) else { break }
                end += 1
            }
            let expression = lines[head..<index].joined(separator: "\n")
            return Element(
                line: index + 1,
                isButton: lines[head].trimmingCharacters(in: .whitespaces).contains(/^(return\s+)?Button\s*[({]/),
                holdsButtons: expression.contains(/\bButton\s*[({]/),
                modifiers: lines[index..<end].joined(separator: "\n"))
        }
    }

    @Test("every button the app hides behind a new element keeps its press")
    func everyIgnoredButtonKeepsThePress() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var buttons: Set<String> = []
        var missing: [String] = []
        for folder in ["Sources/LintelApp", "Sources/LintelUI"] {
            let base = root.appending(path: folder, directoryHint: .isDirectory)
            let names = try FileManager.default.subpathsOfDirectory(atPath: base.path).filter { $0.hasSuffix(".swift") }
            for name in names {
                let source = try String(contentsOf: base.appending(path: name), encoding: .utf8)
                for element in Self.elements(in: source) {
                    if element.isButton { buttons.insert(URL(filePath: name).lastPathComponent) }
                    if element.lacksPress { missing.append("\(folder)/\(name):\(element.line)") }
                }
            }
        }
        #expect(missing.isEmpty, "no press action: \(missing.sorted())")
        // The scan reads what it is meant to read.
        #expect(buttons.isSuperset(of: ["SettingsSidebar.swift", "SidebarRow.swift", "OnboardingGoalPage.swift"]))
    }

    @Test func theScanTellsAButtonFromOtherElements() {
        let button = """
            Button(action: action) {
                Text(title)
            }
            .buttonStyle(.plain)
            \(Self.ignore)
            .accessibilityAddTraits(.isButton)
            """
        #expect(Self.elements(in: button).map(\.lacksPress) == [true])
        #expect(Self.elements(in: button + "\n.accessibilityAction { action() }").map(\.lacksPress) == [false])
        // A named action is not the press.
        #expect(Self.elements(in: button + "\n.accessibilityAction(named: name) { }").map(\.lacksPress) == [true])

        let text = """
            HStack {
                Text(title)
            }
            \(Self.ignore)
            .accessibilityAddTraits(.isStaticText)
            Button("Retry") { retry() }
            """
        #expect(Self.elements(in: text).map(\.lacksPress) == [false])

        let container = """
            HStack {
                Button("Stop") { stop() }
            }
            \(Self.ignore)
            """
        #expect(Self.elements(in: container).map(\.lacksPress) == [true])
        #expect(Self.elements(in: container + "\n.accessibilityActions { }").map(\.lacksPress) == [false])
    }
}
