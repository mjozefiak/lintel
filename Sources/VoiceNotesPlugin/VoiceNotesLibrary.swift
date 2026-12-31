import Foundation
import LintelAudio
import LintelKit
import LintelNotes
import LintelPersistence
import Synchronization
import os

/// Everything that reads or changes the voice notes on disk: the database, the audio folders and their deletion.
///
/// **Who may create or reset:** only `storeForRecording()` makes the key and the database, and only there does a
/// definitely missing key (`errSecItemNotFound`) archive the old database with its audio. Reading and maintenance
/// open an existing database with its existing key, or do nothing.
///
/// **Who deletes audio:** `remove` and `discard` (after their transaction), `removeAudio` (before its row is
/// changed: a row never calls audio deleted that is still on the disk), `removeUnusedAudio` (a file that never got a
/// sample) and `sweepFiles()`: at once for a removed
/// note and for deleted audio, and for a folder with neither row nor tombstone only after it was set aside for at
/// least thirty days. Nothing deletes files when the database cannot be read or was written by a newer Lintel.
actor VoiceNotesLibrary {
    static let keychainService = "com.lintelapp.voicenotes"
    /// The audio folder's name inside the plugin's folder (`SpoolStorage(pluginDirectory:)`).
    static let audioFolderName = "Spool"
    /// The prefix of an audio folder set aside because there was no database to go with it. It is never deleted
    /// automatically.
    static let orphanedAudioPrefix = "Spool.orphaned-"
    /// A folder with no row and no tombstone is set aside only when nothing wrote to it for this long. It is deleted
    /// at least thirty days after that (`SetAsideAudio`).
    static let orphanGrace: TimeInterval = 60 * 60

    struct Opened: Sendable {
        let store: VoiceNotesStore
        let keys: MasterKeys
    }

    nonisolated let directory: URL
    nonisolated let spool: SpoolStorage
    nonisolated let changes = VoiceNotesChanges()
    private let keychain: any KeychainClient
    private let now: @Sendable () -> Date
    private let logger: Logger
    private var opened: Opened?
    private var isClosed = false
    /// Recordings running in this process: recovery and the sweeps never touch them.
    private var live: Set<UUID> = []
    /// Why a note still waits, as the transcriber of this process last found. Not stored: the pass after a start
    /// finds it again.
    private(set) var waits: [UUID: VoiceTranscriber.Wait] = [:]

    init(
        directory: URL, keychain: any KeychainClient, logger: Logger,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.keychain = keychain
        self.logger = logger
        self.now = now
        spool = SpoolStorage(pluginDirectory: directory)
    }

    nonisolated var databaseURL: URL { directory.appending(path: VoiceNotesStore.fileName) }
    /// `true` also when it cannot be told, so whoever goes on to open it gets the error.
    nonisolated var databaseExists: Bool { (try? Self.hasDatabase(in: directory)) ?? true }

    /// Whether there is a database: `false` only when the file is verifiably not there, or has no bytes (which holds
    /// no note, and must not be taken for a library without notes). Throws when the file cannot be examined, which
    /// means "unknown", never "no database".
    private static func hasDatabase(in directory: URL) throws -> Bool {
        let database = directory.appending(path: VoiceNotesStore.fileName)
        do {
            let size = try FileManager.default.attributesOfItem(atPath: database.path)[.size] as? NSNumber
            return size?.int64Value != 0
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    private var keyStore: MasterKeyStore { MasterKeyStore(service: Self.keychainService, keychain: keychain) }

    private var opener: EncryptedDatabaseOpener {
        EncryptedDatabaseOpener(
            directory: directory, databaseFileName: VoiceNotesStore.fileName, extraNames: [Self.audioFolderName],
            keyStore: keyStore)
    }

    // MARK: Opening

    func activate() { isClosed = false }

    func close() {
        isClosed = true
        try? opened?.store.close()
        opened = nil
    }

    /// The database for reading and maintenance, or `nil` when there is none. Never creates or archives anything.
    func existing() throws -> Opened? {
        guard !isClosed else { throw VoiceNotesError.closed }
        if let opened { return opened }
        guard try Self.hasDatabase(in: directory) else { return nil }
        switch keyStore.lookup() {
        case .found(let keys):
            let result = Opened(store: try VoiceNotesStore.open(in: directory, key: keys.database), keys: keys)
            opened = result
            return result
        case .missing:
            throw VoiceNotesError.keyMissing
        case .failed(let error):
            throw VoiceNotesError.keyUnavailable(error)
        }
    }

    /// The database for a recording, made now if there is none (spec: "created by the first recording").
    func storeForRecording() throws -> Opened {
        guard !isClosed else { throw VoiceNotesError.closed }
        if opened == nil {
            let directory = directory
            let date = now()
            // A Keychain that cannot answer changes nothing, the place of the audio included.
            if case .failed(let error) = keyStore.lookup() { throw VoiceNotesError.keyUnavailable(error) }
            // Before the opener looks at the key: audio without a database is never archived (and purged) with one.
            try Self.setAsideAudioWithoutDatabase(in: directory, now: date)
            let outcome = try opener.open(now: date) { keys in
                Opened(store: try VoiceNotesStore.open(in: directory, key: keys.database), keys: keys)
            }
            switch outcome {
            case .opened(let result, let archive):
                if archive != nil { logger.notice("The voice notes key was gone: the old database was archived") }
                opened = result
            case .unavailable(let error):
                throw VoiceNotesError.keyUnavailable(error)
            }
        }
        guard let opened else { throw VoiceNotesError.noLibrary }
        if opened.store.hasNewerSchema { throw VoiceNotesError.newerSchema }
        return opened
    }

    /// Audio with no database beside it (the file was removed, lost or left empty) has no rows, so the sweep would
    /// take all of it for orphans. It is moved out of the sweep's reach before a new database is made.
    private static func setAsideAudioWithoutDatabase(in directory: URL, now: Date) throws {
        let fileManager = FileManager.default
        let audio = directory.appending(path: audioFolderName)
        guard try !hasDatabase(in: directory), fileManager.fileExists(atPath: audio.path) else { return }
        var target = directory.appending(path: orphanedAudioPrefix + EncryptedDatabaseOpener.stamp(now))
        if fileManager.fileExists(atPath: target.path) {
            target = directory.appending(path: target.lastPathComponent + "-" + UUID().uuidString)
        }
        try fileManager.moveItem(at: audio, to: target)
    }

    /// "Erase Data": the key. The host removes the folder.
    func eraseKey() throws {
        close()
        try keyStore.delete()
    }

    // MARK: Recording (the entry points of the recorder)

    /// Makes the database if needed and writes the row of a new recording. The recorder then creates the audio
    /// file for this uuid (`SpoolWriter.create(in: spool, meeting: uuid, track: .mic, keys:)`).
    ///
    /// The recorder cancels its task when it stops waiting (a Keychain or a disk that does not answer): then no row
    /// is left, so the answer that comes later makes no note.
    func beginRecording(autoArrange: Bool) throws -> (uuid: UUID, keys: MasterKeys) {
        let opened = try storeForRecording()
        try Task.checkCancellation()
        let uuid = UUID()
        try opened.store.beginRecording(uuid, createdAt: now(), autoArrange: autoArrange)
        if Task.isCancelled {
            _ = try opened.store.remove([uuid], at: now())
            throw CancellationError()
        }
        live.insert(uuid)
        changes.signal()
        return (uuid, opened.keys)
    }

    /// The recorder's end of its own recording (`VoiceNotesStore.finishRecording`). `false` when there is no row
    /// left to finish.
    @discardableResult
    func endRecording(_ uuid: UUID, durationMs: Int, reason: VoiceEndReason) throws -> Bool {
        defer { live.remove(uuid) }
        guard let opened = try existing(),
            try opened.store.finishRecording(uuid, durationMs: durationMs, reason: reason)
        else { return false }
        changes.signal()
        return true
    }

    /// How much audio of a recording can be read back, for one whose file could not be closed.
    nonisolated func readableDurationMs(of uuid: UUID, keys: MasterKeys) async -> Int {
        await Self.recordedDurationMs(spool: spool, uuid: uuid, keys: keys)
    }

    func saveWaveform(_ waveform: VoiceWaveform, of uuid: UUID) throws {
        guard let opened = try existing(), !opened.store.hasNewerSchema else { return }
        try opened.store.saveWaveform(waveform, of: uuid)
    }

    /// Ignored for a note that was removed meanwhile, and for one whose length is no longer `readDurationMs`.
    @discardableResult
    func saveTranscript(
        _ sentences: [NoteSentence], of uuid: UUID, language: String?, speechModel: String?, readDurationMs: Int? = nil,
        incomplete: Bool = false
    ) throws -> Bool {
        guard let opened = try existing(), !opened.store.hasNewerSchema,
            try opened.store.saveTranscript(
                sentences, of: uuid, language: language, speechModel: speechModel, readDurationMs: readDurationMs,
                incomplete: incomplete)
        else { return false }
        changes.signal()
        return true
    }

    // MARK: Waiting for words

    /// What the transcriber found about a note: why it still waits, or `nil`.
    func setWait(_ wait: VoiceTranscriber.Wait?, of uuid: UUID) {
        guard waits[uuid] != wait else { return }
        waits[uuid] = wait
        changes.signal()
    }

    /// "Try Again": the note waits for its words, and whoever asks then makes them. Words that are there stay.
    func waitForWordsAgain(_ uuid: UUID) throws {
        guard let opened = try existing(), try opened.store.waitForWordsAgain(uuid) else {
            throw NoteSourceError.notFound
        }
        waits[uuid] = nil
        changes.signal()
    }

    /// The transcriber found no recording to read.
    func markUnreadable(_ uuid: UUID) throws {
        guard let opened = try existing(), !opened.store.hasNewerSchema else { return }
        try opened.store.markUnreadable(uuid)
        waits[uuid] = nil
        changes.signal()
    }

    // MARK: Title

    /// The user's title; an empty one brings the automatic one back. Throws `NoteSourceError.notFound` when there
    /// is no such note.
    func rename(_ uuid: UUID, to title: String) throws {
        guard let opened = try existing(), try opened.store.renameTitle(uuid, to: title) else {
            throw NoteSourceError.notFound
        }
        changes.signal()
    }

    // MARK: Removing

    /// The audio file of a start that was given up on and appeared only after its note was removed. Nothing was
    /// ever captured into it.
    nonisolated func removeUnusedAudio(of uuid: UUID) {
        spool.removeSpools(forMeetings: [VoiceNotesStore.name(uuid)])
    }

    /// "Delete" by hand (and by retention): the note, then its audio. A recording in progress is refused.
    func remove(_ uuid: UUID) throws {
        guard !live.contains(uuid) else { throw NoteSourceError.busy }
        try removeNote(uuid)
    }

    /// The recorder's "Discard": the recording it was making, after it closed the file. Whatever happens, it is no
    /// longer a running recording. The outcome says what became of it.
    func discard(_ uuid: UUID) -> DiscardOutcome {
        live.remove(uuid)
        do {
            try removeNote(uuid)
            return .removed
        } catch {
            logger.error(
                "A discarded voice note was not removed: \(String(describing: type(of: error)), privacy: .public)")
        }
        do {
            if let opened = try existing(), try opened.store.markDiscarded(uuid) {
                changes.signal()
                return .pending
            }
        } catch {
            logger.error("A discard was not recorded: \(String(describing: type(of: error)), privacy: .public)")
        }
        return .kept
    }

    /// Removes what was discarded and could not be removed at once. One that still fails waits for the next pass.
    private func finishDiscards(_ store: VoiceNotesStore) {
        let discarded: [UUID]
        do {
            discarded = try store.discarded()
        } catch {
            let kind = String(describing: type(of: error))
            logger.error("Discarded voice notes were not read: \(kind, privacy: .public)")
            return
        }
        for uuid in discarded where !live.contains(uuid) {
            do {
                try removeNote(uuid)
            } catch {
                logger.error(
                    "A discarded voice note was not removed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    private func removeNote(_ uuid: UUID) throws {
        guard let opened = try existing() else { return }
        let removed = try opened.store.remove([uuid], at: now())
        guard !removed.isEmpty else { return }
        // A failure here is repaired by the next sweep, which finds the tombstone.
        spool.removeSpools(forMeetings: removed.map(VoiceNotesStore.name))
        changes.signal()
    }

    /// Deletes the audio and keeps the note and its words. The files go first: when they cannot, it throws and the
    /// row still says the audio is kept.
    func removeAudio(_ uuid: UUID) throws {
        guard !live.contains(uuid) else { throw NoteSourceError.busy }
        guard let opened = try existing() else { return }
        guard !opened.store.hasNewerSchema else { throw VoiceNotesError.newerSchema }
        guard try opened.store.note(uuid)?.audioState == .kept else { return }
        spool.removeSpools(forMeetings: [VoiceNotesStore.name(uuid)])
        // Not `fileExists`, which follows a link: whatever is in the folder's place means it was not deleted.
        guard (try? FileManager.default.attributesOfItem(atPath: spool.directory(for: uuid).path)) == nil else {
            throw VoiceNotesError.audioNotDeleted
        }
        guard try !opened.store.removeAudio([uuid], at: now()).isEmpty else { return }
        changes.signal()
    }

    // MARK: Maintenance

    /// Closes the recordings a crash (or a failed write at their end) left open: each keeps everything that reached
    /// the disk, and none is ever deleted here. Only recordings the user discarded are removed first. Returns the
    /// recovered notes; a database of a newer Lintel is left alone.
    @discardableResult
    func recover() async throws -> [UUID] {
        guard let opened = try existing(), !opened.store.hasNewerSchema else { return [] }
        finishDiscards(opened.store)
        var recovered: [UUID] = []
        for uuid in try opened.store.interrupted() where !live.contains(uuid) {
            try Task.checkCancellation()
            // Off the actor: a long recording takes a while to read, and the list must not wait for it.
            let durationMs = await Self.recordedDurationMs(spool: spool, uuid: uuid, keys: opened.keys)
            guard !isClosed else { throw VoiceNotesError.closed }
            guard !live.contains(uuid) else { continue }
            // Each on its own: one that cannot be closed does not hold up the others.
            do {
                if try opened.store.endRecording(uuid, durationMs: durationMs, reason: .recovered) {
                    recovered.append(uuid)
                }
            } catch {
                logger.error("A voice note was not recovered: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        if !recovered.isEmpty {
            logger.notice("Recovered \(recovered.count, privacy: .public) voice notes")
            changes.signal()
        }
        return recovered
    }

    /// How much audio can be read: everything up to the last authentic frame. 0 when nothing can.
    @concurrent
    private static func recordedDurationMs(spool: SpoolStorage, uuid: UUID, keys: MasterKeys) async -> Int {
        let file = spool.file(for: uuid, track: .mic)
        guard let reader = try? SpoolReader(file: file, meeting: uuid, track: .mic, keys: keys) else { return 0 }
        var samples = 0
        while let frame = try? reader.nextSamples() { samples += frame.count }
        return samples * 1000 / reader.sampleRate
    }

    /// Deletes the audio folders that belong to a removed note or to deleted audio. A folder the database has never
    /// heard of is set aside after an hour without writes, and deleted at least thirty days after that. Nothing is
    /// moved or deleted unless the database can be read and is of this build.
    func sweepFiles() throws {
        guard let opened = try existing(), !opened.store.hasNewerSchema else { return }
        finishDiscards(opened.store)
        // The folders first, then the database: a folder listed here already has its row.
        let folders = try opened.store.folders(spool.spoolFolderNames())
        let running = Set(live.map(VoiceNotesStore.name))
        let gone = folders.gone.filter { !running.contains($0.lowercased()) }
        let unknown = folders.unknown.filter { !running.contains($0.lowercased()) }
        let removed = spool.removeSpools(forMeetings: gone.sorted())
        let aside = SetAsideAudio(pluginDirectory: directory, spool: spool)
        var moved = 0
        for name in spool.spools(writtenBefore: now().addingTimeInterval(-Self.orphanGrace), among: unknown) {
            do {
                try aside.take(name, at: now())
                moved += 1
            } catch {
                logger.error(
                    "A voice note folder was not set aside: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        let expired = try sweep(aside, with: opened.store)
        if !removed.isEmpty || moved > 0 || expired > 0 {
            logger.notice(
                "Voice note audio: \(removed.count, privacy: .public) removed, \(moved, privacy: .public) set aside, \(expired, privacy: .public) expired"
            )
        }
    }

    /// The folders set aside: one with a tombstone goes now, one the database knows again goes back, and one it
    /// still does not know goes after at least thirty days. Returns how many were deleted.
    private func sweep(_ aside: SetAsideAudio, with store: VoiceNotesStore) throws -> Int {
        let entries = aside.entries()
        let known = try store.folders(entries.map(\.uuid))
        var deleted = 0
        for entry in entries {
            if known.gone.contains(entry.uuid) {
                if aside.remove(entry) { deleted += 1 }
            } else if known.unknown.contains(entry.uuid) {
                let entry = aside.looked(at: entry, now: now())
                if entry.isExpired(at: now()), aside.remove(entry) { deleted += 1 }
            } else if aside.putBack(entry, now: now()), let uuid = UUID(uuidString: entry.uuid) {
                try store.markReadableAgain(uuid)
            }
        }
        return deleted
    }

    /// Archives of a database whose key was gone, older than 30 days.
    func purgeOldArchives() {
        opener.purgeOldArchives(now: now())
    }
}

/// What became of a discarded recording.
enum DiscardOutcome: Equatable, Sendable {
    /// Removed, with a tombstone.
    case removed
    /// It could not be removed now, but that it was discarded is recorded: the next pass removes it.
    case pending
    /// Nothing could be written (a full disk, a locked Keychain): the recording stays and becomes a note.
    case kept
}

/// The change streams of the note source: one per call, finished when the plugin stops.
final class VoiceNotesChanges: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func signal() {
        for continuation in continuations.withLock({ Array($0.values) }) { continuation.yield() }
    }

    func finishAll() {
        let all = continuations.withLock { current -> [AsyncStream<Void>.Continuation] in
            defer { current = [:] }
            return Array(current.values)
        }
        for continuation in all { continuation.finish() }
    }
}
