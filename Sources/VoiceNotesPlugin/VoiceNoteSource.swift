import CryptoKit
import Foundation
import LintelKit
import LintelNotes

/// The voice notes as Notes sees them. A note carries its exact words as one layer that nothing may edit; its title
/// is renamed here.
///
/// Absence is reported by an open database, or when there is verifiably no database (erased, lost or left empty):
/// then no note exists, as `list` says too, and Notes keeps what the user wrote as copies of removed recordings.
/// Nothing is recorded as removed then, so nothing of it is deleted. A database that cannot be read (switched off,
/// the key gone or locked away) throws, and Notes changes nothing.
///
/// A class because Notes tells a changed set of sources by identity. It holds nothing but the library.
final class VoiceNoteSource: NoteSourceRemovals {
    static let id: PluginID = "voicenotes"

    let library: VoiceNotesLibrary
    /// Makes the words again for "Try Again": the plugin's transcriber, the same as after a recording.
    private let recognize: @Sendable (UUID) async throws -> Void
    var pluginID: PluginID { Self.id }

    init(library: VoiceNotesLibrary, recognize: (@Sendable (UUID) async throws -> Void)? = nil) {
        self.library = library
        // Without a transcriber the note only waits, and the next pass takes it.
        self.recognize = recognize ?? { try await library.waitForWordsAgain($0) }
    }

    static func key(_ uuid: UUID) -> NoteKey { NoteKey(pluginID: id, id: VoiceNotesStore.name(uuid)) }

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
        let waits = await library.waits
        return NotePage(
            items: shown.map { Self.summary($0, wait: waits[$0.uuid]) }, next: next, total: page.total)
    }

    /// - Parameter wait: why a waiting note has no words yet; `nil` while nothing is known to be wrong.
    private static func summary(_ note: VoiceNoteRecord, wait: VoiceTranscriber.Wait?) -> NoteSummary {
        let state: NoteState =
            switch note.state {
            case .recording: .recording
            case .waiting:
                switch wait {
                case nil: .processing
                case .noModel: .needsModel
                case .speechDetectionFailed, .failed, .unreadableAudio, .stalled: .failed
                }
            case .partial: .partial
            case .unreadable: .failed
            case .ready, .noWords, .discarded: .ready
            }
        return NoteSummary(
            id: key(note.uuid), kind: .voice, title: note.title, startedAt: note.createdAt,
            durationMs: note.state == .recording ? nil : note.durationMs, state: state,
            notice: notice(note.state, wait: wait))
    }

    /// What Notes says about a note that is not simply ready. Every wait says why and offers to try again.
    static func notice(_ state: VoiceNoteState, wait: VoiceTranscriber.Wait?) -> NoteNotice? {
        let waiting = LocalizedStringResource("Waiting for words", comment: "Voice note: its row while it has no words")
        switch state {
        case .recording, .ready, .discarded:
            return nil
        case .waiting:
            guard let wait else { return nil }
            let message: LocalizedStringResource =
                switch wait {
                case .noModel:
                    LocalizedStringResource(
                        "There is no speech model on this Mac, so there are no words yet. The recording is kept.",
                        comment: "Voice note: waiting because no speech model is installed")
                case .stalled:
                    LocalizedStringResource(
                        "The speech model didn’t answer, so there are no words yet. The recording is kept.",
                        comment: "Voice note: waiting because the speech model did not answer in time")
                case .unreadableAudio:
                    LocalizedStringResource(
                        "Lintel couldn’t open the recording just now. It is kept.",
                        comment: "Voice note: waiting because the audio file could not be read")
                case .speechDetectionFailed, .failed:
                    LocalizedStringResource(
                        "Lintel couldn’t recognise the words yet. The recording is kept.",
                        comment: "Voice note: waiting after recognition failed")
                }
            return NoteNotice(label: waiting, message: message, canRetry: true, offersModels: wait == .noModel)
        case .noWords:
            return NoteNotice(
                label: LocalizedStringResource("No words recognised", comment: "Voice note: nothing was recognised"),
                message: LocalizedStringResource(
                    "No words recognised. The recording is kept.",
                    comment: "Voice note: nothing was recognised, where the note is read"),
                canRetry: true)
        case .partial:
            return NoteNotice(
                label: LocalizedStringResource(
                    "Part of the recording is unreadable", comment: "Voice note: its row, a damaged file"),
                message: LocalizedStringResource(
                    "A part of the recording couldn’t be read, so the words are not complete. The recording is kept.",
                    comment: "Voice note: a damaged file, where the note is read"))
        case .unreadable:
            return NoteNotice(
                label: LocalizedStringResource(
                    "Recording can’t be read", comment: "Voice note: its row, no recording to read"),
                message: LocalizedStringResource(
                    "The recording file is missing or isn’t a recording, so its words can’t be recognised.",
                    comment: "Voice note: no recording to read, where the note is read"))
        }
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
        let words = Self.wordsLayer(try store.sentences(of: uuid).map(\.sentence))
        let wait = await library.waits[uuid]
        return NoteContent(summary: Self.summary(note, wait: wait), layers: words.map { [$0] } ?? [])
    }

    /// The exact words, in paragraphs with the time of their first word; `nil` while there are none. Never editable:
    /// nothing may change what was said (spec "The note without Claude").
    static func wordsLayer(_ sentences: [NoteSentence]) -> NoteLayer? {
        let paragraphs = SpokenWords.paragraphs(of: sentences)
        guard !paragraphs.isEmpty else { return nil }
        let markdown = SpokenWords.markdown(paragraphs)
        let provenance = paragraphs.enumerated().map { NoteBlockProvenance(blockIndex: $0, startMs: $1.startMs) }
        var hasher = SHA256()
        hasher.update(data: Data(markdown.utf8))
        hasher.update(data: Data(paragraphs.map { String($0.startMs) }.joined(separator: ",").utf8))
        return NoteLayer(
            id: wordsLayerID, author: .stt, markdown: markdown, provenance: provenance,
            version: hasher.finalize().map { String(format: "%02x", $0) }.joined(), isEditable: false)
    }

    /// The layer's name in Notes (`NoteDocumentModel.wordsLayerID`; a plugin cannot import Notes).
    static let wordsLayerID = "words"

    func delete(_ key: NoteKey) async throws {
        guard let uuid = Self.uuid(key) else { return }
        try await library.remove(uuid)
    }

    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }

    func makeChanges() -> AsyncStream<Void> { library.changes.stream() }
}

/// "Try Again": the same recognition as after a recording. Words that are there stay until new ones are saved.
extension VoiceNoteSource: NoteSourceRecognizing {
    func recognizeAgain(_ key: NoteKey) async throws {
        guard let uuid = Self.uuid(key) else { throw NoteSourceError.notFound }
        try await recognize(uuid)
    }
}

/// The title is the owner's: Notes renames it here, as it renames a meeting's. A voice note has no speakers.
extension VoiceNoteSource: NoteSourceEditing {
    func renameTitle(_ key: NoteKey, to title: String) async throws {
        guard let uuid = Self.uuid(key) else { throw NoteSourceError.notFound }
        try await library.rename(uuid, to: title)
    }

    func renameSpeaker(_ key: NoteKey, speakerID: String, to name: String) async throws {
        throw NoteEditingError.unsupported
    }

    func markSelf(_ key: NoteKey, speakerID: String) async throws {
        throw NoteEditingError.unsupported
    }
}
