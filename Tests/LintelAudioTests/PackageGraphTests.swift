import Foundation
import Testing

/// `LintelAudio` sits under the plugins, so it depends on `LintelKit` and `LintelPersistence` only and never on
/// a plugin, `LintelSpeech`, `LintelUI`, `LintelProviders` or `LintelApp`. The SwiftPM graph is the enforcement;
/// this reads `Package.swift` and the sources so a dependency added by mistake fails a test.
@Suite struct PackageGraphTests {
    private static let allowedImports: Set<String> = [
        "CryptoKit", "Foundation", "LintelKit", "LintelPersistence", "Synchronization",
    ]
    private static let forbiddenTargets = [
        "LintelCore", "LintelUI", "LintelSpeech", "LintelProviders", "LintelConnectors", "LintelApp",
        "AppsPlugin", "FilesPlugin", "ClipboardPlugin", "DictationPlugin", "MeetingsPlugin",
        "NotesPlugin", "WindowsPlugin", "VoiceNotesPlugin",
    ]

    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func targetDeclaration(named name: String) throws -> String {
        let manifest = try String(contentsOf: root.appending(path: "Package.swift"), encoding: .utf8)
        let start = try #require(manifest.range(of: ".target(\n            name: \"\(name)\""))
        let rest = manifest[start.upperBound...]
        let end = rest.range(of: "\n        ),")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    @Test func lintelAudioDependsOnlyOnKitAndPersistence() throws {
        let target = try targetDeclaration(named: "LintelAudio")
        #expect(target.contains("dependencies: [\"LintelKit\", \"LintelPersistence\"]"))
        for name in Self.forbiddenTargets {
            #expect(!target.contains("\"\(name)\""), "LintelAudio must not depend on \(name)")
        }
        #expect(!target.contains(".product("), "LintelAudio takes no package dependency")
    }

    @Test func meetingsPluginDependsOnLintelAudio() throws {
        let target = try targetDeclaration(named: "MeetingsPlugin")
        #expect(target.contains("\"LintelAudio\""))
    }

    @Test func everySourceFileImportsOnlyAllowedModules() throws {
        let folder = root.appending(path: "Sources/LintelAudio", directoryHint: .isDirectory)
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n") {
                let words = line.split(separator: " ")
                guard let index = words.firstIndex(of: "import"), index + 1 < words.count else { continue }
                guard words[..<index].allSatisfy({ $0.hasPrefix("@") || $0 == "public" }) else { continue }
                let module = String(words[index + 1].split(separator: ".").first ?? "")
                #expect(Self.allowedImports.contains(module), "\(file.lastPathComponent) imports \(module)")
            }
        }
    }
}
