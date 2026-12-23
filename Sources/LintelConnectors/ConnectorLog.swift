import LintelKit
import os

/// The only logger of this target. It takes the connector's id and closed codes, never a value of a card, an address
/// or an error's text (`SourceScanTests`).
public enum ConnectorLog {
    private static let logger = Logger(subsystem: "com.lintelapp", category: "connectors")

    public static func executed(_ connector: ConnectorDescriptor) {
        logger.info("executed \(connector.id.rawValue, privacy: .public)")
    }

    public static func reverted(_ connector: ConnectorDescriptor) {
        logger.info("reverted \(connector.id.rawValue, privacy: .public)")
    }

    public static func failed(_ connector: ConnectorDescriptor, _ error: ConnectorError) {
        logger.error("failed \(connector.id.rawValue, privacy: .public) \(error.code, privacy: .public)")
    }
}
