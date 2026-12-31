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
    /// What Undo would remove changed since Lintel made it, so it was left alone.
    case changedSince
    /// The port a sign-in must come back to is taken by another program; nothing was opened.
    case portInUse(UInt16)
    /// The app confirmed a sign-in and the Keychain did not take it, so nothing was connected. `accountMayRemain`: the
    /// account's name was written down before the keys and could not be taken back.
    case signInNotSaved(accountMayRemain: Bool)

    /// The answers to a write that surely mean nothing was written: bad data, no sign-in, no right, nothing there,
    /// gone, content that is refused, a limit. The one list, for every app and its Undo; no connector keeps its own.
    /// A write worked only with the answer its call expects. Any other answer (a redirect, 408, 409, another 2xx, a
    /// server error, a body that cannot be read, a connection lost on the way) is `unknownOutcome`.
    static let writeRefusals: Set<Int> = [400, 401, 403, 404, 410, 422, 429]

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
        case .rejected, .changedSince, .signInNotSaved: .rejected
        case .serverError: .serverError
        case .schemaChanged: .schemaChanged
        case .unsupportedField(let name): .unsupportedField(name)
        case .unknownOutcome: .unknownOutcome
        case .unsupported, .portInUse: .unsupported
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
        case .changedSince: "changedSince"
        case .portInUse: "portInUse"
        case .signInNotSaved: "signInNotSaved"
        }
    }
}
