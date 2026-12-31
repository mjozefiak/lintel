import LintelKit

/// The apps Lintel can act in. The only place that names a connector's type.
public struct ConnectorRegistry: Sendable {
    public static let all: [any Connector.Type] = [
        MailDraftConnector.self,
        CalendarOnThisMacConnector.self,
    ]

    /// The networked apps, offered in a trial build only: a release does not know them until they work live. One line
    /// each. Linear is also offered as an ordinary app once it is released (`LinearRelease`).
    public static let trial: [any TrialConnector.Type] = [
        LinearConnector.self,
        GoogleConnector.self,
        JiraConnector.self,
    ]

    /// In the order of `all`, then `trial`.
    public let connectors: [any Connector]
    /// What the connectors were made with; `nil` for a registry of given connectors.
    public let environment: ConnectorEnvironment?

    public init(environment: ConnectorEnvironment, includesTrialApps: Bool = false) {
        var types: [any Connector.Type] = Self.all
        if includesTrialApps {
            types += Self.trial
        } else if case .released = environment.network.linear {
            types.append(LinearConnector.self)
        }
        connectors = types.map { $0.init(environment: environment) }
        self.environment = environment
    }

    public init(_ connectors: [any Connector], environment: ConnectorEnvironment? = nil) {
        self.connectors = connectors
        self.environment = environment
    }

    /// The trial apps among the connectors, for the "Trial connections" page. A released Linear is none: it is an
    /// ordinary app, and the page does not come up for it.
    public var trialApps: [any TrialConnector] {
        if case .released = environment?.network.linear { return [] }
        return connectors.compactMap { $0 as? any TrialConnector }
    }

    public subscript(_ id: ConnectorID) -> (any Connector)? {
        connectors.first { type(of: $0).descriptor.id == id }
    }
}
