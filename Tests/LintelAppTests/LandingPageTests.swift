import Foundation
import Testing

/// The old address of the website only sends visitors on, like the "Check the page" step of
/// `.github/workflows/pages.yml` says: no script, a link for a browser that does not follow, both languages.
@Suite struct LandingPageTests {
    @Test func theOldAddressSendsVisitorsToTheWebsite() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appending(path: "docs/index.html"), encoding: .utf8)
        #expect(page.contains(#"<meta http-equiv="refresh" content="0; url=https://lintelapp.com/">"#))
        #expect(page.contains(#"<link rel="canonical" href="https://lintelapp.com/">"#))
        #expect(page.components(separatedBy: #"<a href="https://lintelapp.com/">"#).count == 3)
        #expect(page.contains(#"<p lang="pl">"#))
        #expect(!page.contains("<script"))
    }
}
