#if DEBUG
import Foundation
import LintelConnectors
import LintelKit

/// DEBUG-only: the real hub and connectors over a mail app and a calendar that exist only in memory, so a QA run never
/// opens the tester's mail app, adds an event or brings up a permission question.
nonisolated enum QAConnectorHub {
    static func make(
        dataRoot: URL, keychain: any KeychainClient = InMemoryKeychainClient(), includesTrialApps: Bool = false,
        linear: LinearDemo.Mode? = nil, jira: JiraDemo.Mode? = nil, google: GoogleDemo.Mode? = nil
    ) -> ConnectorHub {
        let invitations = InvitationFolder(
            root: dataRoot.appending(path: "invitations", directoryHint: .isDirectory))
        // A data root that is used again still has the files of the run before.
        Task { await invitations.resumeDeletions() }
        // A pretend app keeps its invented connection in memory, never in the run's own Keychain. One per run.
        let network: ConnectorNetwork =
            if let google {
                GoogleDemo.network(keychain: InMemoryKeychainClient(), mode: google)
            } else if let linear {
                LinearDemo.network(keychain: InMemoryKeychainClient(), mode: linear)
            } else if let jira {
                JiraDemo.network(keychain: InMemoryKeychainClient(), mode: jira)
            } else {
                // A QA run reaches no app's server, whatever the trial admits.
                .offline(keychain: keychain)
            }
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(), invitations: invitations, network: network)
        if google != nil {
            GoogleDemo.connect(environment)
        } else if linear != nil {
            LinearDemo.connect(environment)
        } else if jira != nil {
            JiraDemo.connect(environment)
        }
        let pretends = linear != nil || jira != nil || google != nil
        return ConnectorHub(
            registry: ConnectorRegistry(environment: environment, includesTrialApps: includesTrialApps || pretends))
    }
}

nonisolated struct QAMailComposer: MailComposer {
    func open(_ mailto: URL) -> Bool { true }
    func compose(_ message: MailMessage, attachment: URL?) -> Bool { true }
}

nonisolated struct QACalendarStore: CalendarEventStore {
    func access() async -> CalendarAccess { .allowed }
    func requestAccess() async -> Bool { true }
    func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? { "qa-event" }
}
#endif
