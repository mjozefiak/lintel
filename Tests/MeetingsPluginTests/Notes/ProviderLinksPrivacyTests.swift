import Foundation
import LintelKit
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// What the privacy page says in its row "what can leave" for the address of a web page you open (claim
/// `privacy-external-links`, LIN-117): the links of the notes-provider banners open exactly the Claude setup page and the
/// Lintel releases page, nothing else, and open nothing by themselves. The page names the places (Lintel's website,
/// GitHub, Claude's setup documentation), not the full addresses; these are the addresses behind the names.
@MainActor
@Suite struct ProviderLinksPrivacyTests {
    private func rig() throws -> ProviderChoiceRig {
        let notes = try NotesServiceRig(settings: ["plugins.meetings.notesEnabled": .bool(true)])
        return ProviderChoiceRig(settings: notes.settings, service: notes.service)
    }

    @Test func theAddressesAreTheClaudeSetupPageAndTheLintelReleasesPage() {
        #expect(ProviderChoiceModel.installURL?.absoluteString == "https://code.claude.com/docs/en/setup")
        #expect(ProviderChoiceModel.releasesURL?.absoluteString == "https://github.com/mjozefiak/lintel/releases")
    }

    @Test func openingTheInstallPageOpensThatAddressOnce() throws {
        let choice = try rig()
        #expect(choice.urls.withLock { $0 }.isEmpty, "nothing is opened by itself")
        choice.model.openInstallPage()
        #expect(choice.urls.withLock { $0.map(\.absoluteString) } == ["https://code.claude.com/docs/en/setup"])
    }

    @Test func theBannerButtonsOpenOnlyThoseTwoAddresses() async throws {
        let choice = try rig()
        let actions = choice.model.bannerActions
        await actions.install()
        await actions.update()
        await actions.updateLintel()
        #expect(
            choice.urls.withLock { $0.map(\.absoluteString) } == [
                "https://code.claude.com/docs/en/setup",
                "https://code.claude.com/docs/en/setup",
                "https://github.com/mjozefiak/lintel/releases",
            ])
    }
}
