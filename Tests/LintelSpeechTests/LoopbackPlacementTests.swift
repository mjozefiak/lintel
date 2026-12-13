import Foundation
import Testing

/// Spec `2026-12-09-post-meeting-actions`, step 1.0: the loopback client lives in `LintelSpeech/Loopback/`, so a
/// plugin can use it without importing another one. `DictationPlugin` only uses it: this reads the sources so
/// that a copy of one of the moved types cannot come back there.
@Suite struct LoopbackPlacementTests {
    private static let files = ["LoopbackPolicy", "LoopbackTransport", "EndpointProbe"]
    private static let types = [
        "LoopbackPolicy", "LoopbackTransport", "HTTPTransport", "TransportError", "EndpointProbe", "LLMEndpoint",
    ]

    private func sources(_ folder: String) throws -> [URL] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: folder, directoryHint: .isDirectory)
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// The moved types that `source` declares (a mention, a use, a comment or a string is not a declaration).
    private func declarations(in source: String) throws -> [String] {
        let text = Self.withoutCommentsAndStrings(source)
        return try Self.types.filter { type in
            let declaration = try Regex("\\b(class|struct|enum|protocol|actor|typealias)\\s+\(type)\\b")
            return text.contains(declaration)
        }
    }

    /// `text` with comments and string literals blanked, so a type name inside one is not read as a declaration.
    private static func withoutCommentsAndStrings(_ text: String) -> String {
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            let rest = text[index...]
            if rest.hasPrefix("//") {
                index = rest.firstIndex(of: "\n") ?? text.endIndex
                output.append(" ")
            } else if rest.hasPrefix("/*") {
                var depth = 1
                index = text.index(index, offsetBy: 2)
                while index < text.endIndex, depth > 0 {
                    let inner = text[index...]
                    if inner.hasPrefix("/*") {
                        depth += 1
                        index = text.index(index, offsetBy: 2)
                    } else if inner.hasPrefix("*/") {
                        depth -= 1
                        index = text.index(index, offsetBy: 2)
                    } else {
                        index = text.index(after: index)
                    }
                }
                output.append(" ")
            } else if let end = stringLiteralEnd(in: text, at: index) {
                index = end
                output.append(" ")
            } else {
                output.append(text[index])
                index = text.index(after: index)
            }
        }
        return output
    }

    /// Where the string literal that starts at `start` ends, or `nil` when none starts there.
    private static func stringLiteralEnd(in text: String, at start: String.Index) -> String.Index? {
        var hashes = 0
        var index = start
        while index < text.endIndex, text[index] == "#" {
            hashes += 1
            index = text.index(after: index)
        }
        guard index < text.endIndex, text[index] == "\"" else { return nil }
        let delimiter = String(repeating: "\"", count: text[index...].hasPrefix("\"\"\"") ? 3 : 1)
        let terminator = delimiter + String(repeating: "#", count: hashes)
        index = text.index(index, offsetBy: delimiter.count, limitedBy: text.endIndex) ?? text.endIndex
        while index < text.endIndex, !text[index...].hasPrefix(terminator) {
            if hashes == 0, text[index] == "\\" { index = text.index(after: index) }
            if index < text.endIndex { index = text.index(after: index) }
        }
        guard index < text.endIndex else { return text.endIndex }
        return text.index(index, offsetBy: terminator.count, limitedBy: text.endIndex) ?? text.endIndex
    }

    @Test func theMovedFilesAreInLintelSpeech() throws {
        let folderSources = try sources("Sources/LintelSpeech/Loopback")
        let names = folderSources.map { $0.deletingPathExtension().lastPathComponent }
        #expect(Set(Self.files).isSubset(of: Set(names)))
        let declared = try folderSources.flatMap {
            try declarations(in: String(contentsOf: $0, encoding: .utf8))
        }
        #expect(Set(Self.types).isSubset(of: Set(declared)))
    }

    @Test func aDeclarationInACommentOrStringIsNotOne() throws {
        let source = """
            // struct LoopbackPolicy
            /* class HTTPTransport */
            let a = "enum EndpointProbe"
            let b = #"struct LLMEndpoint"#
            """
        #expect(try declarations(in: source).isEmpty)
    }

    @Test func noneOfThemIsLeftInDictationPlugin() throws {
        let files = try sources("Sources/DictationPlugin")
        #expect(!files.isEmpty)
        for file in files {
            #expect(!Self.files.contains(file.deletingPathExtension().lastPathComponent), "\(file.lastPathComponent)")
            let declared = try declarations(in: String(contentsOf: file, encoding: .utf8))
            #expect(declared.isEmpty, "\(file.lastPathComponent) declares \(declared)")
        }
    }
}
