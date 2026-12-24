import Foundation
import GRDB
import LintelKit
import Synchronization
import Testing

@testable import MeetingsPlugin

@MainActor
@Suite struct ConsentCopyTests {
    // MARK: HUD state

    @Test func theConsentReminderOffersCopyMessageNextToStop() {
        var recording = MeetingHUDState.Recording()
        recording.showsConsent = true
        let state = MeetingHUDState.recording(recording)
        #expect(state.actions == [.copyConsentText, .stop])
        #expect(state.title(for: .copyConsentText) == "Copy message")
        recording.showsConsent = false
        #expect(MeetingHUDState.recording(recording).actions == [.stop])
    }

    // MARK: Controller

    @Test func copyMessagePutsTheSentenceOnThePasteboardAndStoresOnlyTheTime() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-consent", startedAt: Date(), speechModelID: "m")
        rig.behaviour.meetingID = id
        await rig.startRecording()
        rig.controller.perform(.copyConsentText)
        #expect(rig.pasteboard.string() == MeetingConsentText.sentence)
        #expect(rig.pasteboard.string()?.isEmpty == false)
        await eventuallyPolling("the time is stored") {
            (try? store.loadDocument(id: id))?.consentTextCopiedAt == Date(timeIntervalSince1970: 1_800_000_000)
        }
        // A second click keeps the first time.
        rig.consentClock = Date(timeIntervalSince1970: 1_800_000_600)
        rig.controller.perform(.copyConsentText)
        // `shutDown()` waits for the write, so this is what the second click left behind.
        _ = await rig.controller.shutDown()
        #expect(try store.loadDocument(id: id)?.consentTextCopiedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func aCopyBeforeTheMeetingHasAnIdIsStoredOnceItHasOne() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-early", startedAt: Date(), speechModelID: "m")
        rig.behaviour.meetingID = id
        let startLatch = Latch()
        rig.behaviour.startLatch = startLatch
        rig.controller.start()
        await eventually("the session is starting") { rig.session?.startCount == 1 }
        #expect(rig.controller.phase == .preparing)
        rig.controller.perform(.copyConsentText)
        #expect(rig.pasteboard.string() == MeetingConsentText.sentence)
        #expect(try store.loadDocument(id: id)?.consentTextCopiedAt == nil)
        startLatch.open()
        await eventually("recording") { rig.controller.phase == .recording }
        await eventuallyPolling("the time is stored") {
            (try? store.loadDocument(id: id))?.consentTextCopiedAt == Date(timeIntervalSince1970: 1_800_000_000)
        }
    }

    /// A rebuild of the search index occupies the database the same way: the start does not wait for the write of
    /// the time, and a quit does, so the time is not lost.
    @Test func aBusyDatabaseDelaysNeitherTheStartNorLosesTheTimeAtAQuit() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-busy", startedAt: Date(), speechModelID: "m")
        rig.behaviour.meetingID = id
        // The session does not finish in time, so the quit goes on without the end of the recording.
        rig.behaviour.hangsOnFinish = true
        let startLatch = Latch()
        rig.behaviour.startLatch = startLatch
        rig.controller.start()
        await eventually("the session is starting") { rig.session?.startCount == 1 }
        rig.controller.perform(.copyConsentText)

        let database = HeldDatabase(store)
        await eventuallyPolling("the database is held") { database.isHeld }
        startLatch.open()
        await eventually("recording") { rig.controller.phase == .recording }
        #expect(!database.gaveUp, "the start waited for the database")

        var returned = false
        let quit = Task { @MainActor in
            _ = await rig.controller.shutDown()
            returned = true
        }
        await eventually("the shutdown timer") { rig.controller.phase == .finishing && rig.clock.sleepers >= 1 }
        rig.clock.advance(by: .seconds(5))
        // Long enough for a quit that does not wait to have returned.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!returned, "the quit did not wait for the write")
        database.release()
        await quit.value
        #expect(try store.loadDocument(id: id)?.consentTextCopiedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func aCopyIsKeptWhenTheMeetingEndsBeforeItsStartAnswers() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-short", startedAt: Date(), speechModelID: "m")
        let startLatch = Latch()
        rig.behaviour.startLatch = startLatch
        rig.controller.start()
        await eventually("the session is starting") { rig.session?.startCount == 1 }
        rig.controller.perform(.copyConsentText)
        rig.session?.send(.finished(MeetingSessionOutcome(result: .ready, meetingID: id)))
        await eventually("the recording ended") { rig.controller.phase == .idle }
        startLatch.open()
        _ = await rig.controller.shutDown()
        #expect(try store.loadDocument(id: id)?.consentTextCopiedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func aMeetingWithoutACopyHasNoTime() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-none", startedAt: Date(), speechModelID: "m")
        #expect(try store.loadDocument(id: id)?.consentTextCopiedAt == nil)
    }

    // MARK: Window line

    @Test func theWindowShowsTheCopyTimeOrNothing() async throws {
        let rig = try ControllerRig()
        let store = try #require(rig.library.store)
        let id = try store.insertMeeting(uuid: "u-line", startedAt: Date(), speechModelID: "m")
        var document = try #require(try store.loadDocument(id: id))
        #expect(MeetingWindowView.consentLine(document) == nil)
        document.consentTextCopiedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let line = try #require(MeetingWindowView.consentLine(document))
        #expect(line.hasPrefix("Message copied at "))
        #expect(!line.localizedCaseInsensitiveContains("notified"))
    }

    // MARK: Migration

    @Test func theMigrationAddsANullColumnToOlderDatabases() throws {
        let queue = try DatabaseQueue()
        let migrator = MeetingsStore.migrator
        try migrator.migrate(queue, upTo: "v1-meetings")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO meeting (uuid, started_at, status) VALUES ('old', 1000, 'ready')")
        }
        try migrator.migrate(queue)
        let value = try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT consent_text_copied_at AS c FROM meeting WHERE uuid = 'old'")
        }
        let row = try #require(value)
        #expect((row["c"] as Int64?) == nil)
        #expect(
            try queue.read { try migrator.appliedIdentifiers($0) } == [
                "v1-meetings", "v2-consent", "v3-notes-provider", "v4-notes-awaiting-model", "v4-trash",
                "v5-speaker-names", "v6-actions",
            ])
    }

    /// `BACKWARD_COMPATIBILITY.md` section 2: a build from before `v2-consent` opens a database that has it,
    /// migrates nothing and loses nothing (the column is nullable and that build never names it).
    @Test func aBuildWithoutTheMigrationStillOpensTheNewerDatabase() throws {
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting (uuid, started_at, status, consent_text_copied_at)
                    VALUES ('newer', 1000, 'ready', 1800000000)
                    """)
        }
        // The older build's migrator knows only `v1-meetings` (already applied, so its body never runs).
        var older = DatabaseMigrator()
        older.registerMigration("v1-meetings") { _ in }
        try older.migrate(queue)
        #expect(try queue.read { try older.hasBeenSuperseded($0) })
        try queue.write { db in
            try db.execute(sql: "INSERT INTO meeting (uuid, started_at, status) VALUES ('older', 2000, 'ready')")
        }
        let rows = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT uuid, consent_text_copied_at AS c FROM meeting ORDER BY uuid")
        }
        #expect(rows.map { $0["uuid"] as String } == ["newer", "older"])
        #expect(rows.map { $0["c"] as Int64? } == [1_800_000_000, nil])
    }

    // MARK: Language

    @Test func theCatalogHasNoClaimsOfInvisibility() throws {
        var root = URL(filePath: #filePath).deletingLastPathComponent()
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let forbidden = [
            "invisible", "undetectable", "niewidoczn", "niewykrywaln", "nikt się nie dowie", "no one will know",
            "nobody will know", "powiadomiono uczestników", "participants were notified",
        ]
        var checked = 0
        for (key, value) in strings {
            let entry = value as? [String: Any]
            let comment = (entry?["comment"] as? String) ?? ""
            guard (key + comment).localizedCaseInsensitiveContains("meeting") || comment.contains("consent") else {
                continue
            }
            var texts = [key]
            for (_, localization) in (entry?["localizations"] as? [String: Any]) ?? [:] {
                if let value = ((localization as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                {
                    texts.append(value)
                }
            }
            checked += 1
            for text in texts {
                for word in forbidden {
                    #expect(!text.localizedCaseInsensitiveContains(word), "\(key) contains \(word)")
                }
            }
        }
        #expect(checked > 20)
        let consent = try #require(strings[MeetingConsentTextKey.sentence] as? [String: Any])
        let localizations = try #require(consent["localizations"] as? [String: Any])
        #expect(localizations["en"] != nil && localizations["pl"] != nil)
    }
}

/// Holds the database in a write on a thread of its own, as a long rebuild does, until released. It gives up after
/// two minutes, so a caller that waits for it fails the test instead of hanging it.
private final class HeldDatabase: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let state = Mutex((held: false, gaveUp: false))

    var isHeld: Bool { state.withLock { $0.held } }
    var gaveUp: Bool { state.withLock { $0.gaveUp } }

    init(_ store: MeetingsStore) {
        let gate = gate
        Thread.detachNewThread { [self] in
            try? store.write { _ in
                state.withLock { $0.held = true }
                if gate.wait(timeout: .now() + 120) == .timedOut { state.withLock { $0.gaveUp = true } }
            }
        }
    }

    func release() { gate.signal() }
}

private enum MeetingConsentTextKey {
    static let sentence = "I'm recording this meeting with Lintel to take notes. Tell me if you object."
}
