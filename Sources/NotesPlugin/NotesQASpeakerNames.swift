import Foundation
import LintelKit
import Synchronization

#if DEBUG

/// `plugins.notes.qaSpeakerSuggestion=on` (with `--qa-notes`): the fixture meetings' speakers with a name
/// suggestion and a long applied name, answered in memory, so a QA run can press Yes and No in the transcript
/// (speaker names, step 1.6b). Invented names only. Not a contract.
final class NotesQASpeakerNames: Sendable {
    /// Kasia's long name shows the speaker column at its width (#362); speaker 2 waits for "Marek?".
    static let initialSpeakers = [
        NoteSpeaker(id: "1", name: "Katarzyna Nowakowska", nameStatus: .applied, canMarkSelf: true),
        NoteSpeaker(id: "2", name: "Speaker 2", nameStatus: .suggested, suggestion: "Marek", canMarkSelf: true),
        NoteSpeaker(id: "3", name: "You", isSelf: true),
    ]

    struct Stale: Error {}

    private let state = Mutex(NotesQASpeakerNames.initialSpeakers)
    private let marks = Mutex<[UUID: [NoteSpeaker]]>([:])
    /// A speaker as a rename found them, and the name it gave.
    private let renames = Mutex<[UUID: (before: NoteSpeaker, name: String)]>([:])
    /// Who a merged speaker's lines belong to now.
    private let merged = Mutex<[String: String]>([:])

    var speakers: [NoteSpeaker] { state.withLock { $0 } }

    /// Yes: the suggestion becomes the name. Throws when the speaker no longer suggests `name`, like the owner.
    func confirm(speakerID: String, name: String) throws {
        try state.withLock { speakers in
            guard let index = speakers.firstIndex(where: { $0.id == speakerID && $0.suggestion == name }) else {
                throw Stale()
            }
            speakers[index].name = name
            speakers[index].nameStatus = .confirmed
            speakers[index].suggestion = nil
        }
    }

    /// No: the suggestion goes, the shown name stays.
    func reject(speakerID: String, name: String) throws {
        try state.withLock { speakers in
            guard let index = speakers.firstIndex(where: { $0.id == speakerID && $0.suggestion == name }) else {
                throw Stale()
            }
            speakers[index].nameStatus = .confirmed
            speakers[index].suggestion = nil
        }
    }

    func rename(speakerID: String, to name: String) throws {
        try state.withLock { speakers in
            guard let index = speakers.firstIndex(where: { $0.id == speakerID }) else { throw Stale() }
            speakers[index].name = name
            speakers[index].nameStatus = .confirmed
            speakers[index].suggestion = nil
        }
    }

    /// `rename` with the mark `undoRename` takes.
    func renameRecording(_ speakerID: String, to name: String) throws -> UUID {
        guard let before = speakers.first(where: { $0.id == speakerID }) else { throw Stale() }
        try rename(speakerID: speakerID, to: name)
        let token = UUID()
        renames.withLock { $0[token] = (before, name) }
        return token
    }

    func undoRename(_ token: UUID) throws {
        guard let (before, name) = renames.withLock({ $0.removeValue(forKey: token) }) else { throw Stale() }
        try state.withLock { speakers in
            guard let index = speakers.firstIndex(where: { $0.id == before.id && $0.name == name }) else {
                throw Stale()
            }
            speakers[index].name = before.name
            speakers[index].nameStatus = before.nameStatus
            speakers[index].suggestion = before.suggestion
        }
    }

    /// The owner's rule in short: another speaker with that name, whatever its case.
    func holder(of name: String, besides speakerID: String) -> String? {
        speakers.first { $0.id != speakerID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id
    }

    func merge(speakerID: String, into targetID: String) throws {
        try state.withLock { speakers in
            guard speakers.contains(where: { $0.id == targetID }),
                let index = speakers.firstIndex(where: { $0.id == speakerID })
            else { throw Stale() }
            speakers.remove(at: index)
        }
        merged.withLock { $0[speakerID] = targetID }
    }

    /// The layers with the lines of merged speakers given to the ones who stayed.
    func relinked(_ layers: [NoteLayer]) -> [NoteLayer] {
        let merged = merged.withLock { $0 }
        return layers.map { layer in
            var layer = layer
            layer.provenance = layer.provenance.map { block in
                var block = block
                if let speaker = block.speakerID, let target = merged[speaker] { block.speakerID = target }
                return block
            }
            return layer
        }
    }

    /// "This is me" moves the flag; the mark puts the speakers back as they were.
    func markSelf(speakerID: String) throws -> NoteSelfMark {
        let before = try state.withLock { speakers -> [NoteSpeaker] in
            guard speakers.contains(where: { $0.id == speakerID && $0.canMarkSelf }) else { throw Stale() }
            let before = speakers
            for index in speakers.indices {
                speakers[index].isSelf = speakers[index].id == speakerID
                speakers[index].canMarkSelf = !speakers[index].isSelf
            }
            return before
        }
        let mark = NoteSelfMark()
        marks.withLock { $0[mark.token] = before }
        return mark
    }

    func undo(_ mark: NoteSelfMark) throws {
        guard let before = marks.withLock({ $0.removeValue(forKey: mark.token) }) else { throw Stale() }
        state.withLock { $0 = before }
    }

    /// The fixture sources with the meetings' one made editable over a shared set of speakers.
    static func editable(_ sources: [any NoteSource]) -> [any NoteSource] {
        let names = NotesQASpeakerNames()
        return sources.map { source in
            guard let fixture = source as? NotesQAFixtureSource, fixture.pluginID == "meetings" else { return source }
            return NotesQAEditableMeetings(base: fixture, names: names)
        }
    }
}

/// The meetings fixture source with the speakers of `NotesQASpeakerNames`: the speaker answers, renames and
/// "This is me" work in memory. A title rename does nothing here.
struct NotesQAEditableMeetings: NoteSourceEditing {
    let base: NotesQAFixtureSource
    let names: NotesQASpeakerNames

    var pluginID: PluginID { base.pluginID }

    func list(matching query: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        try await base.list(matching: query, after: after, limit: limit)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await base.exists(keys) }

    func content(for key: NoteKey) async throws -> NoteContent? {
        guard var content = try await base.content(for: key) else { return nil }
        if !content.speakers.isEmpty {
            content.speakers = names.speakers
            content.layers = names.relinked(content.layers)
        }
        return content
    }

    func delete(_ key: NoteKey) async throws { try await base.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { base.actions(for: key) }
    func makeChanges() -> AsyncStream<Void> { base.makeChanges() }

    func renameTitle(_ key: NoteKey, to: String) async throws {}
    func renameSpeaker(_ key: NoteKey, speakerID: String, to name: String) async throws {
        try names.rename(speakerID: speakerID, to: name)
    }

    func speakerHolding(_ key: NoteKey, name: String, besides speakerID: String) async throws -> String? {
        names.holder(of: name, besides: speakerID)
    }

    func renameSpeakerUndoably(_ key: NoteKey, speakerID: String, to name: String) async throws
        -> NoteRenameMark?
    {
        NoteRenameMark(token: try names.renameRecording(speakerID, to: name))
    }

    func undoRenameSpeaker(_ key: NoteKey, _ mark: NoteRenameMark) async throws {
        try names.undoRename(mark.token)
    }

    func mergeSpeakers(_ key: NoteKey, speakerID: String, into targetSpeakerID: String) async throws {
        try names.merge(speakerID: speakerID, into: targetSpeakerID)
    }

    func markSelf(_ key: NoteKey, speakerID: String) async throws {
        _ = try names.markSelf(speakerID: speakerID)
    }

    func markSelfUndoably(_ key: NoteKey, speakerID: String) async throws -> NoteSelfMark? {
        try names.markSelf(speakerID: speakerID)
    }

    func undoMarkSelf(_ key: NoteKey, _ mark: NoteSelfMark) async throws {
        try names.undo(mark)
    }

    func confirmSpeakerName(_ key: NoteKey, speakerID: String, name: String) async throws {
        try names.confirm(speakerID: speakerID, name: name)
    }

    func rejectSpeakerName(_ key: NoteKey, speakerID: String, name: String) async throws {
        try names.reject(speakerID: speakerID, name: name)
    }
}
#endif
