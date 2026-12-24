import Foundation
import GRDB
import LintelPersistence
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// A close that comes while another thread reads or writes: the access ends, normally or with `closed`.
@Suite(.timeLimit(.minutes(3))) struct VoiceNotesStoreCloseTests {
    private func store(_ directory: URL) throws -> VoiceNotesStore {
        let key = try #require(DatabaseKey(rawBytes: Data(repeating: 9, count: 32)))
        return try VoiceNotesStore.open(in: directory, key: key)
    }

    private static func isClosed(_ error: any Error) -> Bool { (error as? VoiceNotesError) == .closed }

    @Test(arguments: [false, true])
    func aCloseBetweenTheCheckAndTheAccessWaitsForIt(_ writes: Bool) async throws {
        let directory = try TestDirectory.make("close-voice")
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
        #expect(throws: VoiceNotesError.closed) { try store.read { _ in } }
    }

    @Test func closingAmongManyReadsAndWritesNeverFailsOtherwise() throws {
        let directory = try TestDirectory.make("close-voice")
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
