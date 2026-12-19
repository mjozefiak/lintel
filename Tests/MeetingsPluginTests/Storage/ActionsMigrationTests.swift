import Foundation
import GRDB
import LintelKit
import LintelPersistence
import Testing

@testable import MeetingsPlugin

/// Migration `v6-actions` (spec `2026-12-09-post-meeting-actions`, Data Model): the action columns of `meeting` and
/// the table `meeting_action`. All data is synthetic.
@Suite struct ActionsMigrationTests {
    private static let earlier = [
        "v1-meetings", "v2-consent", "v3-notes-provider", "v4-notes-awaiting-model", "v4-trash", "v5-speaker-names",
    ]

    /// A database in the schema after `v5-speaker-names` with a row in every table (the full-text indexes are filled
    /// by their triggers).
    private func previousDatabase() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue, upTo: "v5-speaker-names")
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting (id, uuid, started_at, ended_at, duration_ms, title, status, speaker_mode,
                        audio_state, notes_markdown, notes_status, notes_provider, notes_awaiting_model, deleted_at)
                    VALUES
                        (1, 'old-a', 1000, 1100, 100, 'Synthetic title', 'ready', 'diarized', 'kept',
                            'Synthetic notes', 'ok', 'claude-code', 0, NULL),
                        (2, 'old-b', 2000, NULL, 0, NULL, 'incomplete', 'none', 'spool', NULL, 'none', NULL, 1, 3000.5);
                    INSERT INTO meeting_speaker (id, meeting_id, label, is_self, source_channel, name_source,
                        name_status, suggested_name, rejected_names)
                    VALUES (1, 1, 'Anna Testowa', 0, 'system', 'user', 'confirmed', NULL, '["Marek"]');
                    INSERT INTO meeting_segment (id, meeting_id, channel, start_ms, end_ms, speaker_id, text)
                    VALUES (1, 1, 'system', 0, 1000, 1, 'Synthetic zażółć text');
                    INSERT INTO meeting_name_evidence (id, meeting_id, speaker_id, source, name, kind, segment_id,
                        start_ms, end_ms, strength)
                    VALUES (1, 1, 1, 'transcript', 'Anna Testowa', NULL, 1, 0, 1000, 0.5);
                    """)
        }
        return queue
    }

    private static let tables = ["meeting", "meeting_speaker", "meeting_segment", "meeting_name_evidence"]

    private func dump(_ queue: DatabaseQueue) throws -> [String: [[String: DatabaseValue]]] {
        try queue.read { db in
            var result: [String: [[String: DatabaseValue]]] = [:]
            for table in Self.tables {
                result[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY id").map { row in
                    Dictionary(uniqueKeysWithValues: row.map { ($0.0, $0.1) })
                }
            }
            return result
        }
    }

    @Test func aDatabaseFromBeforeTheMigrationKeepsEveryRowAndHasNoActions() throws {
        let queue = try previousDatabase()
        let before = try dump(queue)
        try MeetingsStore.migrator.migrate(queue)
        let applied = try queue.read { try MeetingsStore.migrator.appliedIdentifiers($0) }
        #expect(applied == Set(Self.earlier + ["v6-actions"]))

        let after = try dump(queue)
        for table in Self.tables {
            let old = try #require(before[table])
            let new = try #require(after[table])
            #expect(old.count == new.count, "\(table)")
            for (oldRow, newRow) in zip(old, new) {
                for (column, value) in oldRow { #expect(newRow[column] == value, "\(table).\(column)") }
            }
        }
        let meetings = try queue.read { db in
            try Row.fetchAll(
                db,
                sql:
                    "SELECT actions_status, actions_writer, actions_prompt_version, actions_seen_at FROM meeting")
        }
        #expect(meetings.allSatisfy { ($0["actions_status"] as String) == "none" })
        #expect(
            meetings.allSatisfy {
                ($0["actions_writer"] as String?) == nil && ($0["actions_prompt_version"] as String?) == nil
                    && ($0["actions_seen_at"] as Double?) == nil
            })
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == 0)
        let store = MeetingsStore(database: queue)
        #expect(try store.searchSegments("zazolc", limit: 5) == [1])
        #expect(try store.searchNotes("notes", limit: 5) == [1])
        #expect(try store.actions(meetingID: 1).isEmpty)
        #expect(try store.actionsStatus(of: 1) == ActionsStatus.none)
    }

    @Test func aFreshDatabaseHasTheColumnsIndexesAndForeignKeys() throws {
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        let columns = try queue.read { try Row.fetchAll($0, sql: "PRAGMA table_info(meeting_action)") }
        #expect(
            columns.map { "\($0["name"] as String) \($0["type"] as String) \($0["notnull"] as Int)" } == [
                "id INTEGER 0", "uuid TEXT 1", "meeting_id INTEGER 1", "ordinal INTEGER 1", "kind TEXT 1",
                "connector TEXT 1", "tool_name TEXT 0", "schema_fingerprint TEXT 0", "origin TEXT 1", "state TEXT 1",
                "failure TEXT 0", "title TEXT 1", "quote TEXT 0", "quote_segment_id INTEGER 0",
                "speaker_id INTEGER 0", "speaker_role TEXT 0", "speaker_name TEXT 0", "chosen_owner TEXT 0",
                "task_ordinal INTEGER 0",
                "task_hash TEXT 0", "proposed_json TEXT 1", "edited_json TEXT 0", "flags_json TEXT 1",
                "receipt_json TEXT 0", "hold_until REAL 0", "hold_token TEXT 0",
                "started_at REAL 0", "decided_at REAL 0", "done_at REAL 0",
                "created_at REAL 1",
            ])
        let defaults = Dictionary(
            uniqueKeysWithValues: columns.map { ($0["name"] as String, $0["dflt_value"] as String?) })
        #expect(defaults["origin"] == "'detected'")
        #expect(defaults["flags_json"] == "'{}'")

        let meeting = try queue.read { try Row.fetchAll($0, sql: "PRAGMA table_info(meeting)") }
            .filter { ($0["name"] as String).hasPrefix("actions_") }
        #expect(
            meeting.map { "\($0["name"] as String) \($0["type"] as String) \($0["notnull"] as Int)" } == [
                "actions_status TEXT 1", "actions_writer TEXT 0", "actions_prompt_version TEXT 0",
                "actions_seen_at REAL 0",
            ])
        #expect((meeting.first?["dflt_value"] as String?) == "'none'")

        let keys = try queue.read { try Row.fetchAll($0, sql: "PRAGMA foreign_key_list(meeting_action)") }
        let rules = Dictionary(
            uniqueKeysWithValues: keys.map {
                ($0["from"] as String, "\($0["table"] as String) \($0["on_delete"] as String)")
            })
        #expect(
            rules == [
                "meeting_id": "meeting CASCADE", "speaker_id": "meeting_speaker SET NULL",
                "quote_segment_id": "meeting_segment SET NULL",
            ])

        func index(_ name: String) throws -> String {
            let sql = try queue.read {
                try String.fetchOne($0, sql: "SELECT sql FROM sqlite_master WHERE name = ?", arguments: [name])
            }
            return try #require(sql).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        #expect(
            try index("meeting_action_on_meeting")
                == "CREATE INDEX meeting_action_on_meeting ON meeting_action(meeting_id, ordinal)")
        #expect(
            try index("meeting_action_waiting")
                == "CREATE INDEX meeting_action_waiting ON meeting_action(state) "
                + "WHERE state IN ('ready','needsYou','failed','unknownOutcome')")
        #expect(
            try index("meeting_action_on_segment")
                == "CREATE INDEX meeting_action_on_segment ON meeting_action(quote_segment_id) "
                + "WHERE quote_segment_id IS NOT NULL")
        #expect(
            try index("meeting_action_on_speaker")
                == "CREATE INDEX meeting_action_on_speaker ON meeting_action(speaker_id) WHERE speaker_id IS NOT NULL")
    }

    /// Every deleted sentence and speaker makes SQLite look for the actions that point at it
    /// (`ON DELETE SET NULL`). Without an index that is a scan of `meeting_action` per deleted row, so deleting
    /// meetings would be quadratic. The plan is the app's own SQLite's.
    @Test(arguments: [
        ("meeting_segment", "meeting_action_on_segment (quote_segment_id=?)"),
        ("meeting_speaker", "meeting_action_on_speaker (speaker_id=?)"),
    ])
    func deletingASentenceOrASpeakerFindsItsActionsByIndex(table: String, lookup: String) throws {
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        let plan = try queue.write { db in
            #expect(try Bool.fetchOne(db, sql: "PRAGMA foreign_keys") == true)
            return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN DELETE FROM \(table) WHERE id = 1")
                .map { $0["detail"] as String }
        }
        #expect(!plan.contains { $0.hasPrefix("SCAN meeting_action") }, "\(plan)")
        #expect(plan.contains { $0.hasPrefix("SEARCH meeting_action ") && $0.hasSuffix(lookup) }, "\(plan)")
    }

    /// `origin = 'manual'` rows accept a NULL quote and speaker role; `detected` rows do not.
    @Test(arguments: [
        ("detected", "'Synthetic quote'", "'other'", true), ("detected", "NULL", "'other'", false),
        ("detected", "'Synthetic quote'", "NULL", false), ("detected", "NULL", "NULL", false),
        ("manual", "NULL", "NULL", true),
    ])
    func onlyAManualRowMayLackItsQuoteAndSpeakerRole(origin: String, quote: String, role: String, accepted: Bool)
        throws
    {
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        try queue.write { try $0.execute(sql: "INSERT INTO meeting (id, uuid, started_at) VALUES (1, 'm', 1)") }
        let sql = """
            INSERT INTO meeting_action (uuid, meeting_id, ordinal, kind, connector, origin, state, title, quote,
                speaker_role, proposed_json, created_at)
            VALUES ('a', 1, 0, 'mail', 'google', '\(origin)', 'ready', 'Synthetic', \(quote), \(role), '{}', 1)
            """
        if accepted {
            try queue.write { try $0.execute(sql: sql) }
        } else {
            #expect(throws: DatabaseError.self) { try queue.write { try $0.execute(sql: sql) } }
        }
        #expect(
            try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == (accepted ? 1 : 0))
    }

    @Test func theMigrationIsRegisteredLast() {
        #expect(MeetingsStore.migrator.migrations == Self.earlier + ["v6-actions"])
    }

    /// The rollback note: an older build, whose migrator has never heard of `v6-actions`, opens the migrated database
    /// without touching it, and deleting a meeting there still removes its actions.
    @Test func anOlderBuildStillOpensTheDatabaseAndItsDeletesTakeTheActionsAlong() throws {
        let queue = try previousDatabase()
        try MeetingsStore.migrator.migrate(queue)
        try queue.write {
            try $0.execute(
                sql: """
                    INSERT INTO meeting_action (uuid, meeting_id, ordinal, kind, connector, origin, state, title,
                        proposed_json, created_at)
                    VALUES ('a', 1, 0, 'record', 'hubspot', 'manual', 'ready', 'Synthetic', '{}', 1)
                    """)
        }
        var older = DatabaseMigrator()
        for name in Self.earlier {
            older.registerMigration(name) { _ in Issue.record("an applied migration ran again") }
        }
        try older.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == 1)
        try queue.write { try $0.execute(sql: "DELETE FROM meeting WHERE id = 1") }
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == 0)
    }

    /// A database a newer Lintel migrated opens; its actions are read and never written. The rest of the library
    /// behaves as before (Meetings has no read-only rule of its own).
    @Test func aNewerSchemaOpensWithReadOnlyActions() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appending(path: "meetings")
        let first = try MeetingsStore.open(in: folder, keys: testKeys())
        let meeting = try first.insertMeeting(uuid: "m", startedAt: .now, speechModelID: "model", status: .ready)
        let content = NewActionContent(
            kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Synthetic",
            fields: [StoredActionField(id: ActionFieldID(rawValue: "body"), type: .longText, value: .empty)])
        let uuid = try #require(try first.insertManualAction(meeting, content: content, at: .now))
        try first.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        try first.close()

        let store = try MeetingsStore.open(in: folder, keys: testKeys())
        defer { try? store.close() }
        let before = try #require(try store.action(uuid: uuid))
        #expect(try store.actions(meetingID: meeting) == [before])
        #expect(try store.actionInbox(limit: 10) == [before])
        #expect(try store.actionsStatus(of: meeting) == ActionsStatus.none)

        let field = ActionFieldID(rawValue: "body")
        let writes: [(String, () throws -> Void)] = [
            ("beginDetection", { _ = try store.beginDetection(meeting) }),
            (
                "finishDetection",
                { _ = try store.finishDetection(meeting, actions: [], writer: "w", promptVersion: "p", at: .now) }
            ),
            ("settleDetection", { _ = try store.settleDetection(meeting, as: .failed) }),
            ("recoverInterruptedDetection", { _ = try store.recoverInterruptedDetection() }),
            ("markActionsSeen", { try store.markActionsSeen(meeting, at: .now) }),
            ("insertManualAction", { _ = try store.insertManualAction(meeting, content: content, at: .now) }),
            ("editActionField", { _ = try store.editActionField(uuid, field: field, value: .text("x")) }),
            ("chooseActionAccount", { _ = try store.chooseActionAccount(uuid, accountID: "a") }),
            ("chooseActionOwner", { _ = try store.chooseActionOwner(uuid, owner: "self") }),
            ("setActionReadiness", { _ = try store.setActionReadiness(uuid, .needsYou) }),
            ("answerReportedWithdrawal", { _ = try store.answerReportedWithdrawal(uuid) }),
            ("holdAction", { _ = try store.holdAction(uuid, until: .now, at: .now) }),
            ("cancelHeldAction", { _ = try store.cancelHeldAction(uuid) }),
            ("recordActionCheckpoint", { _ = try store.recordActionCheckpoint(uuid, .enabledInZapier) }),
            ("startAction", { _ = try store.startAction(uuid, at: .now) }),
            ("startHeldAction", { _ = try store.startHeldAction(uuid, token: UUID(), at: .now) }),
            ("completeAction", { _ = try store.completeAction(uuid, receipt: ActionReceipt(completedAt: .now)) }),
            (
                "completeAction with a contradictory receipt",
                {
                    _ = try store.completeAction(
                        uuid, receipt: ActionReceipt(completedAt: .now), webhookID: "hook", localEvent: true)
                }
            ),
            ("failAction", { _ = try store.failAction(uuid, failure: .offline) }),
            ("finishActionAsDraft", { _ = try store.finishActionAsDraft(uuid, at: .now) }),
            ("reopenEventAction", { _ = try store.reopenEventAction(uuid) }),
            ("dismissAction", { _ = try store.dismissAction(uuid, at: .now) }),
            ("restoreAction", { _ = try store.restoreAction(uuid, as: .ready) }),
            ("recoverInterruptedActions", { _ = try store.recoverInterruptedActions() }),
        ]
        for (name, write) in writes {
            #expect(throws: MeetingsStoreError.schemaNewer, "\(name)") { try write() }
        }
        #expect(try store.action(uuid: uuid) == before)
        try store.setTitle(meeting, title: "Still writable")
    }

    /// The rule for a newer schema: the app never updates or inserts action rows itself; the foreign keys may still
    /// delete rows with a permanently deleted meeting and clear a speaker or segment reference when that speaker or
    /// segment is deleted. Checked on every path that would move an action: the trash, the restore, the speaker
    /// merge, a second diarization and the permanent delete.
    @Test func onANewerSchemaTheAppNeverWritesActionRowsAndOnlyForeignKeysChangeThem() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appending(path: "meetings")
        let first = try MeetingsStore.open(in: folder, keys: testKeys())
        let meeting = try first.insertMeeting(uuid: "m", startedAt: .now, speechModelID: "model", status: .ready)
        let source = try first.insertSpeaker(meetingID: meeting, label: "Anna", isSelf: false, channel: .system)
        let target = try first.insertSpeaker(meetingID: meeting, label: "Marek", isSelf: false, channel: .system)
        let segment = try first.insertSegment(
            meetingID: meeting, channel: .system, startMs: 0, endMs: 1000, text: "I will send it", speakerID: source)
        let content = NewActionContent(
            kind: .mail, connector: ConnectorID(rawValue: "google"), title: "Synthetic",
            fields: [StoredActionField(id: ActionFieldID(rawValue: "subject"), type: .text, value: .text("Offer"))])
        func detected(by speaker: Int64) -> DetectedAction {
            DetectedAction(
                content: content,
                evidence: ActionEvidence(
                    quote: "I will send it", segmentID: segment, speakerID: speaker, speakerName: "Anna",
                    speakerRole: .other),
                taskRef: nil)
        }
        _ = try first.beginDetection(meeting)
        let uuids = try #require(
            try first.finishDetection(
                meeting, actions: [detected(by: source), detected(by: target)], writer: "w", promptVersion: "p",
                at: .now))
        _ = try first.holdAction(uuids[0], until: Date(timeIntervalSinceNow: 60), at: .now)
        // The user's name: a second diarization on a writable schema would take the action along.
        try first.renameSpeaker(target, label: "Marek Testowy")
        try first.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        try first.close()

        let store = try MeetingsStore.open(in: folder, keys: testKeys())
        defer { try? store.close() }
        /// Every column of both rows, so no write of the app goes unnoticed.
        func stored() throws -> [[String: DatabaseValue]] {
            try store.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM meeting_action ORDER BY ordinal").map { row in
                    Dictionary(uniqueKeysWithValues: row.map { ($0.0, $0.1) })
                }
            }
        }
        let before = try stored()
        #expect(before.map { $0["state"] } == ["holding".databaseValue, "ready".databaseValue])

        #expect(try store.trash(uuid: "m", at: .now) != .missing)
        #expect(try stored() == before)
        #expect(try store.restore(uuids: ["m"]).isEmpty)
        #expect(try store.trashAll(at: .now).moved == 1)
        #expect(try store.restore(uuids: ["m"]).isEmpty)
        #expect(try stored() == before)

        // The merge deletes the source speaker: the foreign key clears that one reference and nothing else moves.
        var expected = before
        try store.mergeSpeaker(source, into: target, meetingID: meeting)
        expected[0]["speaker_id"] = .null
        #expect(try stored() == expected)

        // A second diarization replaces every speaker of the meeting, with the same effect on the other card.
        try store.applySpeakerPlan(
            SpeakerPlan(
                mode: .diarized, speakers: [.init(label: "New", isSelf: false, channel: .system)],
                assignments: [segment: 0]),
            meetingID: meeting, diarizationModelID: "model")
        expected[1]["speaker_id"] = .null
        #expect(try stored() == expected)

        // A deleted sentence clears its reference the same way.
        try store.write { try $0.execute(sql: "DELETE FROM meeting_segment WHERE id = ?", arguments: [segment]) }
        for index in expected.indices { expected[index]["quote_segment_id"] = .null }
        #expect(try stored() == expected)

        try store.deleteMeetings([meeting])
        #expect(try stored().isEmpty)
    }
}
