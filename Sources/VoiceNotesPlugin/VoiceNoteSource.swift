import Foundation
import LintelKit

/// The voice notes as Notes sees them. A note carries no layer yet (the words layer comes with the first screens),
/// so nothing in Notes can edit one.
///
/// Absence is reported by an open database, or when there is verifiably no database (erased, lost or left empty):
/// then no note exists, as `list` says too, and Notes keeps what the user wrote as copies of removed recordings.
/// Nothing is recorded as removed then, so nothing of it is deleted. A database that cannot be read (switched off,
/// the key gone or locked away) throws, and Notes changes nothing.
struct VoiceNoteSource: NoteSourceRemovals {
    static let id: PluginID = "voicenotes"

    let library: VoiceNotesLibrary
    var pluginID: PluginID { Self.id }

    private static func key(_ uuid: UUID) -> NoteKey { NoteKey(pluginID: id, id: VoiceNotesStore.name(uuid)) }

    private static func uuid(_ key: NoteKey) -> UUID? {
        key.pluginID == id ? UUID(uuidString: key.id) : nil
    }

    /// `nil` when there is verifiably no database.
    private func store() async throws -> VoiceNotesStore? { try await library.existing()?.store }

    func list(matching query: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        // Nothing recorded yet is an empty list, not a source that cannot be read.
        guard let opened = try await library.existing() else { return NotePage() }
        var match: String?
        if let query, !query.isEmpty {
            guard let words = VoiceFullText.match(query.raw) else { return NotePage() }
            match = words
        }
        let parts = after?.token.split(separator: ":").compactMap { Int64($0) } ?? []
        let cursor = parts.count == 2 ? (createdAt: parts[0], rowID: parts[1]) : nil
        let size = max(1, limit)
        let page = try opened.store.notes(match: match, after: cursor, limit: size + 1)
        let shown = page.notes.prefix(size)
        var next: NoteCursor?
        if page.notes.count > size, let last = shown.last {
            next = NoteCursor(token: "\(VoiceNotesStore.milliseconds(last.createdAt)):\(last.rowID)")
        }
        return NotePage(items: shown.map(Self.summary), next: next, total: page.total)
    }

    private static func summary(_ note: VoiceNoteRecord) -> NoteSummary {
        let state: NoteState =
            switch note.state {
            case .recording: .recording
            case .waiting: .processing
            case .ready, .noWords, .discarded: .ready
            }
        return NoteSummary(
            id: key(note.uuid), kind: .voice, title: note.title, startedAt: note.createdAt,
            durationMs: note.state == .recording ? nil : note.durationMs, state: state)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        guard let store = try await store() else { return [] }
        let found = try store.existing(among: keys.compactMap(Self.uuid))
        return Set(keys.filter { Self.uuid($0).map(found.contains) ?? false })
    }

    func removedKeys(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        guard let store = try await store() else { return [] }
        let found = try store.removed(among: keys.compactMap(Self.uuid))
        return Set(keys.filter { Self.uuid($0).map(found.contains) ?? false })
    }

    func content(for key: NoteKey) async throws -> NoteContent? {
        guard let store = try await store(), let uuid = Self.uuid(key), let note = try store.note(uuid) else {
            return nil
        }
        return NoteContent(summary: Self.summary(note))
    }

    func delete(_ key: NoteKey) async throws {
        guard let uuid = Self.uuid(key) else { return }
        try await library.remove(uuid)
    }

    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }

    func makeChanges() -> AsyncStream<Void> { library.changes.stream() }
}
