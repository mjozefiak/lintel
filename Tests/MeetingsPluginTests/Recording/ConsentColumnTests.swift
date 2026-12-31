import Foundation
import GRDB
import Testing

@testable import MeetingsPlugin

/// "Copy message" is gone (LIN-145, Q2): nothing copies the sentence or stores when it was copied. The reminder
/// stays, and so do the column, its migration and the times already stored.
@MainActor
@Suite struct ConsentColumnTests {
    @Test func theReminderStaysAndOffersOnlyStop() {
        var recording = MeetingHUDState.Recording()
        recording.showsConsent = true
        let state = MeetingHUDState.recording(recording)
        #expect(state.pill().live.first == .words("Tell people you are recording"))
        #expect(state.actions == [.stop])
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
        for gone in ["Copy message", "Message copied at %@"] {
            #expect(strings[gone] == nil, "\(gone) is still in the catalog")
        }
    }
}
