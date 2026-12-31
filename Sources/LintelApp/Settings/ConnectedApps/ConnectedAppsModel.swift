import LintelConnectors
import LintelKit
import Observation

/// What the "Connected apps" card draws: the calendar of this Mac and the apps with an account. One per app run.
@Observable
final class ConnectedAppsModel {
    /// Today Linear, where this build has it; a released Lintel has it once the release switch is on.
    let accounts: [ConnectedAccountScreen]
    /// `nil` until it is read.
    private(set) var calendar: CalendarAccess?

    @ObservationIgnored private let calendarAccess: @MainActor () async -> CalendarAccess?

    /// - Parameter calendar: what the card shows before the first read (the design gallery, which reads nothing).
    init(
        accounts: [ConnectedAccountScreen], calendar: CalendarAccess? = nil,
        calendarAccess: @escaping @MainActor () async -> CalendarAccess?
    ) {
        self.calendar = calendar
        self.accounts = accounts
        self.calendarAccess = calendarAccess
    }

    /// `nil` without the shell's connectors (tests): there is no card then.
    static func make(connectors: any ActionConnectors) -> ConnectedAppsModel? {
        guard let hub = connectors as? ConnectorHub else { return nil }
        let linear = LinearAccountModel.make(connectors: hub).map {
            ConnectedAccountScreen(connectorID: LinearConnector.descriptor.id, account: $0, copy: .linear)
        }
        return ConnectedAppsModel(
            accounts: [linear].compactMap(\.self),
            // Never asks the user.
            calendarAccess: { await hub.registry.environment?.calendar.access() })
    }

    /// Whether the card has a row with an account for this connector (`WorkspaceRoute.showConnectedApp`).
    func shows(_ connector: String) -> Bool {
        accounts.contains { $0.connectorID.rawValue == connector }
    }

    func readCalendar() async {
        calendar = await calendarAccess()
    }
}
