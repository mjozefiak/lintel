import Foundation
import LintelCore
import LintelKit
import Synchronization

/// Why a `MeetingNoteSource` call could not answer. The contract says any thrown error from `list`, `exists`
/// and `content` means "unknown": the consumer never reads it as "the note is gone".
enum MeetingNoteSourceError: Error, Equatable {
    /// The library is closed, unavailable (Keychain), failed or the plugin is switched off.
    case storeUnavailable
    /// The key is not `meetings:<uuid>` of a meeting, or the cursor is not one this source made.
    case invalidArgument
    /// The meeting or speaker is not there.
    case notFound
    /// The meeting is being recorded or processed.
    case active
    /// The action cannot run now.
    case unavailable
}

/// Tells every reader of `makeChanges()` that something in the library changed. One stream per call, newest
/// signal only; `finishAll()` ends them all (the plugin was deactivated) and later calls start fresh streams.
final class NoteChangeHub: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    func makeStream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func notify() {
        let all = continuations.withLock { Array($0.values) }
        for continuation in all { continuation.yield() }
    }

    func finishAll() {
        let all = continuations.withLock { state in
            defer { state.removeAll() }
            return Array(state.values)
        }
        for continuation in all { continuation.finish() }
    }
}

extension Clock where Duration == Swift.Duration {
    /// How long it has been since this call, on this clock.
    fileprivate func stopwatch() -> @Sendable () -> Duration {
        let start = now
        return { start.duration(to: now) }
    }
}

/// The meetings library as a Notes source: keys `meetings:<uuid>`, layers `notes` and `transcript`. Reads
/// follow the open store; while it is not open (plugin off, Keychain locked or denied, failed, not yet opened)
/// `list`, `exists` and `content` throw, and only an open store reports a meeting as absent.
///
/// It is also the Recently deleted of the meetings (`NoteSourceTrash`): `list` and every search leave a trashed
/// meeting out, while `exists` and `content` still answer for it (it is not gone, so Notes keeps its overlays),
/// `actions` of a trashed key is empty and `delete` is permanent and works on it.
///
/// Nothing here logs a title, note or transcript text, and nothing touches `ranking.sqlite`.
final class MeetingNoteSource: NoteSource {
    /// The most rows of one page.
    static let maxPageSize = 200

    /// How far into a search page rows are still marked with the layers that matched. Notes gives a source 150 ms
    /// for its whole answer, so the rows after this are listed without a mark.
    static let markingBudget: Duration = .milliseconds(60)

    let pluginID: PluginID = MeetingLibraryPresentation.pluginID
    private let library: MeetingsLibrary
    private let board: NotesBoard?
    private let hub: NoteChangeHub
    private let regenerate: (@MainActor @Sendable (Int64) -> Void)?
    private let openNotesModel: @MainActor @Sendable () -> Void
    private let appName: @Sendable (String) -> String?
    private let changed: @Sendable () -> Void
    /// `plugins.meetings.retentionDays` as it is now (0 keeps everything): it bounds `purgeAt` of a trashed row.
    private let retentionDays: @Sendable () -> Int
    private let now: @Sendable () -> Date
    private let clock: any Clock<Duration>
    /// What each "To ja" of Notes changed, for its undo. In memory only.
    private let selfMarks = Mutex<[UUID: MeetingsStore.SelfMarkRecord]>([:])
    /// The renames that can still be taken back, with the speaker each one named.
    private let renameMarks = Mutex<[UUID: (MeetingsStore.SelfMarkRecord, Int64)]>([:])

    init(
        library: MeetingsLibrary, board: NotesBoard?, hub: NoteChangeHub,
        regenerate: (@MainActor @Sendable (Int64) -> Void)?, openNotesModel: @escaping @MainActor @Sendable () -> Void,
        appName: @escaping @Sendable (String) -> String? = MeetingLibraryPresentation.installedAppName,
        changed: @escaping @Sendable () -> Void = {},
        retentionDays: @escaping @Sendable () -> Int = { 0 },
        now: @escaping @Sendable () -> Date = { Date() },
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.library = library
        self.board = board
        self.hub = hub
        self.regenerate = regenerate
        self.openNotesModel = openNotesModel
        self.appName = appName
        self.changed = changed
        self.retentionDays = retentionDays
        self.now = now
        self.clock = clock
    }

    private var openStore: MeetingsStore {
        get throws {
            guard let store = library.storeBox.withLock({ $0 }) else { throw MeetingNoteSourceError.storeUnavailable }
            return store
        }
    }

    /// The uuid in a `meetings:` key.
    private func uuid(of key: NoteKey) throws -> String {
        guard key.pluginID == pluginID, !key.id.isEmpty else { throw MeetingNoteSourceError.invalidArgument }
        return key.id
    }

    // MARK: Reading

    func list(matching query: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        let store = try openStore
        let position = try after.map(Self.position(of:))
        let text = (query?.isEmpty == false) ? query?.raw : nil
        let size = min(max(1, limit), Self.maxPageSize)
        let board = board
        let appName = appName
        return try await Self.page(
            store: store, text: text, position: position, size: size, board: board, appName: appName,
            elapsed: clock.stopwatch())
    }

    @concurrent
    private static func page(
        store: MeetingsStore, text: String?, position: MeetingsStore.LibraryPosition?, size: Int,
        board: NotesBoard?, appName: @Sendable (String) -> String?, elapsed: @Sendable () -> Duration
    ) async throws -> NotePage {
        try Task.checkCancellation()
        // One more than asked tells whether there is a next page.
        let entries = try store.libraryEntries(
            matching: text, filter: .all, limit: size + 1, after: position, withTaskCount: true)
        let total = try store.libraryCount(matching: text, filter: .all)
        try Task.checkCancellation()
        let shown = Array(entries.prefix(size))
        let words = text.map(MeetingMatchLocator.words(of:)) ?? []
        var items: [NoteSummary] = []
        for entry in shown {
            var summary = MeetingNoteMapping.summary(entry, board: board, appName: appName)
            if let text, !words.isEmpty {
                try Task.checkCancellation()
                summary.titleMatched = MeetingMatchLocator.titleMatches(entry.title, words: words)
                if elapsed() < markingBudget {
                    summary.matches = try layerMatches(of: entry.id, in: store, text: text, words: words)
                }
            }
            items.append(summary)
        }
        let next = entries.count > size ? shown.last.map(cursor(after:)) : nil
        return NotePage(items: items, next: next, total: total)
    }

    private static func layerMatches(of id: Int64, in store: MeetingsStore, text: String, words: [String]) throws
        -> [NoteLayerMatch]
    {
        let marks = try store.searchMarks(meetingID: id, matching: text) {
            MeetingMatchLocator.match(in: MeetingEdits.visible($0), words: words) != nil
        }
        return MeetingMatchLocator.layers(
            notes: marks.notes, segments: [marks.segment].compactMap(\.self), words: words)
    }

    private static func cursor(after entry: MeetingLibraryEntry) -> NoteCursor {
        NoteCursor(token: "\(entry.startedAt.timeIntervalSince1970)|\(entry.id)")
    }

    private static func position(of cursor: NoteCursor) throws -> MeetingsStore.LibraryPosition {
        let parts = cursor.token.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, let startedAt = Double(parts[0]), let id = Int64(parts[1]) else {
            throw MeetingNoteSourceError.invalidArgument
        }
        return MeetingsStore.LibraryPosition(startedAt: startedAt, id: id)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        let store = try openStore
        // A key that is not this source's (another plugin, or an empty id) is not in the answer; it never fails
        // the keys that are. The store is open here, so absence is a real answer.
        let wanted = keys.compactMap { try? uuid(of: $0) }
        return try await Self.existing(store: store, uuids: wanted, pluginID: pluginID)
    }

    @concurrent
    private static func existing(store: MeetingsStore, uuids: [String], pluginID: PluginID) async throws
        -> Set<NoteKey>
    {
        var found = Set<NoteKey>()
        // SQLite's variable limit is 32 766 in recent versions; stay far below.
        for start in stride(from: 0, to: uuids.count, by: 400) {
            try Task.checkCancellation()
            for entry in try store.libraryEntries(uuids: Array(uuids[start..<min(start + 400, uuids.count)])) {
                found.insert(NoteKey(pluginID: pluginID, id: entry.uuid))
            }
        }
        return found
    }

    func content(for key: NoteKey) async throws -> NoteContent? {
        let store = try openStore
        let uuid = try uuid(of: key)
        let board = board
        let appName = appName
        let retentionDays = retentionDays()
        return try await Self.content(
            store: store, uuid: uuid, board: board, appName: appName, retentionDays: retentionDays)
    }

    /// A meeting in Recently deleted still has its content, with `deletedAt` and `purgeAt` set; `nil` only after a
    /// permanent delete, the purge or retention.
    @concurrent
    private static func content(
        store: MeetingsStore, uuid: String, board: NotesBoard?, appName: @Sendable (String) -> String?,
        retentionDays: Int
    ) async throws -> NoteContent? {
        try Task.checkCancellation()
        guard let document = try store.loadDocument(uuid: uuid, includingTrashed: true),
            let entry = try store.libraryEntry(uuid: uuid)
        else { return nil }
        try Task.checkCancellation()
        return NoteContent(
            summary: MeetingNoteMapping.summary(
                entry, board: board, appName: appName, retentionDays: retentionDays),
            layers: MeetingNoteLayers.layers(document, isWriting: board?.phase(of: document.id) != nil),
            speakers: MeetingNoteLayers.speakers(document),
            details: MeetingNoteMapping.details(document))
    }

    // MARK: Deleting

    /// Deletes the meeting with its audio. A meeting being recorded or processed is refused (`active`); one
    /// that is already gone is not an error.
    func delete(_ key: NoteKey) async throws {
        // A decision about the meeting's actions, whether or not the delete succeeds: pressed before the first wait.
        let uuid = try uuid(of: key)
        let press = library.actionGate.press(.meeting(uuid: uuid))
        let store = try openStore
        guard let id = try store.meetingID(uuid: uuid) else { return }
        let protected = await MainActor.run { library.protectedMeetingIDs }
        if protected.contains(id) { throw MeetingNoteSourceError.active }
        let spool = library.spoolStorage
        do {
            _ = try await Task.detached { try store.deleteMeeting(id, spool: spool, press: press) }.value
        } catch MeetingActionError.active {
            throw MeetingNoteSourceError.active
        }
        await MainActor.run { library.refreshCount() }
        changed()
    }

    // MARK: Actions

    func actions(for key: NoteKey) -> [NoteSourceAction] {
        guard let uuid = try? uuid(of: key), let store = try? openStore,
            let entry = try? store.libraryEntry(uuid: uuid), entry.deletedAt == nil
        else { return [] }
        let id = entry.id
        let library = library
        var result: [NoteSourceAction] = []
        if entry.status == .incomplete, entry.audioSpooled {
            // "Finish Transcript" keeps a meeting with unreadable audio incomplete; "Finish with a Gap" closes it
            // from the transcript that exists (`MeetingsLibrary.finish(meetingID:acceptGap:)`).
            result.append(
                NoteSourceAction(
                    id: "meetings.finish",
                    title: LocalizedStringResource(
                        "Finish Transcript", comment: "Notes: finish an interrupted transcript"),
                    symbolName: "checkmark.circle"
                ) { try await Self.finish(id, acceptGap: false, library: library) })
            result.append(
                NoteSourceAction(
                    id: "meetings.finishWithGap",
                    title: LocalizedStringResource(
                        "Finish with a Gap",
                        comment: "Meeting window button: close the meeting although audio is missing"),
                    symbolName: "exclamationmark.circle"
                ) { try await Self.finish(id, acceptGap: true, library: library) })
        }
        let snapshot = board?.snapshot
        if let regenerate, entry.status == .ready, entry.notesStatus != .running, snapshot?.phases[id] == nil {
            result.append(
                NoteSourceAction(
                    id: "meetings.regenerate",
                    title: LocalizedStringResource(
                        "Regenerate Notes", comment: "Meeting window button"),
                    symbolName: "arrow.triangle.2.circlepath"
                ) { await MainActor.run { regenerate(id) } })
        }
        if snapshot?.needsModel(for: id) == true {
            let openNotesModel = openNotesModel
            result.append(
                NoteSourceAction(
                    id: "meetings.notesModel",
                    title: LocalizedStringResource(
                        "Download Notes Model", comment: "Meeting library action that opens the notes model settings"),
                    symbolName: "arrow.down.circle"
                ) { await MainActor.run { openNotesModel() } })
        }
        return result
    }

    /// Runs the finish of one meeting and waits for it. Anything that leaves the meeting unchanged because it
    /// could not run (no handle, a busy or unwritable library, a spool error) is `unavailable`.
    private static func finish(_ id: Int64, acceptGap: Bool, library: MeetingsLibrary) async throws {
        guard let handle = await MainActor.run(body: { library.finish(meetingID: id, acceptGap: acceptGap) }) else {
            throw MeetingNoteSourceError.unavailable
        }
        for await _ in handle.events {}
        switch await handle.outcome {
        case .unavailable, .databaseUnwritable, .failed, .notResumable:
            throw MeetingNoteSourceError.unavailable
        default: break
        }
    }

    func makeChanges() -> AsyncStream<Void> { hub.makeStream() }
}

// MARK: - Recently deleted

extension MeetingNoteSource: NoteSourceTrash {
    /// Keys per call; a larger batch is processed in chunks of this size.
    static let trashChunk = 500

    /// Moves the meeting to Recently deleted and returns the stamp the library used (the existing one for a
    /// meeting that is there already). A meeting being recorded, processed or finished is `busy`; an unknown
    /// one is `notFound`. Nothing of the audio, the spool or the notes overlays is touched.
    @discardableResult
    func trash(_ key: NoteKey) async throws -> Date {
        let uuid = try uuid(of: key)
        let press = library.actionGate.press(.meeting(uuid: uuid))
        let store = try openStore
        let protected = await MainActor.run { library.protectedMeetingIDs }
        let now = now()
        let outcome = try await Task.detached {
            try store.trash(uuid: uuid, at: now, protected: protected, press: press)
        }.value
        switch outcome {
        case .trashed(let stamp):
            await MainActor.run { library.refreshCount() }
            changed()
            return stamp
        case .alreadyTrashed(let stamp):
            return stamp
        case .busy:
            throw NoteSourceError.busy
        case .missing:
            throw NoteSourceError.notFound
        }
    }

    func trashAll(at deletedAt: Date) async throws -> TrashBatch {
        let press = library.actionGate.press(.everyMeeting)
        let store = try openStore
        let protected = await MainActor.run { library.protectedMeetingIDs }
        let result = try await Task.detached { try store.trashAll(at: deletedAt, protected: protected, press: press) }
            .value
        if result.moved > 0 {
            await MainActor.run { library.refreshCount() }
            changed()
        }
        return TrashBatch(
            deletedAt: TrashStamp.date(micros: TrashStamp.micros(deletedAt)), moved: result.moved,
            stayed: result.stayed)
    }

    @discardableResult
    func restore(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
        let store = try openStore
        // Another plugin's key has no meeting here: it is "no longer there", like a purged one.
        let uuids = keys.filter { $0.pluginID == pluginID && !$0.id.isEmpty }.map(\.id)
        let foreign = Set(keys.filter { $0.pluginID != pluginID || $0.id.isEmpty })
        let press = library.actionGate.press(uuids.map { .meeting(uuid: $0) })
        var missing = Set<String>()
        var restored = 0
        for start in stride(from: 0, to: uuids.count, by: Self.trashChunk) {
            let chunk = Array(uuids[start..<min(start + Self.trashChunk, uuids.count)])
            let result = try await Task.detached { try store.restoreReporting(uuids: chunk, press: press) }.value
            missing.formUnion(result.missing)
            restored += result.restored
        }
        // Only a restore that put something back is a change (a live or purged key announces nothing).
        if restored > 0 {
            await MainActor.run { library.refreshCount() }
            changed()
        }
        let pluginID = pluginID
        return foreign.union(missing.map { NoteKey(pluginID: pluginID, id: $0) })
    }

    func restoreBatch(deletedAt: Date) async throws -> Int {
        // Which meetings the batch holds is only known to the store: every one, to be on the safe side.
        let press = library.actionGate.press(.everyMeeting)
        let store = try openStore
        let restored = try await Task.detached { try store.restoreBatch(deletedAt: deletedAt, press: press) }.value
        if restored > 0 {
            await MainActor.run { library.refreshCount() }
            changed()
        }
        return restored
    }

    func liveCount() async throws -> Int {
        let store = try openStore
        return try await Task.detached { try store.meetingCount() }.value
    }

    func trashedCount() async throws -> Int {
        let store = try openStore
        return try await Task.detached { try store.trashedCount() }.value
    }

    func trashed(after: NoteCursor?, limit: Int) async throws -> NotePage {
        let store = try openStore
        let position = try after.map(Self.trashPosition(of:))
        let size = min(max(1, limit), Self.maxPageSize)
        let board = board
        let appName = appName
        let retentionDays = retentionDays()
        return try await Self.trashedPage(
            store: store, position: position, size: size, board: board, appName: appName,
            retentionDays: retentionDays)
    }

    @concurrent
    private static func trashedPage(
        store: MeetingsStore, position: MeetingsStore.TrashPosition?, size: Int, board: NotesBoard?,
        appName: @Sendable (String) -> String?, retentionDays: Int
    ) async throws -> NotePage {
        try Task.checkCancellation()
        let entries = try store.trashedEntries(after: position, limit: size + 1)
        let total = try store.trashedCount()
        try Task.checkCancellation()
        let shown = Array(entries.prefix(size))
        let items = shown.map {
            MeetingNoteMapping.summary($0, board: board, appName: appName, retentionDays: retentionDays)
        }
        let next = entries.count > size ? shown.last.flatMap(trashCursor(after:)) : nil
        return NotePage(items: items, next: next, total: total)
    }

    private static func trashCursor(after entry: MeetingLibraryEntry) -> NoteCursor? {
        entry.deletedAt.map { NoteCursor(token: "\(TrashStamp.micros($0))|\(entry.id)") }
    }

    private static func trashPosition(of cursor: NoteCursor) throws -> MeetingsStore.TrashPosition {
        let parts = cursor.token.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, let micros = Int64(parts[0]), let id = Int64(parts[1]) else {
            throw MeetingNoteSourceError.invalidArgument
        }
        return MeetingsStore.TrashPosition(micros: micros, id: id)
    }

    func trashedKeys(_ keys: [NoteKey]) async throws -> [NoteKey: Date] {
        let store = try openStore
        let uuids = keys.filter { $0.pluginID == pluginID && !$0.id.isEmpty }.map(\.id)
        let pluginID = pluginID
        var result: [NoteKey: Date] = [:]
        for start in stride(from: 0, to: uuids.count, by: Self.trashChunk) {
            let chunk = Array(uuids[start..<min(start + Self.trashChunk, uuids.count)])
            for (uuid, stamp) in try await Task.detached(operation: { try store.trashedStamps(uuids: chunk) }).value {
                result[NoteKey(pluginID: pluginID, id: uuid)] = stamp
            }
        }
        return result
    }
}

extension MeetingNoteSource: NoteSourceEditing {
    private func meeting(_ key: NoteKey) throws -> (store: MeetingsStore, id: Int64) {
        let store = try openStore
        guard let id = try store.meetingID(uuid: try uuid(of: key)) else { throw MeetingNoteSourceError.notFound }
        return (store, id)
    }

    private func speakerID(_ text: String) throws -> Int64 {
        guard let id = Int64(text) else { throw MeetingNoteSourceError.notFound }
        return id
    }

    func renameTitle(_ key: NoteKey, to title: String) async throws {
        let (store, id) = try meeting(key)
        try await Task.detached { try MeetingEdits.renameTitle(id, to: title, in: store) }.value
        changed()
    }

    func renameSpeaker(_ key: NoteKey, speakerID: String, to name: String) async throws {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        try await Task.detached { try MeetingEdits.renameSpeaker(speaker, of: id, to: name, in: store) }.value
        changed()
    }

    func renameSpeakerUndoably(_ key: NoteKey, speakerID: String, to name: String) async throws
        -> NoteRenameMark?
    {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        let record = try await Task.detached {
            try MeetingEdits.renameSpeakerRecording(speaker, of: id, to: name, in: store)
        }.value
        guard let record else { return nil }
        let mark = NoteRenameMark()
        renameMarks.withLock { $0[mark.token] = (record, speaker) }
        changed()
        return mark
    }

    func undoRenameSpeaker(_ key: NoteKey, _ mark: NoteRenameMark) async throws {
        let (store, id) = try meeting(key)
        // One try, like "To ja".
        guard let (record, speaker) = renameMarks.withLock({ $0.removeValue(forKey: mark.token) }) else {
            throw MeetingNoteSourceError.notFound
        }
        try await Task.detached { try MeetingEdits.undoRename(record, speaker: speaker, of: id, in: store) }.value
        changed()
    }

    func speakerHolding(_ key: NoteKey, name: String, besides speakerID: String) async throws -> String? {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        return try await Task.detached {
            guard let document = try store.loadDocument(id: id) else { throw MeetingNoteSourceError.notFound }
            return MeetingEdits.speakerHolding(name, besides: speaker, in: document).map { String($0.id) }
        }.value
    }

    func markSelf(_ key: NoteKey, speakerID: String) async throws {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        try await Task.detached { try MeetingEdits.markSelf(speaker, of: id, in: store) }.value
        changed()
    }

    func markSelfUndoably(_ key: NoteKey, speakerID: String) async throws -> NoteSelfMark? {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        let record = try await Task.detached { try MeetingEdits.markSelfRecording(speaker, of: id, in: store) }.value
        guard let record else { return nil }
        let mark = NoteSelfMark()
        selfMarks.withLock { $0[mark.token] = record }
        changed()
        return mark
    }

    func undoMarkSelf(_ key: NoteKey, _ mark: NoteSelfMark) async throws {
        let (store, id) = try meeting(key)
        // One try: a mark that was refused stays refused.
        guard let record = selfMarks.withLock({ $0.removeValue(forKey: mark.token) }) else {
            throw MeetingNoteSourceError.notFound
        }
        try await Task.detached { try MeetingEdits.undoMarkSelf(record, of: id, in: store) }.value
        changed()
    }

    func confirmSpeakerName(_ key: NoteKey, speakerID: String, name: String) async throws {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        try await Task.detached { try MeetingEdits.confirmName(name, speaker: speaker, of: id, in: store) }.value
        changed()
    }

    func rejectSpeakerName(_ key: NoteKey, speakerID: String, name: String) async throws {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        try await Task.detached { try MeetingEdits.rejectName(name, speaker: speaker, of: id, in: store) }.value
        changed()
    }

    func mergeSpeakers(_ key: NoteKey, speakerID: String, into targetSpeakerID: String) async throws {
        let (store, id) = try meeting(key)
        let speaker = try self.speakerID(speakerID)
        let target = try self.speakerID(targetSpeakerID)
        try await Task.detached { try MeetingEdits.mergeSpeaker(speaker, into: target, of: id, in: store) }.value
        changed()
    }
}
