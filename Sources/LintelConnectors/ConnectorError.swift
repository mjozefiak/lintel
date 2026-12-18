import Foundation
import LintelKit

/// Why a connector could not do what it was asked. A closed set: logged as `code`, never with text.
public enum ConnectorError: Error, Sendable, Equatable {
    case offline
    case notConnected
    case signInExpired
    case forbidden
    case notFound
    case rateLimited
    case timeout
    case needsField(ActionFieldID)
    /// The status is `nil` for an app on this Mac, and when Lintel refused before it sent anything.
    case rejected(httpStatus: Int?)
    /// The status is `nil` for an app on this Mac, and for a server that was reached but not trusted or understood. It is
    /// 200 for an answer that makes no sense.
    case serverError(httpStatus: Int?)
    case schemaChanged
    case unsupportedField(String)
    /// The call may have reached the app.
    case unknownOutcome
    case unsupported

    /// What the card gets.
    public var failure: ActionFailure {
        switch self {
        case .offline: .offline
        case .notConnected: .notConnected
        case .signInExpired: .signInExpired
        case .forbidden: .forbidden
        case .notFound: .notFound
        case .rateLimited: .rateLimited
        case .timeout: .timeout
        case .needsField(let id): .needsField(id)
        case .rejected: .rejected
        case .serverError: .serverError
        case .schemaChanged: .schemaChanged
        case .unsupportedField(let name): .unsupportedField(name)
        case .unknownOutcome: .unknownOutcome
        case .unsupported: .unsupported
        }
    }

    var code: String {
        switch self {
        case .offline: "offline"
        case .notConnected: "notConnected"
        case .signInExpired: "signInExpired"
        case .forbidden: "forbidden"
        case .notFound: "notFound"
        case .rateLimited: "rateLimited"
        case .timeout: "timeout"
        case .needsField: "needsField"
        case .rejected: "rejected"
        case .serverError: "serverError"
        case .schemaChanged: "schemaChanged"
        case .unsupportedField: "unsupportedField"
        case .unknownOutcome: "unknownOutcome"
        case .unsupported: "unsupported"
        }
    }
}
