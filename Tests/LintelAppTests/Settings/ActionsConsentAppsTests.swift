import LintelConnectors
import Testing

/// The Claude consent for actions names, besides the connected apps, the ones whose names go into the request without
/// the user connecting anything (`ActionsClaudeConsent.Item.apps`: the mail app and Calendar on this Mac).
@Suite struct ActionsConsentAppsTests {
    @Test func theAppsSentWithoutConnectingAreTheOnesTheConsentNames() {
        let ids = ConnectorRegistry.all.compactMap { connector -> String? in
            switch connector.descriptor.auth {
            case .none, .systemPermission: connector.descriptor.id.rawValue
            default: nil
            }
        }
        #expect(ids == ["mail.draft", "calendar.mac"], "a new one: name it in the consent's list of what is sent")
    }
}
