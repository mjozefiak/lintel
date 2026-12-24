import Foundation
import GRDB
import LintelPersistence
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// A close that comes while another thread reads or writes: the access ends, normally or with `storeClosed`.
@Suite(.ownThread, .timeLimit(.minutes(3))) struct NotesStoreCloseTests {
    private func store(_ directory: URL) throws -> NotesStore {
        let master = try #require(MasterKeys(master: Data(repeating: 9, count: 32)))
        return try NotesStore.open(in: directory, keys: NotesKeys(master))
    }

    private static func isClosed(_ error: any Error) -> Bool { (error as? NotesError) == .storeClosed }

    @Test(arguments: [false, true])
    func aCloseBetweenTheCheckAndTheAccessWaitsForIt(_ writes: Bool) async throws {
        let directory = try TestDirectory.make("close-notes")
        let store = try store(directory)
        let closed = Latch()
        store.onAdmitted.withLock { hook in
            hook = { [store] in
                store.onAdmitted.withLock { $0 = nil }
                closeFromAnotherThread(then: closed) { try? store.close() }
            }
        }

        if writes {
            try store.write { db in _ = try Int.fetchOne(db, sql: "SELECT 1") }
        } else {
            #expect(try store.read { db in try Int.fetchOne(db, sql: "SELECT 1") } == 1)
        }

        #expect(await closed.wait("the close to come back"))
        #expect(throws: NotesError.storeClosed) { try store.read { _ in } }
    }

    @Test func closingAmongManyReadsAndWritesNeverFailsOtherwise() throws {
        let directory = try TestDirectory.make("close-notes")
        for round in 0..<2_000 {
            let store = try store(directory)
            let other = closeAmongAccesses(
                round: round,
                access: { thread in
                    if thread == 0 {
                        try store.write { db in _ = try Int.fetchOne(db, sql: "SELECT 1") }
                    } else {
                        _ = try store.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }
                    }
                },
                close: { try? store.close() }, isClosedError: Self.isClosed)
            #expect(other == [], "round \(round)")
            if !other.isEmpty { return }
        }
    }
}
