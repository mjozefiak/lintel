import Foundation
import Synchronization
import Testing

@testable import LintelKit

/// A client written before `updateGenericPassword`: it compiles unchanged and gets the default (delete, then add).
private final class PreUpdateKeychain: KeychainClient {
    struct State {
        var items: [String: Data] = [:]
        var calls: [String] = []
        var deleteFailure: KeychainError?
        var addFailure: KeychainError?
    }

    let state: Mutex<State>

    init(_ state: State) { self.state = Mutex(state) }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        guard let data = state.withLock({ $0.items[service + "/" + account] }) else { throw .itemNotFound }
        return data
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            state.calls.append("add")
            if state.addFailure == nil { state.items[service + "/" + account] = data }
            return state.addFailure
        }
        if let failure { throw failure }
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            state.calls.append("delete")
            if let failure = state.deleteFailure { return failure }
            return state.items.removeValue(forKey: service + "/" + account) == nil ? .itemNotFound : nil
        }
        if let failure { throw failure }
    }
}

@Suite struct KeychainUpdateContractTests {
    @Test func theDefaultDeletesThenAdds() throws {
        let concrete = PreUpdateKeychain(.init(items: ["svc/acc": Data([1])]))
        let client: any KeychainClient = concrete
        try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        #expect(try client.readGenericPassword(service: "svc", account: "acc") == Data([2]))
        #expect(concrete.state.withLock { $0.calls } == ["delete", "add"])
    }

    @Test func theDefaultNeverCreatesAMissingItem() {
        let concrete = PreUpdateKeychain(.init())
        let client: any KeychainClient = concrete
        #expect(throws: KeychainError.itemNotFound) {
            try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        }
        #expect(concrete.state.withLock { $0.calls } == ["delete"])
    }

    @Test(arguments: [KeychainError.interactionNotAllowed, .accessDenied, .unexpected(status: -1)])
    func aRefusedDeleteLeavesTheOldValue(_ failure: KeychainError) throws {
        let client: any KeychainClient = PreUpdateKeychain(
            .init(items: ["svc/acc": Data([1])], deleteFailure: failure))
        #expect(throws: failure) { try client.updateGenericPassword(Data([2]), service: "svc", account: "acc") }
        #expect(try client.readGenericPassword(service: "svc", account: "acc") == Data([1]))
    }

    /// The documented exception: with the default, the old value is lost.
    @Test func anAddThatFailsAfterTheDeleteIsReportedAndLosesTheItem() {
        let client: any KeychainClient = PreUpdateKeychain(
            .init(items: ["svc/acc": Data([1])], addFailure: .interactionNotAllowed))
        #expect(throws: KeychainError.interactionNotAllowed) {
            try client.updateGenericPassword(Data([2]), service: "svc", account: "acc")
        }
        #expect(throws: KeychainError.itemNotFound) {
            try client.readGenericPassword(service: "svc", account: "acc")
        }
    }
}
