import Foundation
import Testing

@testable import LintelApp

/// What the privacy page says in its row "what can leave" for the address of a web page you open (claim
/// `privacy-external-links`, LIN-117): the links of the About window go to Lintel's website and to the GitHub
/// repository, and the web addresses that the app's code contains are exactly the ones the page names (Lintel's
/// website, GitHub, Claude's setup documentation; plus the addresses of the user's own Mac, see `expected`). The links
/// of the notes-provider banners are in `ProviderLinksPrivacyTests`. A new web address in `Sources` fails the scan,
/// `http://` ones too: add it to the page row first.
///
/// The target builds with `.defaultIsolation(MainActor.self)`, so a suite is on the main actor unless it says
/// `nonisolated`, and `.ownThread` only moves a suite that does. This one does: the scan runs on the thread of the
/// trait, and `theCodeContainsNoWebAddressBesidesTheOnesThePageNames` checks it.
@Suite(.ownThread) nonisolated struct ExternalLinksPrivacyTests {
    private static var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every Swift file of `Sources` (path from the root of the repository, text), read once for the run, on the thread
    /// of whichever suite with `.ownThread` asks first (this one or `UserTextLinksPrivacyTests`), not on the main actor.
    static let sources: Result<[String: String], any Error> = Result {
        let directory = root.appending(path: "Sources")
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var texts: [String: String] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            texts[String(file.path.dropFirst(root.path.count + 1))] = try String(contentsOf: file, encoding: .utf8)
        }
        return texts
    }

    /// The web addresses in the code (not in comments), per file, found once and shared by the tests.
    private static let addresses: Result<[String: [String]], any Error> = Result {
        var found: [String: [String]] = [:]
        for (relative, text) in try sources.get() {
            for line in text.split(separator: "\n") {
                // Comments may name an address; only code can open one. Every address holds "http".
                guard line.contains("http"), !line.drop(while: \.isWhitespace).hasPrefix("//") else { continue }
                for match in line.matches(
                    of: /https?:\/\/[A-Za-z0-9][A-Za-z0-9.\-]*(?::[0-9]+)?(?:\/[A-Za-z0-9._\-\/]*)?/)
                {
                    found[relative, default: []].append(String(line[match.range]))
                }
            }
        }
        return found
    }

    @Test func theAboutWindowLinksToTheWebsiteAndTheRepositoryOnly() async throws {
        let (website, repository) = await MainActor.run { (AboutInfo.websiteURL, AboutInfo.sourceURL) }
        #expect(website?.absoluteString == "https://lintelapp.com")
        #expect(repository?.absoluteString == "https://github.com/mjozefiak/lintel")
        // The view builds each `Link` from one of these two constants and has no other link.
        let source = try #require(try Self.sources.get()["Sources/LintelApp/About/AboutWindowController.swift"])
        #expect(source.components(separatedBy: "Link(destination:").count - 1 == 2)
        let bound = source.matches(of: /if let url = (AboutInfo\.\w+) \{\s*Link\(destination: url\)/).map {
            String($0.1)
        }
        #expect(bound == ["AboutInfo.websiteURL", "AboutInfo.sourceURL"])
    }

    @Test func theCodeContainsNoWebAddressBesidesTheOnesThePageNames() throws {
        #expect(OwnThreadTrait.isCurrent)
        let found = try Self.addresses.get()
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
            // Fictional sample data of the design gallery, in files that are wholly `#if DEBUG`: it is drawn in a field
            // or a row and never opened. The two plain `http://` ones are the refused addresses of the "insecure"
            // states.
            "Sources/LintelApp/QA/Gallery/ConnectedAppsGalleryScenes.swift": [
                "https://hooks.example/", "https://hooks.example/",
            ],
            "Sources/LintelApp/QA/Gallery/ConnectedAppsSheetGalleryScenes.swift": [
                "http://brightline.atlassian.net", "https://hooks.example/abc", "http://hooks.example/abc",
                "https://hooks.example/",
            ],
            "Sources/MeetingsPlugin/UI/MeetingActionsSettingsGallery.swift": ["http://127.0.0.1:11434"],
        ]
        #expect(found == expected)
    }
}
