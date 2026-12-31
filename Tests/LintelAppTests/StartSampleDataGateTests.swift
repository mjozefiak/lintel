import Foundation
import Testing

/// Start's sample data (`--qa-setting plugins.notes.qaStart…`, `docs/qa.md`) is invented, and nobody who uses Lintel
/// may ever see it: everything that makes, asks for or labels it is inside `#if DEBUG`. The sources are scanned
/// because the tests run in a DEBUG configuration and cannot tell the two builds apart (LIN-146).
@Suite struct StartSampleDataGateTests {
    private static let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources")

    /// The sample sources, their label, the flags that draw it and the setting that asks for them.
    private static var names: Regex<Substring> {
        /NotesQAStart\w*|StartSampleDataLabel|showsSampleData|showsStartSampleData|qaStart\w*/
    }

    /// The lines of `source` with such a name that a release build compiles. A comment compiles to nothing, and the
    /// key's constant alone reads nothing.
    static func shippedLines(_ source: String) -> [String] {
        func named(_ lines: [String]) -> [String] {
            lines.filter {
                !$0.hasPrefix("//") && $0.contains(names)
                    && $0.wholeMatch(of: /static let qaStart\w* = "qaStart\w*"/) == nil
            }
        }
        var shipped = named(source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        for line in named(ReleaseGateTests.debugOnlyLines(source)) {
            if let index = shipped.firstIndex(of: line) { shipped.remove(at: index) }
        }
        return shipped
    }

    @Test func theScannerSeesEveryBranchOfACondition() {
        let source = """
            #if DEBUG
            host.showsSampleData = true
            #if os(macOS)
            let a = NotesQAStartNumbers.mockup
            #else
            let b = NotesQAStartActions()
            #endif
            #else
            StartSampleDataLabel()
            #endif
            /// Says so (`StartSampleDataLabel`).
            static let qaStartActions = "qaStartActions"
            context.settings.string(NotesSettingsKey.qaStartActions)
            #if os(macOS)
            if showsStartSampleData {}
            #endif
            """
        #expect(
            Self.shippedLines(source) == [
                "StartSampleDataLabel()", "context.settings.string(NotesSettingsKey.qaStartActions)",
                "if showsStartSampleData {}",
            ])
    }

    @Test func noShippedLineReachesStartsSampleData() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
        var mentions = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains(Self.names) else { continue }
            mentions += source.matches(of: Self.names).count
            #expect(Self.shippedLines(source) == [], "\(file.lastPathComponent) ships sample data of Start")
            // The scanner reads a condition from the whole line: a comment after one would hide what follows.
            for line in source.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
            where line.hasPrefix("#else") || line.hasPrefix("#endif") {
                #expect(line == "#else" || line == "#endif", "\(file.lastPathComponent): \(line)")
            }
        }
        // Not a scan of nothing.
        #expect(mentions >= 10)
    }
}
