import Foundation
import GRDB
import LintelKit
import Testing
import os

@testable import MeetingsPlugin

/// What a crash left behind is settled at every open of the library, on this schema and not on a newer one.
@MainActor
@Suite struct ActionsRecoveryTests {
    private let logger = Logger(subsystem: "com.lintelapp.tests", category: "meetings")

    /// A library with a detection, a hold and a call that were under way.
    private func interrupted() async throws -> (rig: ActionsRig, detecting: Int64, done: Int64) {
        let rig = try ActionsRig()
        let detecting = try await rig.meeting()
        let done = try await rig.meeting()
        let store = rig.store
        let material = ActionsMaterial(document: try #require(try store.loadDocument(id: done)))
        let action = try #require(ActionsFixtureSet.detection(for: material).actions.first)
        _ = try store.beginDetection(done)
        let uuids = try #require(
            try store.finishDetection(
                done, actions: [action, action, action], writer: "w", promptVersion: "p", at: .now))
        _ = try store.holdAction(uuids[0], until: .now, at: .now)
        _ = try store.startAction(uuids[1], at: .now)
        _ = try store.beginDetection(detecting)
        return (rig, detecting, done)
    }

    @Test func theNextOpenSettlesWhatWasUnderWay() async throws {
        let (rig, detecting, done) = try await interrupted()
        rig.library.close()
        rig.library.open()
        #expect(rig.library.status == .ready)
        #expect(try rig.status(detecting) == ActionsStatus.none)
        #expect(try rig.actions(done).map(\.state) == [.ready, .unknownOutcome, .ready])
        // Nothing is detected again by itself.
        await rig.service.start()
        #expect(!rig.service.isBusy && rig.detector.started.count == 0)
        #expect(ActionsRecovery.run(store: rig.store, logger: logger) == ActionsRecovery.Report())
    }

    /// The actions stay as they are; the library opens, its other recovery runs and the rest of it is written.
    @Test func onANewerSchemaTheLibraryOpensAndOnlyTheActionsStay() async throws {
        let (rig, detecting, done) = try await interrupted()
        try rig.store.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        _ = try rig.store.beginNotes(done)
        let before = try ActionsRig.dump(rig.store)
        rig.library.close()
        rig.library.open()
        #expect(rig.library.status == .ready)
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(try rig.store.notesStatus(of: done) == .failed, "the notes' recovery ran")
        try rig.store.setTitle(detecting, title: "Other")
        #expect(ActionsRecovery.run(store: rig.store, logger: logger) == .init(skipped: true))
        await rig.service.start()
        rig.notesStored(detecting)
        await rig.settle()
        #expect(try ActionsRig.dump(rig.store) == before)
    }

    @Test func aStoreThatCannotBeWrittenStopsNothing() async throws {
        let rig = try ActionsRig()
        let store = rig.store
        rig.library.close()
        #expect(ActionsRecovery.run(store: store, logger: logger) == .init(skipped: true))
    }
}
