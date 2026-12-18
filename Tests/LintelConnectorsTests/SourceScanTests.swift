import Foundation
import Testing

/// The rules of the target (spec `2026-12-09-post-meeting-actions`, "`LintelConnectors`"). These read the sources and
/// `Package.swift`, like the other targets' scans.
@Suite struct SourceScanTests {
    private static var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func sources() throws -> [(name: String, text: String)] {
        let dir = root.appending(path: "Sources/LintelConnectors", directoryHint: .isDirectory)
        let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    private func files(containing pattern: String) throws -> Set<String> {
        Set(
            try Self.sources().filter { $0.text.range(of: pattern, options: .regularExpression) != nil }
                .map(\.name))
    }

    @Test func theSourcesImportOnlyLintelKitAndSystemFrameworks() throws {
        let allowed: Set<String> = [
            "AppKit", "CryptoKit", "EventKit", "Foundation", "LintelKit", "Network", "Synchronization", "os",
        ]
        let files = try Self.sources()
        #expect(files.count > 5)
        for file in files {
            for match in file.text.matches(of: /(?m)^\s*(?:@\w+ |public )*import (?:\w+ )?(\w+)/) {
                #expect(allowed.contains(String(match.1)), "\(file.name) imports \(match.1)")
            }
        }
    }

    @Test func onlyTheAppAndTheTestsDependOnTheTarget() throws {
        let manifest = try String(contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        var dependents: Set<String> = []
        for declaration in manifest.components(separatedBy: "arget(\n").dropFirst() {
            let name = try #require(declaration.firstMatch(of: /name: "(\w+)"/)).1
            let rest = declaration.components(separatedBy: "\n        ),")[0]
            if name == "LintelConnectors" {
                #expect(rest.contains("dependencies: [\"LintelKit\"]"))
            } else if rest.contains("\"LintelConnectors\"") {
                dependents.insert(String(name))
            }
        }
        #expect(dependents == ["LintelApp", "LintelAppTests", "LintelConnectorsTests"])
    }

    @Test func onlyTheNamedFilesReachOutsideTheApp() throws {
        #expect(try files(containing: #"URLSession|URLRequest"#) == ["ConnectorTransport.swift"])
        #expect(try files(containing: #"NWConnection|NWListener"#) == ["LoopbackRedirectListener.swift"])
        #expect(try files(containing: #"CFNetwork|CFStream|\bsocket\("#).isEmpty)
        #expect(try files(containing: #"NSWorkspace"#) == ["MailComposer.swift", "OAuthPKCEClient.swift"])
        #expect(try files(containing: #"NSSharingService"#) == ["MailComposer.swift"])
        #expect(try files(containing: #"import EventKit|EKEventStore"#) == ["CalendarEventStore.swift"])
    }

    @Test func noTrapsOrForceUnwraps() throws {
        #expect(try files(containing: #"fatalError|preconditionFailure|try!|as!"#).isEmpty)
        #expect(try files(containing: #"[\w\)\]]!(?!=)"#).isEmpty)
    }

    @Test func theLoggerGetsOnlyIdsAndCodes() throws {
        #expect(try files(containing: #"Logger\(|logger\.|NSLog|\bprint\("#) == ["ConnectorLog.swift"])
        let log = try #require(try Self.sources().first { $0.name == "ConnectorLog.swift" }).text
        let values = log.matches(of: /\\\(([^)]*)\)/).map { String($0.1) }
        #expect(Set(values) == ["connector.id.rawValue, privacy: .public", "error.code, privacy: .public"])
    }
}
