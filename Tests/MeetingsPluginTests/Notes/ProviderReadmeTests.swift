import Foundation
import Testing

@testable import MeetingsPlugin

/// While the app offers an external provider, the README must say where the text goes and must not promise that
/// there is no other network traffic. The website is checked in its own repository.
@Suite struct ProviderReadmeTests {
    @Test func theReadmeSaysThatTextCanGoToTheProvider() throws {
        guard !MeetingsSettings.knownProviders.isEmpty else { return }
        let readme = try String(contentsOf: TestPaths.repoRoot.appending(path: "README.md"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for provider in MeetingsSettings.knownProviders {
            #expect(readme.contains(provider.recipient), "\(provider.recipient)")
        }
        #expect(!readme.localizedCaseInsensitiveContains("no other network traffic"))
    }
}
