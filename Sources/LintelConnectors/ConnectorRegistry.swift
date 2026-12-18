import LintelKit

/// The apps Lintel can act in. The only place that names a connector's type.
public struct ConnectorRegistry: Sendable {
    public static let all: [any Connector.Type] = [
        MailDraftConnector.self,
        CalendarOnThisMacConnector.self,
    ]

    /// In the order of `all`.
    public let connectors: [any Connector]

    public init(environment: ConnectorEnvironment) {
        self.init(Self.all.map { $0.init(environment: environment) })
    }

    public init(_ connectors: [any Connector]) {
        self.connectors = connectors
    }

    public subscript(_ id: ConnectorID) -> (any Connector)? {
        connectors.first { type(of: $0).descriptor.id == id }
    }
}
