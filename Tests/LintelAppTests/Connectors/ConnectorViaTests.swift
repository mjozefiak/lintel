import Foundation
import LintelKit
import Testing

@testable import LintelApp
@testable import LintelConnectors
@testable import NotesPlugin

/// The line of an action card that says how it goes is the connector's own sentence. The card scenes of the design
/// gallery are in a target that does not see the connectors, so their copies are compared here.
@MainActor
@Suite struct ConnectorViaTests {
    /// The gallery's Jira card has the fields the connector gives: it once showed a type and an assignee to pick.
    @Test func theJiraCardScenesHaveTheConnectorsFields() {
        let network = ConnectorNetwork(
            keychain: InMemoryKeychainClient(), admitted: [], makeTransport: { _ in JiraDemoServer(mode: .ok) },
            openBrowser: { _ in false }, signsIn: false)
        let connector = JiraConnector(
            environment: ConnectorEnvironment(
                mail: QAMailComposer(), calendar: QACalendarStore(),
                invitations: InvitationFolder(root: FileManager.default.temporaryDirectory), network: network))
        let specs = connector.fieldSpecs(for: .native(.task))
        let scene = ActionsFixtures.jiraFields(title: "t", people: [], due: .empty, description: "d")
        #expect(scene.map(\.id) == specs.map(\.id))
        #expect(scene.map(\.type) == specs.map(\.type))
        #expect(scene.map(\.isRequired) == specs.map(\.isRequired))
        #expect(
            scene.map { field in
                if case .verbatim(let label) = field.label { label } else { "" }
            }
                == specs.map { spec in
                    if case .localized(let label) = spec.label { String(localized: label) } else { "" }
                })
    }

    private static let descriptors = [
        GoogleConnector.descriptor, LinearConnector.descriptor, JiraConnector.descriptor,
        CalendarOnThisMacConnector.descriptor,
    ]

    @Test func theCardScenesSayWhatTheConnectorsSay() throws {
        #expect(Set(ActionsFixtures.connectorVias.keys) == Set(Self.descriptors.map(\.id.rawValue)))
        for descriptor in Self.descriptors {
            let scene = try #require(ActionsFixtures.connectorVias[descriptor.id.rawValue])
            #expect(scene.via.key == descriptor.copy.via.key)
            #expect(String(localized: scene.via) == String(localized: descriptor.copy.via))
            #expect(scene.ownTask?.key == descriptor.copy.viaOwnTask?.key)
            #expect(
                scene.ownTask.map { String(localized: $0) }
                    == descriptor.copy.viaOwnTask.map { String(localized: $0) })
        }
    }
}
