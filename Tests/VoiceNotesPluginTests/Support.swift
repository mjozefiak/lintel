import Foundation
import GRDB
import LintelAudio
import LintelKit
import LintelNotes
import LintelPersistence
import Synchronization
import os

@testable import VoiceNotesPlugin

final class MemoryKeychain: KeychainClient {
    private struct State {
        var items: [String: Data] = [:]
        var readError: KeychainError?
        var deletesFail = false
        var reads = 0
        var writes = 0
    }

    private let state = Mutex(State())

    var itemNames: Set<String> { state.withLock { Set($0.items.keys) } }
    var reads: Int { state.withLock { $0.reads } }
    var writes: Int { state.withLock { $0.writes } }

    func failReads(with error: KeychainError?) {
        state.withLock { $0.readError = error }
    }

    func failDeletes() {
        state.withLock { $0.deletesFail = true }
    }

    /// The key is gone, as after a restore without the Keychain.
    func loseItems() {
        state.withLock { $0.items = [:] }
    }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        let result: Result<Data, KeychainError> = state.withLock { state in
            state.reads += 1
            if let error = state.readError { return .failure(error) }
            guard let data = state.items["\(service)/\(account)"] else { return .failure(.itemNotFound) }
            return .success(data)
        }
        return try result.get()
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        state.withLock {
            $0.writes += 1
            $0.items["\(service)/\(account)"] = data
        }
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        let refused = state.withLock { state in
            guard !state.deletesFail else { return true }
            state.writes += 1
            state.items["\(service)/\(account)"] = nil
            return false
        }
        if refused { throw .interactionNotAllowed }
    }
}

/// A library over a temporary folder, an in-memory Keychain and a movable date.
final class VoiceHarness: Sendable {
    let root: URL
    let directory: URL
    let keychain = MemoryKeychain()
    private let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "lintel-voice-\(UUID().uuidString)", directoryHint: .isDirectory)
        directory = root.appending(path: "voicenotes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var now: Date { date.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        date.withLock { $0 += seconds }
    }

    /// A new library over the same folder: the app launched again.
    func library() -> VoiceNotesLibrary {
        VoiceNotesLibrary(
            directory: directory, keychain: keychain, logger: Logger(subsystem: "tests", category: "voicenotes"),
            now: { [self] in now })
    }

    var spool: SpoolStorage { SpoolStorage(pluginDirectory: directory) }
    var aside: SetAsideAudio { SetAsideAudio(pluginDirectory: directory, spool: spool) }

    func hasAudio(_ uuid: UUID) -> Bool {
        FileManager.default.fileExists(atPath: spool.file(for: uuid, track: .mic).path)
    }

    /// Names in the plugin's folder.
    func files() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    /// The audio file of a recording: `seconds` of samples, closed with its end frame or left as a crash leaves it.
    func writeAudio(_ uuid: UUID, keys: MasterKeys, seconds: Int, closed: Bool, sample: Int16 = 100) throws {
        let writer = try SpoolWriter.create(
            in: spool, meeting: uuid, track: .mic, keys: keys, minimumFreeBytes: 0)
        try writer.append([Int16](repeating: sample, count: seconds * 16_000))
        if closed { try writer.close() }
    }

    /// Sets the age of a note's audio folder and its files, from the harness date.
    func age(_ name: String, seconds: TimeInterval) throws {
        let folder = spool.root.appending(path: name, directoryHint: .isDirectory)
        let date = now.addingTimeInterval(-seconds)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for url in files + [folder] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    /// An audio folder the database has never heard of.
    @discardableResult
    func strayFolder(_ uuid: UUID = UUID(), ageSeconds: TimeInterval) throws -> UUID {
        let folder = spool.directory(for: uuid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: spool.file(for: uuid, track: .mic))
        try age(SpoolStorage.name(of: uuid), seconds: ageSeconds)
        return uuid
    }

    /// A saved note with audio, recognised words and a waveform.
    func record(
        _ library: VoiceNotesLibrary, text: String = "Kupić mleko i chleb.", audio: Bool = true
    ) async throws -> UUID {
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        if audio { try writeAudio(uuid, keys: keys, seconds: 3, closed: true) }
        try await library.endRecording(uuid, durationMs: 3_000, reason: .stopped)
        let store = try await storeOf(library)
        try store.saveTranscript(sentences(text), of: uuid, language: "pl", speechModel: "test")
        try store.saveWaveform(VoiceWaveform(peaks: Data([0, 128, 255])), of: uuid)
        return uuid
    }

    func storeOf(_ library: VoiceNotesLibrary) async throws -> VoiceNotesStore {
        guard let opened = try await library.existing() else { throw VoiceNotesError.noLibrary }
        return opened.store
    }

    func sentences(_ text: String) -> [NoteSentence] {
        SpokenText.sentences(from: [SpokenSegment(text: text, startMs: 0, endMs: 2_000)])
    }
}

extension VoiceNotesStore {
    func count(_ table: String) throws -> Int {
        try read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    /// A version and a job, which later steps write.
    func addVersionAndJob(of uuid: UUID) throws {
        try write { db in
            let id = try Int64.fetchOne(
                db, sql: "SELECT id FROM voice_note WHERE uuid = ?", arguments: [Self.name(uuid)])
            try db.execute(
                sql: """
                    INSERT INTO voice_version (note_id, markdown, points_json, omitted_json, transcript_rev,
                        provider, prompt_version, created_at) VALUES (?, 'm', '[]', '[]', 1, 'local', '1', 1)
                    """, arguments: [id])
            try db.execute(
                sql: "INSERT INTO voice_job (note_id, kind, created_at) VALUES (?, 'arrange', 1)", arguments: [id])
        }
    }
}
