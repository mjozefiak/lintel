import Foundation
import LintelKit
import Synchronization

/// Puts back what a change of an app's account and pick replaced.
public typealias TrialSettingsRestore = @Sendable () throws(ConnectorTokenStoreError) -> Void

/// What the user typed on the "Trial connections" page and the target picked there: one Keychain item per app. Some of
/// it is secret (a client secret, an API token), so none of it goes into the settings, a log or an error.
public final class TrialSettingsStore: Sendable {
    public static let service = "com.lintelapp.connectors.trial"

    struct Value: Codable, Redacted {
        var v = 1
        var fields: [String: String] = [:]
        var targets: [String: String] = [:]
        /// The picked target's name, for a card that shows it.
        var targetTitle: String?
        /// The account the pick belongs to.
        var account: String?
    }

    private let item: KeychainJSON<Value>

    public init(keychain: any KeychainClient) {
        item = KeychainJSON(keychain: keychain, service: Self.service)
    }

    /// `nil` when it was never typed, and when the Keychain cannot be read.
    public func field(_ id: String, for connector: ConnectorID) -> String? {
        (try? item.read(connector))?.fields[id]
    }

    /// Empty when nothing is picked and when the Keychain cannot be read, so the lock refuses.
    public func targets(for connector: ConnectorID) -> [TargetKey: String] {
        guard let value = try? item.read(connector) else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: value.targets.map { (TargetKey(rawValue: $0.key), $0.value) })
    }

    public func pickedTitle(for connector: ConnectorID) -> String? {
        (try? item.read(connector))?.targetTitle
    }

    /// Keeps what was typed before for a field that is left empty now.
    public func save(fields: [String: String], for connector: ConnectorID) throws(ConnectorTokenStoreError) {
        try item.change(connector) { value in
            value.fields.merge(fields.filter { !$0.value.isEmpty }) { $1 }
        }
    }

    /// The account now connecting. A pick made for another one, or for one that cannot be compared, is forgotten.
    /// - Returns: what puts the account and the pick back, for a sign-in whose keys were then not stored.
    @discardableResult
    public func adopt(
        account: String?, for connector: ConnectorID
    ) throws(ConnectorTokenStoreError) -> TrialSettingsRestore {
        try changingPick(connector) { value in
            if account == nil || value.account != account {
                value.targets = [:]
                value.targetTitle = nil
            }
            value.account = account
        }
    }

    /// Changes the account and the pick. What it gives back writes them as they were, and removes the item when there
    /// was none; where nothing changed it writes nothing.
    private func changingPick(
        _ connector: ConnectorID, _ change: (inout Value) -> Void
    ) throws(ConnectorTokenStoreError) -> TrialSettingsRestore {
        let (before, after) = try item.change(connector, change)
        return { [item] () throws(ConnectorTokenStoreError) in
            guard let before else { return try item.delete(connector) }
            guard
                before.account != after.account || before.targets != after.targets
                    || before.targetTitle != after.targetTitle
            else { return }
            try item.change(connector) { value in
                value.account = before.account
                value.targets = before.targets
                value.targetTitle = before.targetTitle
            }
        }
    }

    /// Puts fields back as they were before a Connect that did not work: `nil` removes one.
    public func restore(
        _ fields: [String: String?], for connector: ConnectorID
    ) throws(ConnectorTokenStoreError) {
        try item.change(connector) { value in
            for (id, old) in fields { value.fields[id] = old }
        }
    }

    public func pick(
        _ targets: [TargetKey: String], title: String? = nil, for connector: ConnectorID
    ) throws(ConnectorTokenStoreError) {
        try item.change(connector) { value in
            value.targets = Dictionary(uniqueKeysWithValues: targets.map { ($0.key.rawValue, $0.value) })
            value.targetTitle = title
        }
    }

    /// For Disconnect: the account, the picked target and every field but the public ones are gone.
    /// - Returns: what puts the account and the pick back (not the dropped fields), for a disconnect that could not
    ///   delete the keys.
    @discardableResult
    public func forget(
        _ connector: ConnectorID, keeping publicFields: Set<String>
    ) throws(ConnectorTokenStoreError) -> TrialSettingsRestore {
        try changingPick(connector) { value in
            value.fields = value.fields.filter { publicFields.contains($0.key) }
            value.targets = [:]
            value.targetTitle = nil
            value.account = nil
        }
    }
}

/// One thing Lintel made in an app: its id there, the account it was made with, what it was aimed at (which Undo must
/// still be allowed to write to) and whatever else the app needs to know of it.
public struct CreatedItem: Codable, Sendable, Equatable, Redacted {
    public var id: String
    public var account: String
    public var targets: [String: String]
    public var details: [String: String]

    public init(id: String, account: String, targets: [TargetKey: String], details: [String: String] = [:]) {
        self.id = id
        self.account = account
        self.targets = Dictionary(uniqueKeysWithValues: targets.map { ($0.key.rawValue, $0.value) })
        self.details = details
    }

    public subscript(_ key: TargetKey) -> String? { targets[key.rawValue] }
}

/// What Lintel itself created, one Keychain item per app. Undo touches only what is in here.
public final class CreatedLedger: Sendable {
    public static let service = "com.lintelapp.connectors.created"
    /// The oldest entries fall out; an app of the trial makes a handful.
    static let limit = 500

    struct Value: Codable, Redacted {
        var v = 1
        var items: [CreatedItem] = []
    }

    private let item: KeychainJSON<Value>

    public init(keychain: any KeychainClient) {
        item = KeychainJSON(keychain: keychain, service: Self.service)
    }

    /// Throws when it was not written down: then it cannot be undone from Lintel, and what must be known before a
    /// request is sent is not sent.
    public func record(_ created: CreatedItem, for connector: ConnectorID) throws(ConnectorTokenStoreError) {
        try item.change(connector) { value in
            value.items.removeAll { $0.id == created.id }
            value.items.append(created)
            value.items = value.items.suffix(Self.limit)
        }
    }

    /// `nil` for an id Lintel did not create, and when the Keychain cannot be read.
    public func find(_ id: String, for connector: ConnectorID) -> CreatedItem? {
        (try? item.read(connector))?.items.first { $0.id == id }
    }

    public func forget(_ id: String, for connector: ConnectorID) {
        _ = try? item.change(connector) { value in value.items.removeAll { $0.id == id } }
    }

    /// Everything recorded for the app, gone: the user erased what the entries belonged to. Throws when the Keychain
    /// did not let go of it.
    public func erase(for connector: ConnectorID) throws(ConnectorTokenStoreError) {
        try item.delete(connector)
    }

    /// Everything recorded for the app, on the way to a write. An empty list would say that nothing was tried: when
    /// the Keychain cannot be read, it throws `rejected` instead, and nothing is sent.
    public func read(for connector: ConnectorID) throws(ConnectorError) -> [CreatedItem] {
        do {
            return try item.read(connector)?.items ?? []
        } catch {
            throw .rejected(httpStatus: nil)
        }
    }

    /// Everything recorded for the app; empty when the Keychain cannot be read.
    public func items(for connector: ConnectorID) -> [CreatedItem] {
        (try? read(for: connector)) ?? []
    }
}

/// A JSON value in one Keychain item per app. A value that cannot be read is never written over.
private final class KeychainJSON<Value: Codable & Redacted & Sendable>: Sendable {
    private let keychain: any KeychainClient
    private let service: String
    /// Read, change and write are one step for the callers of this object.
    private let writing = Mutex(())

    init(keychain: any KeychainClient, service: String) {
        self.keychain = keychain
        self.service = service
    }

    /// `nil` for no item.
    func read(_ connector: ConnectorID) throws(ConnectorTokenStoreError) -> Value? {
        let data: Data
        do {
            data = try keychain.readGenericPassword(service: service, account: connector.rawValue)
        } catch .itemNotFound {
            return nil
        } catch {
            throw ConnectorTokenStore.map(error)
        }
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw .unreadable }
        return value
    }

    /// - Returns: what the item held (`nil` without one) and what it holds now.
    @discardableResult
    func change(
        _ connector: ConnectorID, _ change: (inout Value) -> Void
    ) throws(ConnectorTokenStoreError) -> (before: Value?, after: Value) where Value: Blank {
        let outcome: Result<(Value?, Value), ConnectorTokenStoreError> = writing.withLock { _ in
            Result { () throws(ConnectorTokenStoreError) in
                let before = try read(connector)
                var value = before ?? Value()
                change(&value)
                guard let data = try? JSONEncoder().encode(value) else { throw .unreadable }
                try write(data, connector)
                return (before, value)
            }
        }
        return try outcome.get()
    }

    /// No item is nothing to delete.
    func delete(_ connector: ConnectorID) throws(ConnectorTokenStoreError) {
        let outcome: Result<Void, ConnectorTokenStoreError> = writing.withLock { _ in
            Result { () throws(ConnectorTokenStoreError) in
                do throws(KeychainError) {
                    try keychain.deleteGenericPassword(service: service, account: connector.rawValue)
                } catch .itemNotFound {
                    return
                } catch {
                    throw ConnectorTokenStore.map(error)
                }
            }
        }
        try outcome.get()
    }

    private func write(_ data: Data, _ connector: ConnectorID) throws(ConnectorTokenStoreError) {
        do {
            try keychain.updateGenericPassword(data, service: service, account: connector.rawValue)
        } catch .itemNotFound {
            do {
                try keychain.addGenericPassword(data, service: service, account: connector.rawValue)
            } catch {
                throw ConnectorTokenStore.map(error)
            }
        } catch {
            throw ConnectorTokenStore.map(error)
        }
    }
}

/// A value with an empty form.
private protocol Blank { init() }
extension TrialSettingsStore.Value: Blank {}
extension CreatedLedger.Value: Blank {}
