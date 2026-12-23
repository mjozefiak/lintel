import Foundation
import GRDB

extension MeetingsStore {
    /// Which of these meetings (by uuid) exist and are not in Recently deleted.
    func liveMeetings(withUUIDs uuids: Set<String>) throws -> Set<String> {
        guard !uuids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: uuids.count).joined(separator: ", ")
        return try read { db in
            Set(
                try String.fetchAll(
                    db, sql: "SELECT uuid FROM meeting WHERE deleted_at IS NULL AND uuid IN (\(marks))",
                    arguments: StatementArguments(Array(uuids))))
        }
    }
}
