import Foundation
import LintelKit

/// What a write of a connected app is aimed at. An open set: an app names the keys its writes need.
public struct TargetKey: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Linear: the team's id.
    public static let team = TargetKey(rawValue: "team")
    /// Google: the one address a mail or an invitation may go to.
    public static let recipient = TargetKey(rawValue: "recipient")
    /// Google: the calendar's id.
    public static let calendar = TargetKey(rawValue: "calendar")
    /// Jira: the project's key.
    public static let project = TargetKey(rawValue: "project")
    /// Jira: the site's host.
    public static let site = TargetKey(rawValue: "site")
}

/// Proof that `TargetLock` checked a write. Only the lock can make one, and `LockedTransport` sends no write without
/// it. A connector puts the values of the permit into its request, so what was checked is what is sent.
public struct WritePermit: Sendable, Redacted {
    public let connector: ConnectorID
    private let targets: [TargetKey: String]
    /// Every value that was checked, the further ones included.
    fileprivate let checked: [(TargetKey, String)]

    public subscript(_ key: TargetKey) -> String? { targets[key] }

    fileprivate init(connector: ConnectorID, targets: [TargetKey: String], checked: [(TargetKey, String)]) {
        self.connector = connector
        self.targets = targets
        self.checked = checked
    }
}

/// The hard block: a write goes only to the one target the user picked. Every write of every networked app passes here,
/// before its request is built. Anything else is refused: no target picked, an empty one, another one, a Keychain that
/// cannot be read, and in a trial anything but the target the code confines that app to (`TrialConfinement`).
public struct TargetLock: Sendable {
    private let settings: TrialSettingsStore
    private let confined: [ConnectorID: [TargetKey: String]]

    public init(settings: TrialSettingsStore) {
        self.init(settings: settings, confined: [:])
    }

    init(settings: TrialSettingsStore, confined: [ConnectorID: [TargetKey: String]]) {
        self.settings = settings
        self.confined = confined
    }

    /// - Parameters:
    ///   - required: what the write is aimed at; each value must be there and be the picked one. Never empty.
    ///   - others: further values of the same kind that may be none at all (guests, Cc); each must be the picked one.
    /// - Throws: `.rejected(httpStatus: nil)`: Lintel refused and nothing was sent.
    public func permit(
        for connector: ConnectorID, _ required: [TargetKey: String?], others: [TargetKey: [String]] = [:]
    ) throws(ConnectorError) -> WritePermit {
        let picked = settings.targets(for: connector)
        guard !required.isEmpty else { throw .rejected(httpStatus: nil) }
        var checked: [TargetKey: String] = [:]
        for (key, value) in required {
            guard let value, Self.isPicked(value, for: key, in: picked) else { throw .rejected(httpStatus: nil) }
            checked[key] = value
        }
        // A confined app names every confined target in every write, with that value and no other.
        for (key, only) in confined[connector] ?? [:] {
            guard let value = checked[key], Self.isSame(value, only) else { throw .rejected(httpStatus: nil) }
        }
        for (key, values) in others {
            guard values.allSatisfy({ Self.isPicked($0, for: key, in: picked) }) else {
                throw .rejected(httpStatus: nil)
            }
        }
        let all =
            checked.map { ($0.key, $0.value) }
            + others.flatMap { key, values in values.map { (key, $0) } }
        return WritePermit(connector: connector, targets: checked, checked: all)
    }

    /// Whether what the permit was given for is still picked: asked again right before the request leaves.
    func stillAllows(_ permit: WritePermit) -> Bool {
        let picked = settings.targets(for: permit.connector)
        let only = confined[permit.connector] ?? [:]
        return permit.checked.allSatisfy { key, value in
            Self.isPicked(value, for: key, in: picked) && only[key].map { Self.isSame(value, $0) } != false
        }
            && only.keys.allSatisfy { key in permit.checked.contains { $0.0 == key } }
    }

    /// Byte for byte: an id that only looks the same is another one.
    private static func isPicked(_ value: String, for key: TargetKey, in picked: [TargetKey: String]) -> Bool {
        guard let target = picked[key], !target.isEmpty else { return false }
        return isSame(value, target)
    }

    private static func isSame(_ value: String, _ other: String) -> Bool {
        value.utf8.elementsEqual(other.utf8)
    }
}

/// The transport every networked connector gets, the second line after `TargetLock`, which a connector cannot skip by
/// forgetting to ask. Without a permit only `GET` and `HEAD` pass, and a `POST` with one of the closed exemptions that
/// it checks itself. A permit must be of the same app and still allowed when the request leaves.
struct LockedTransport: ConnectorTransport {
    let connector: ConnectorID
    let lock: TargetLock
    let base: any ConnectorTransport

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        guard allows(request) else { throw .rejected(httpStatus: nil) }
        return try await base.send(request)
    }

    private func allows(_ request: ConnectorRequest) -> Bool {
        if let permit = request.permit { return permit.connector == connector && lock.stillAllows(permit) }
        guard request.effect != .write else { return false }
        switch request.method.uppercased() {
        case "GET", "HEAD": return true
        case "POST":
            switch request.exemption {
            case .graphQLQuery: return GraphQLRead.isRead(request)
            case .tokenGrant(let endpoint):
                return request.url == endpoint
                    && request.headers["Content-Type"] == "application/x-www-form-urlencoded"
            case nil: return false
            }
        default: return false
        }
    }
}
