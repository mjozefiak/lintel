#if DEBUG
import Foundation
import LintelConnectors
import LintelKit

/// DEBUG-only: the real hub and connectors over a mail app and a calendar that exist only in memory, so a QA run never
/// opens the tester's mail app, adds an event or brings up a permission question.
nonisolated enum QAConnectorHub {
    static func make(dataRoot: URL) -> ConnectorHub {
        let invitations = InvitationFolder(
            root: dataRoot.appending(path: "invitations", directoryHint: .isDirectory))
        // A data root that is used again still has the files of the run before.
        Task { await invitations.resumeDeletions() }
        return ConnectorHub(
            registry: ConnectorRegistry(
                environment: ConnectorEnvironment(
                    mail: QAMailComposer(), calendar: QACalendarStore(), invitations: invitations)))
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
