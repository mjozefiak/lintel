import Foundation
import Testing

@testable import LintelApp

/// What the privacy page says in its row "what can leave" for the address of a web page you open (claim
/// `privacy-external-links`, LIN-117): the links of the About window go to Lintel's website and to the GitHub
/// repository, and the web addresses that the app's code contains are exactly the ones the page names (Lintel's
/// website, GitHub, Claude's setup documentation; plus the addresses of the user's own Mac, see `expected`). The links of the notes-provider banners are in
/// `ProviderLinksPrivacyTests`. A new web address in `Sources` fails the scan, `http://` ones too: add it to the page
/// row first.
@Suite struct ExternalLinksPrivacyTests {
    private static var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test func theAboutWindowLinksToTheWebsiteAndTheRepositoryOnly() throws {
        #expect(AboutInfo.websiteURL?.absoluteString == "https://lintelapp.com")
        #expect(AboutInfo.sourceURL?.absoluteString == "https://github.com/mjozefiak/lintel")
        // The view builds each `Link` from one of these two constants and has no other link.
        let source = try String(
            contentsOf: Self.root.appending(path: "Sources/LintelApp/About/AboutWindowController.swift"),
            encoding: .utf8)
        #expect(source.components(separatedBy: "Link(destination:").count - 1 == 2)
        let bound = source.matches(of: /if let url = (AboutInfo\.\w+) \{\s*Link\(destination: url\)/).map {
            String($0.1)
        }
        #expect(bound == ["AboutInfo.websiteURL", "AboutInfo.sourceURL"])
    }

    @Test func theCodeContainsNoWebAddressBesidesTheOnesThePageNames() throws {
        let sources = Self.root.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [String: [String]] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            let relative = String(file.path.dropFirst(Self.root.path.count + 1))
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                // Comments may name an address; only code can open one.
                guard !line.drop(while: \.isWhitespace).hasPrefix("//") else { continue }
                for match in line.matches(
                    of: /https?:\/\/[A-Za-z0-9][A-Za-z0-9.\-]*(?::[0-9]+)?(?:\/[A-Za-z0-9._\-\/]*)?/)
                {
                    found[relative, default: []].append(String(line[match.range]))
                }
            }
        }
        let expected: [String: [String]] = [
            // The links the page row names.
            "Sources/LintelApp/About/AboutWindowController.swift": [
                "https://lintelapp.com", "https://github.com/mjozefiak/lintel",
            ],
            "Sources/MeetingsPlugin/Notes/ProviderChoiceModel.swift": [
                "https://github.com/mjozefiak/lintel/releases", "https://code.claude.com/docs/en/setup",
            ],
            // Not opened as a page: the update feed that a QA run points the updater at (row "list of updates" of the
            // page), and the sample link of the QA clipboard seed.
            "Sources/LintelApp/QA/QAUpdateChecker.swift": ["https://lintelapp.com/appcast.xml"],
            "Sources/ClipboardPlugin/ClipboardQASeed.swift": ["https://example.com/lintel/release-notes"],
            // Plain `http://` appears only for the loopback of this Mac (the local model servers of dictation: the
            // addresses the probe tries, and the example in the settings field and in the gallery). Nothing leaves
            // the Mac through them; any other `http://` address is new and fails the scan.
            "Sources/LintelSpeech/Loopback/EndpointProbe.swift": [
                "http://127.0.0.1:11434", "http://127.0.0.1:1234", "http://127.0.0.1:9931",
            ],
            "Sources/DictationPlugin/DictationSettingsPane.swift": ["http://127.0.0.1:11434"],
            "Sources/DictationPlugin/DictationPlugin+Gallery.swift": ["http://127.0.0.1:11434"],
        ]
        #expect(found == expected)
    }
}
