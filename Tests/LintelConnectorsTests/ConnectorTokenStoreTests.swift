import Foundation
import LintelKit
import Synchronization
import Testing

@testable import LintelConnectors

/// A keychain of the test: it remembers every call, and each call can be made to fail. It is never the real one.
final class FakeKeychain: KeychainClient {
    struct State {
        var items: [String: Data] = [:]
        var calls: [String] = []
        var readFailure: KeychainError?
        var writeFailure: KeychainError?
        var deleteFailure: KeychainError?
    }

    let state = Mutex(State())

    func key(_ service: String, _ account: String) -> String { service + "/" + account }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        let (data, failure) = state.withLock { state -> (Data?, KeychainError?) in
            state.calls.append("read")
            return (state.items[key(service, account)], state.readFailure)
        }
        if let failure { throw failure }
        guard let data else { throw .itemNotFound }
        return data
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            state.calls.append("add")
            if let failure = state.writeFailure { return failure }
            if state.items[key(service, account)] != nil { return .unexpected(status: -25299) }
            state.items[key(service, account)] = data
            return nil
        }
        if let failure { throw failure }
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            state.calls.append("update")
            if let failure = state.writeFailure { return failure }
            guard state.items[key(service, account)] != nil else { return .itemNotFound }
            state.items[key(service, account)] = data
            return nil
        }
        if let failure { throw failure }
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            state.calls.append("delete")
            if let failure = state.deleteFailure { return failure }
            return state.items.removeValue(forKey: key(service, account)) == nil ? .itemNotFound : nil
        }
        if let failure { throw failure }
    }

    var items: [String: Data] { state.withLock { $0.items } }
    var calls: [String] { state.withLock { $0.calls } }

    func put(_ text: String, account: String) {
        state.withLock { $0.items[key(ConnectorTokenStore.service, account)] = Data(text.utf8) }
    }
}

@Suite struct ConnectorTokenStoreTests {
    static let id = ConnectorID(rawValue: "google")
    static let tokens = StoredTokens(
        access: "access-1", refresh: "refresh-1", expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
        scopes: ["mail", "calendar"], account: "ann@example.com")

    private func fixture() -> (FakeKeychain, ConnectorTokenStore) {
        let keychain = FakeKeychain()
        return (keychain, ConnectorTokenStore(keychain: keychain))
    }

    @Test func tokensComeBackAsTheyWentIn() throws {
        let (keychain, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        #expect(try store.load(Self.id) == Self.tokens)
        #expect(Set(keychain.items.keys) == ["com.lintelapp.connectors/google"])
    }

    @Test func theValueIsTheVersionedJSONOfTheSpec() throws {
        let (keychain, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        let data = try #require(keychain.items["com.lintelapp.connectors/google"])
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["v", "refresh", "access", "expiresAt", "scopes", "account"])
        #expect(object["v"] as? Int == 1)
        #expect(object["access"] as? String == "access-1")
        #expect(object["scopes"] as? [String] == ["mail", "calendar"])
    }

    @Test func savingOverAnExistingItemReplacesItInPlace() throws {
        let (keychain, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        var next = Self.tokens
        next.access = "access-2"
        try store.save(next, for: Self.id)
        #expect(try store.load(Self.id).access == "access-2")
        #expect(!keychain.calls.contains("delete"))
    }

    @Test func aNewerVersionIsRefusedAndKept() throws {
        let (keychain, store) = fixture()
        let newer = #"{"v":2,"access":"a","scopes":[]}"#
        keychain.put(newer, account: "google")
        #expect(throws: ConnectorTokenStoreError.unsupportedVersion) { try store.load(Self.id) }
        #expect(throws: ConnectorTokenStoreError.unsupportedVersion) {
            _ = try store.update(Self.id, with: OAuthTokens(access: "x", refresh: nil, expiresAt: nil, scopes: nil))
        }
        #expect(keychain.items["com.lintelapp.connectors/google"] == Data(newer.utf8))
        #expect(!keychain.calls.contains("delete"))
    }

    @Test func aDamagedValueIsAnErrorAndStaysThere() throws {
        for text in ["not json", #"{"v":1}"#, #"{"v":1,"access":"","scopes":[]}"#, #"{"access":"a"}"#, ""] {
            let (keychain, store) = fixture()
            keychain.put(text, account: "google")
            #expect(throws: ConnectorTokenStoreError.self, "\(text)") { try store.load(Self.id) }
            #expect(keychain.items["com.lintelapp.connectors/google"] == Data(text.utf8))
            #expect(!keychain.calls.contains("delete"))
        }
    }

    @Test func aLockedOrDeniedKeychainDeletesNothing() throws {
        for failure in [KeychainError.interactionNotAllowed, .accessDenied, .unexpected(status: -1)] {
            let (keychain, store) = fixture()
            try store.save(Self.tokens, for: Self.id)
            let before = keychain.items
            keychain.state.withLock { $0.readFailure = failure }
            #expect(throws: ConnectorTokenStoreError.unavailable) { try store.load(Self.id) }
            #expect(throws: ConnectorTokenStoreError.unavailable) {
                _ = try store.update(Self.id, with: OAuthTokens(access: "x", refresh: nil, expiresAt: nil, scopes: nil))
            }
            keychain.state.withLock {
                $0.readFailure = nil
                $0.writeFailure = failure
            }
            #expect(throws: ConnectorTokenStoreError.unavailable) { try store.save(Self.tokens, for: Self.id) }
            #expect(keychain.items == before)
            #expect(!keychain.calls.contains("delete"))
        }
    }

    @Test func aMissingItemIsNotFoundNotUnavailable() {
        let (_, store) = fixture()
        #expect(throws: ConnectorTokenStoreError.notFound) { try store.load(Self.id) }
        #expect(throws: ConnectorTokenStoreError.notFound) {
            _ = try store.update(Self.id, with: OAuthTokens(access: "x", refresh: nil, expiresAt: nil, scopes: nil))
        }
        #expect(ConnectorTokenStoreError.notFound.connectorError == .notConnected)
        #expect(ConnectorTokenStoreError.unavailable.connectorError == .signInExpired)
        #expect(ConnectorTokenStoreError.unsupportedVersion.connectorError == .signInExpired)
    }

    @Test func anUpdateOfAMissingItemWritesNothing() {
        let (keychain, store) = fixture()
        _ = try? store.update(Self.id, with: OAuthTokens(access: "x", refresh: nil, expiresAt: nil, scopes: nil))
        #expect(keychain.items.isEmpty)
    }

    @Test func aRefreshKeepsTheAccountAndWhatTheServerDidNotSay() throws {
        let (_, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        let updated = try store.update(
            Self.id, with: OAuthTokens(access: "access-2", refresh: nil, expiresAt: nil, scopes: nil))
        #expect(updated.account == "ann@example.com")
        #expect(updated.refresh == "refresh-1")
        #expect(updated.scopes == ["mail", "calendar"])
        #expect(try store.load(Self.id) == updated)
        let rotated = try store.update(
            Self.id, with: OAuthTokens(access: "a3", refresh: "refresh-3", expiresAt: nil, scopes: ["mail"]))
        #expect(rotated.refresh == "refresh-3")
        #expect(rotated.scopes == ["mail"])
        #expect(rotated.account == "ann@example.com")
    }

    @Test func disconnectDeletesTheItemAndOnlyThatOne() throws {
        let (keychain, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        try store.save(Self.tokens, for: ConnectorID(rawValue: "jira"))
        try store.delete(Self.id)
        #expect(Set(keychain.items.keys) == ["com.lintelapp.connectors/jira"])
        // Again: nothing to delete is no failure.
        try store.delete(Self.id)
    }

    @Test func aFailedDeleteIsReportedAndKeepsTheItem() throws {
        let (keychain, store) = fixture()
        try store.save(Self.tokens, for: Self.id)
        keychain.state.withLock { $0.deleteFailure = .interactionNotAllowed }
        #expect(throws: ConnectorTokenStoreError.unavailable) { try store.delete(Self.id) }
        #expect(keychain.items.count == 1)
    }

    @Test func tokensNeverShowInADescription() {
        #expect(!"\(Self.tokens)".contains("access-1"))
        #expect(!String(reflecting: Self.tokens).contains("refresh-1"))
        #expect(!"\(dump(Self.tokens))".contains("ann@example.com"))
    }
}
