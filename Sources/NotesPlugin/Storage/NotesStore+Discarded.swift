import Foundation
import GRDB
import LintelKit

/// A recording that was thrown away ("Nothing heard", LIN-145).
extension NotesStore {
    /// What the user typed in the recording's My notes becomes a new note of their own, and the recording's My notes
    /// go. One transaction: a failure keeps the copy as it was, and a restart never finds the text twice. Nothing else
    /// of the recording is read, neither its words nor its notes. The text is taken as it is and never added to another
    /// note. `title` gets the recording's start.
    ///
    /// Returns the new note's key; `nil` when there is nothing to keep: no My notes, blank ones (they go), or My notes
    /// with a text set aside as a proposal (they stay, a new note would drop that text).
    func makeNoteOfTyped(
        in key: NoteKey, id: UUID = UUID(), title: (Date) -> String, now: Date
    ) throws -> NoteKey? {
        try write { db in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT d.id, d.source_started_at_ms, d.created_at, r.body_markdown
                        FROM note_doc d JOIN note_revision r ON r.id = d.head_revision_id
                        WHERE d.key = ? AND d.layer = ? AND d.source_plugin_id != 'notes'
                            AND NOT EXISTS (SELECT 1 FROM note_revision p
                                WHERE p.doc_id = d.id AND p.state = 'proposed' AND p.author = 'human')
                        ORDER BY d.id DESC LIMIT 1
                        """,
                    arguments: [key.rawValue, Self.mineLayer])
            else { return nil }
            let body: String = row["body_markdown"]
            var made: NoteKey?
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let started =
                    (row["source_started_at_ms"] as Int64?).map(NoteTime.date(milliseconds:))
                    ?? Date(timeIntervalSince1970: row["created_at"])
                let note = NoteKey(pluginID: Self.manualPluginID, id: id.uuidString.lowercased())
                try Self.insertDocument(
                    Self.manualDocument(key: note, body: body, title: Self.cleanTitle(title(started)), now: now),
                    in: db)
                made = note
            }
            try deleteRows([row["id"]], in: db)
            return made
        }
    }
}
