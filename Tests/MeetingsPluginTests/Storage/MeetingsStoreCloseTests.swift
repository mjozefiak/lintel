import Foundation
import GRDB
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// A close that comes while another thread reads or writes: the access ends, normally or with `closed`. Without
/// that, a statement can reach a closed connection and take the process down.
@Suite(.ownThread, .timeLimit(.minutes(3))) struct MeetingsStoreCloseTests {
    private func store(_ directory: URL) throws -> MeetingsStore {
        try MeetingsStore.open(in: directory, keys: testKeys())
    }

    private static func isClosed(_ error: any Error) -> Bool { (error as? MeetingsStoreError) == .closed }

    @Test(arguments: [false, true])
    func aCloseBetweenTheCheckAndTheAccessWaitsForIt(_ writes: Bool) async throws {
        let directory = try TestDirectory.make("close-meetings")
        let store = try store(directory)
        let closed = LintelTestSupport.Latch()
        store.onAdmitted.withLock { hook in
            hook = { [store] in
                store.onAdmitted.withLock { $0 = nil }
                closeFromAnotherThread(then: closed) { try? store.close() }
            }
        }

        if writes {
            try store.write { db in try db.execute(sql: "UPDATE meeting SET title = 'x' WHERE id = 0") }
        } else {
            #expect(try store.read { db in try Int.fetchOne(db, sql: "SELECT 1") } == 1)
        }

        #expect(await closed.wait("the close to come back"))
        #expect(throws: MeetingsStoreError.closed) { try store.read { _ in } }
    }

    @Test func aCloseBeforeAnAsyncWriteReachesTheQueueIsAPlainError() async throws {
        let directory = try TestDirectory.make("close-meetings")
        let store = try store(directory)
        store.onAdmitted.withLock { $0 = { [store] in try? store.close() } }

        await #expect(throws: MeetingsStoreError.closed) { try await store.markProcessing(1) }
    }

    @Test func closingAmongManyReadsAndWritesNeverFailsOtherwise() throws {
        let directory = try TestDirectory.make("close-meetings")
        for round in 0..<2_000 {
            let store = try store(directory)
            let other = closeAmongAccesses(
                round: round,
                access: { thread in
                    if thread == 0 {
                        try store.write { db in
                            try db.execute(sql: "UPDATE meeting SET title = 'x' WHERE id = 0")
                        }
                    } else {
                        _ = try store.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting") }
                    }
                },
                close: { try? store.close() }, isClosedError: Self.isClosed)
            #expect(other == [], "round \(round)")
            if !other.isEmpty { return }
        }
    }

    @Test func closingAmongAsyncWritesNeverFailsOtherwise() async throws {
        let directory = try TestDirectory.make("close-meetings")
        for _ in 0..<500 {
            let store = try store(directory)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        do { try await store.markProcessing(0) } catch {
                            #expect(Self.isClosed(error))
                        }
                    }
                }
                group.addTask { try? store.close() }
            }
        }
    }
}
