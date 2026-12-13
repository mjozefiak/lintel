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

    /// The moved types that `text` declares (a mention or a use is not a declaration).
    private func declarations(in text: String) throws -> [String] {
        try Self.types.filter { type in
            let declaration = try Regex("\\b(class|struct|enum|protocol|actor|typealias)\\s+\(type)\\b")
            return text.contains(declaration)
        }
    }

    @Test func theMovedFilesAreInLintelSpeech() throws {
        let names = try sources("Sources/LintelSpeech/Loopback").map { $0.deletingPathExtension().lastPathComponent }
        #expect(Set(names) == Set(Self.files))
        let declared = try sources("Sources/LintelSpeech/Loopback").flatMap {
            try declarations(in: String(contentsOf: $0, encoding: .utf8))
        }
        #expect(Set(declared) == Set(Self.types))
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
