import Foundation
import LintelKit
import Security
import Synchronization
import Testing

@testable import LintelApp

/// `KeychainClient.updateGenericPassword` in the shell's three clients. The system client gets a scripted
/// `SecItemUpdate`, so no test reads or writes the login keychain.
@Suite struct KeychainUpdateTests {
    nonisolated struct UpdateCall: Equatable, Sendable {
        var service: String?
        var account: String?
        var usesDataProtectionKeychain: Bool?
        var queryKeys: Set<String>
        var changedKeys: Set<String>
        var value: Data?
    }

    // MARK: SystemKeychainClient

    @Test func theSystemClientChangesOnlyTheValueOfThatItem() throws {
        let calls = Mutex<[UpdateCall]>([])
        let client: any KeychainClient = SystemKeychainClient(updateItem: { query, changes in
            let query = query as? [String: Any] ?? [:]
            let changes = changes as? [String: Any] ?? [:]
            let call = UpdateCall(
                service: query[kSecAttrService as String] as? String,
                account: query[kSecAttrAccount as String] as? String,
                usesDataProtectionKeychain: query[kSecUseDataProtectionKeychain as String] as? Bool,
                queryKeys: Set(query.keys), changedKeys: Set(changes.keys),
                value: changes[kSecValueData as String] as? Data)
            calls.withLock { $0.append(call) }
            return errSecSuccess
        })
        try client.updateGenericPassword(Data([7]), service: "svc", account: "acc")
        #expect(
            calls.withLock { $0 } == [
                UpdateCall(
                    service: "svc", account: "acc", usesDataProtectionKeychain: false,
                    queryKeys: [
                        kSecClass as String, kSecAttrService as String, kSecAttrAccount as String,
                        kSecUseDataProtectionKeychain as String,
                    ],
                    changedKeys: [kSecValueData as String], value: Data([7]))
            ])
    }

    @Test(arguments: [
        (errSecItemNotFound, KeychainError.itemNotFound),
        (errSecInteractionNotAllowed, .interactionNotAllowed),
        (errSecAuthFailed, .accessDenied),
        (errSecUserCanceled, .accessDenied),
        (errSecDecode, .unexpected(status: errSecDecode)),
    ])
    func theSystemClientReportsEveryFailure(_ status: OSStatus, _ error: KeychainError) {
        let client: any KeychainClient = SystemKeychainClient(updateItem: { _, _ in status })
        #expect(throws: error) { try client.updateGenericPassword(Data([7]), service: "svc", account: "acc") }
    }

    // MARK: InMemoryKeychainClient

    @Test func theInMemoryClientReplacesOnlyThatItem() throws {
        let client: any KeychainClient = InMemoryKeychainClient()
        try client.addGenericPassword(Data([1]), service: "svc", account: "acc")
        try client.addGenericPassword(Data([9]), service: "svc", account: "other")
        try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        #expect(try client.readGenericPassword(service: "svc", account: "acc") == Data([2]))
        #expect(try client.readGenericPassword(service: "svc", account: "other") == Data([9]))
    }

    @Test func theInMemoryClientNeverCreatesAMissingItem() {
        let client: any KeychainClient = InMemoryKeychainClient()
        #expect(throws: KeychainError.itemNotFound) {
            try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        }
        #expect(throws: KeychainError.itemNotFound) {
            try client.readGenericPassword(service: "svc", account: "acc")
        }
    }

    // MARK: QAFileKeychainClient

    #if DEBUG
    @Test func theQAFileClientKeepsTheNewValueAfterARelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "lintel-qa-keychain-update-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: QAFileKeychainClient.fileName)

        let client: any KeychainClient = QAFileKeychainClient(url: url)
        #expect(throws: KeychainError.itemNotFound) {
            try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try client.addGenericPassword(Data([1]), service: "svc", account: "acc")
        try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        let relaunched = QAFileKeychainClient(url: url)
        #expect(try relaunched.readGenericPassword(service: "svc", account: "acc") == Data([2]))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func theQAFileClientKeepsTheOldValueWhenTheWriteFails() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(
            path: "lintel-qa-keychain-readonly-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? files.removeItem(at: directory)
        }
        let url = directory.appending(path: QAFileKeychainClient.fileName)
        let client: any KeychainClient = QAFileKeychainClient(url: url)
        try client.addGenericPassword(Data([1]), service: "svc", account: "acc")

        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        #expect(throws: KeychainError.unexpected(status: errSecIO)) {
            try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        }
        #expect(try client.readGenericPassword(service: "svc", account: "acc") == Data([1]))
        let relaunched = QAFileKeychainClient(url: url)
        #expect(try relaunched.readGenericPassword(service: "svc", account: "acc") == Data([1]))
    }
    #endif
}
