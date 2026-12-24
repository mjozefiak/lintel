import Foundation
import GRDB
import LintelAudio

/// What happens to audio folders no meeting row owns (a crash between the row and the folder, a failed removal, a
/// database that was lost or restored from an older copy). The one place that says it: they are set aside,
/// encrypted as they are, for at least thirty days (`SetAsideAudio`), come back when their row is back and are
/// deleted afterwards. The retention job runs it on every pass, the first one right after recovery.
///
/// The library also calls `restore` before recovery, which judges a meeting by its folder.
///
/// A folder is set aside only when no meeting row has its uuid, no live meeting of this process has it and it was
/// last written more than `grace` ago. The folders are listed before the rows are read, so a meeting that starts in
/// between is not a candidate. When the rows cannot be read nothing is moved or deleted.
struct OrphanSpoolSweep: Sendable {
    /// Counts only.
    struct Report: Equatable, Sendable {
        var setAside = 0
        var restored = 0
        var deleted = 0
        var failed = 0
    }

    static let grace: TimeInterval = 3600

    var spool: SpoolStorage
    var aside: SetAsideAudio
    /// The store's own read, except in a test that steps in between.
    var knownMeetingUUIDs: @Sendable (MeetingsStore) throws -> Set<String> = { try $0.allMeetingUUIDs() }

    /// Only the way back: every folder set aside whose row the database has. Returns how many went back.
    @discardableResult
    func restore(store: MeetingsStore, now: Date) throws -> Int {
        let entries = aside.entries()
        guard !entries.isEmpty else { return 0 }
        let known = Set(try knownMeetingUUIDs(store).map { $0.lowercased() })
        return entries.filter { known.contains($0.uuid) && bringBack($0, store: store, now: now) }.count
    }

    /// The row before the folder: when either step fails the folder is still aside, and a later pass does both again.
    private func bringBack(_ entry: SetAsideAudio.Entry, store: MeetingsStore, now: Date) -> Bool {
        guard (try? store.audioComesBack(uuid: entry.uuid)) != nil else { return false }
        return aside.putBack(entry, now: now)
    }

    @discardableResult
    func run(store: MeetingsStore, liveMeetingIDs: Set<Int64> = [], now: Date) throws -> Report {
        let folders = Set(spool.spoolFolderNames().map { $0.lowercased() })
        let entries = aside.entries()
        var report = Report()
        guard !folders.isEmpty || !entries.isEmpty else { return report }
        let known = Set(
            try knownMeetingUUIDs(store).union(store.uuids(ofMeetings: liveMeetingIDs)).map { $0.lowercased() })

        let cutoff = now.addingTimeInterval(-Self.grace)
        for name in spool.spools(writtenBefore: cutoff, among: folders.subtracting(known)) {
            do {
                try aside.take(name, at: now)
                report.setAside += 1
            } catch {
                report.failed += 1
            }
        }
        for entry in entries {
            if known.contains(entry.uuid) {
                if bringBack(entry, store: store, now: now) { report.restored += 1 }
            } else {
                let entry = aside.looked(at: entry, now: now)
                if entry.isExpired(at: now), aside.remove(entry) { report.deleted += 1 }
            }
        }
        return report
    }
}

extension MeetingsStore {
    func uuids(ofMeetings ids: Set<Int64>) throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        return try read { db in
            let marks = ids.map { _ in "?" }.joined(separator: ",")
            return Set(
                try String.fetchAll(
                    db, sql: "SELECT uuid FROM meeting WHERE id IN (\(marks))",
                    arguments: StatementArguments(Array(ids))))
        }
    }
}
