import Foundation
import GRDB
import LintelCore
import LintelKit
import LintelPersistence

/// What a new `activity.sqlite` is filled with. Both values are taken on the main actor when the plugin is activated,
/// before any dictation can end: a dictation is counted either by the fill (made before `cutoff`) or when it ends,
/// never by both.
struct ActivityFill: Sendable {
    /// When the numbers begin; the file's `created_at`.
    var cutoff: Date
    /// The history to fill from, or `nil` to skip the fill for good.
    var history: DictationStore?

    init(cutoff: Date, history: DictationStore?) {
        self.cutoff = cutoff
        self.history = history
    }

    /// The fill is skipped when counting is off, or when the history is switched off or cannot be opened.
    @MainActor
    init(cutoff: Date, history: DictationHistory, countsWords: Bool) {
        self.init(cutoff: cutoff, history: countsWords && history.status == .ready ? history.store : nil)
    }
}

enum DictationActivityError: Error {
    /// The store was closed (the plugin deactivated or erased); it never opens the file again.
    case closed
}

/// The only owner of `Plugins/dictation/activity.sqlite`: per day the number of words and the recorded time, and
/// nothing else (spec `2026-12-23-start-screen`, "Numbers"). Plain SQLite with mode 0600, a file of its own because
/// the numbers must work without the history and without a Keychain question.
///
/// The file is made by the first call, together with its `activity_meta` row and the filled days, in one transaction;
/// so it does not matter whether that call is `prepare` or a dictation. No operation suspends inside the actor.
actor DictationActivityStore {
    static let fileName = "activity.sqlite"
    /// A written day removes the days this much older than itself.
    static let keptDays = 400

    private let directory: URL
    private let fill: ActivityFill
    private let timeZone: @Sendable () -> TimeZone
    private let changed: @Sendable () -> Void
    private var queue: DatabaseQueue?
    private var isClosed = false

    init(
        directory: URL, fill: ActivityFill,
        timeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent },
        changed: @escaping @Sendable () -> Void = {}
    ) {
        self.directory = directory
        self.fill = fill
        self.timeZone = timeZone
        self.changed = changed
    }

    /// Makes the file and fills it, once.
    func prepare() throws {
        _ = try database()
    }

    /// Counts one finished dictation on the day it ended: the words of the text that was pasted and the recorded
    /// time. A dictation without a word counts nothing.
    func count(_ entry: DictationEntry) throws {
        let database = try database()
        guard let words = DictationNoteMapping.wordCount(entry) else { return }
        let day = CalendarDay(entry.createdAt, in: timeZone())
        try database.write { db in
            try Self.add(words: words, recordedMs: entry.durationMs, to: day, in: db)
            try db.execute(
                sql: "DELETE FROM activity_day WHERE day < ?",
                arguments: [Self.text(day.adding(days: -Self.keptDays))])
        }
        changed()
    }

    /// The stored days from `first` to `last`, both included, oldest first.
    func days(from first: CalendarDay, to last: CalendarDay) throws -> [ActivityDay] {
        try database().read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT day, words, recorded_ms FROM activity_day WHERE day >= ? AND day <= ? ORDER BY day",
                arguments: [Self.text(first), Self.text(last)]
            ).compactMap { row in
                Self.day(row["day"]).map {
                    ActivityDay(day: $0, words: row["words"], recordedMs: row["recorded_ms"])
                }
            }
        }
    }

    /// "Clear Numbers": every day goes. `activity_meta` stays, so nothing is filled from the history again. A file
    /// that was never made stays unmade, unless there is a history to fill from: then it is made for its marker, or
    /// the next start would bring the cleared numbers back.
    func clear() throws {
        guard !isClosed else { throw DictationActivityError.closed }
        guard
            queue != nil || fill.history != nil
                || FileManager.default.fileExists(atPath: directory.appending(path: Self.fileName).path)
        else { return }
        try database().write { db in try db.execute(sql: "DELETE FROM activity_day") }
        changed()
    }

    /// Closes the file for good.
    func close() {
        isClosed = true
        try? queue?.close()
        queue = nil
    }

    private func database() throws -> DatabaseQueue {
        guard !isClosed else { throw DictationActivityError.closed }
        if let queue { return queue }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: Self.fileName), key: nil, migrator: Self.migrator)
        // Cleared days are overwritten instead of lingering in free pages.
        try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
        let fill = fill
        let timeZone = timeZone()
        try queue.write { db in try Self.fill(db, with: fill, timeZone: timeZone) }
        self.queue = queue
        return queue
    }

    private static func fill(_ db: Database, with fill: ActivityFill, timeZone: TimeZone) throws {
        guard try Int.fetchOne(db, sql: "SELECT count(*) FROM activity_meta") == 0 else { return }
        // A history that cannot be read now counts as off: the fill is never tried again.
        let entries = fill.history.flatMap { try? $0.liveEntries(madeBefore: fill.cutoff) }
        for entry in entries ?? [] {
            guard let words = DictationNoteMapping.wordCount(entry) else { continue }
            try add(words: words, recordedMs: entry.durationMs, to: CalendarDay(entry.createdAt, in: timeZone), in: db)
        }
        try db.execute(
            sql: "INSERT INTO activity_meta (id, created_at, fill) VALUES (1, ?, ?)",
            arguments: [fill.cutoff.timeIntervalSince1970, entries == nil ? "skipped" : "done"])
    }

    private static func add(words: Int, recordedMs: Int, to day: CalendarDay, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO activity_day (day, words, recorded_ms) VALUES (?, ?, ?)
                ON CONFLICT(day) DO UPDATE SET
                    words = words + excluded.words,
                    recorded_ms = recorded_ms + excluded.recorded_ms
                """,
            arguments: [text(day), words, max(0, recordedMs)])
    }

    /// `YYYY-MM-DD`, which sorts as the days do.
    private static func text(_ day: CalendarDay) -> String {
        String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }

    private static func day(_ text: String) -> CalendarDay? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return CalendarDay(year: parts[0], month: parts[1], day: parts[2])
    }

    /// `activity.sqlite`'s own migrator. Additive only, never edited once released
    /// (`BACKWARD_COMPATIBILITY.md` section 2).
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-activity") { db in
            try db.execute(
                sql: """
                    CREATE TABLE activity_day (
                        day TEXT PRIMARY KEY,
                        words INTEGER NOT NULL DEFAULT 0,
                        recorded_ms INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE activity_meta (
                        id INTEGER PRIMARY KEY CHECK (id = 1),
                        created_at REAL NOT NULL,
                        fill TEXT NOT NULL
                    );
                    """)
        }
        return migrator
    }
}

extension DictationStore {
    /// The live entries made before `date`, for the one-time fill. The ones in Recently deleted are left out.
    func liveEntries(madeBefore date: Date) throws -> [DictationEntry] {
        try read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM dictation_entry WHERE deleted_at IS NULL AND created_at < ?",
                arguments: [date.timeIntervalSince1970]
            ).compactMap(Self.entry)
        }
    }
}
