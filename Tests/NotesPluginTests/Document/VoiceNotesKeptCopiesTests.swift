import Foundation
import LintelKit
import Testing
import os

@testable import NotesPlugin
@testable import VoiceNotesPlugin

/// The real voice notes source under the real Notes library: what the user wrote in Notes stays visible when the
/// voice notes database is gone, and nothing is detached while the answer is unknown.
@MainActor
private final class VoiceRig {
    let rig: DocRig
    let directory: URL
    let keychain = MemoryKeychain()
    let voice: VoiceNotesLibrary
    let box: SourceBox
    let registry: NoteDocumentRegistry
    let library: NoteLibrary
    let reconciler: SourceReconciler

    var store: NotesStore { rig.store }

    init() throws {
        rig = try DocRig()
        directory = FileManager.default.temporaryDirectory
            .appending(path: "lintel-voice-kept-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let started = rig.started
        voice = VoiceNotesLibrary(
            directory: directory, keychain: keychain, logger: Logger(subsystem: "tests", category: "voicenotes"),
            now: { started })
        box = SourceBox([VoiceNoteSource(library: voice)])
        registry = NoteDocumentRegistry(log: rig.log)
        let detacher = RegistryOverlayDetacher(store: rig.store, registry: registry)
        library = NoteLibrary(
            sources: { [box] in box.sources }, overlays: StoreOverlayIndex(store: rig.store), detacher: detacher,
            clock: rig.clock)
        reconciler = SourceReconciler(
            store: rig.store, library: library, detacher: detacher, registry: registry, clock: rig.clock, log: rig.log)
        rig.onFinish { [registry, directory] in
            registry.discardAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A voice note the user has written on in Notes.
    func editedNote() async throws -> NoteKey {
        let (uuid, _) = try await voice.beginRecording(autoArrange: false)
        try await voice.endRecording(uuid, durationMs: 1_000, reason: .stopped)
        let key = NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid))
        let document = try rig.seededDocument(rig.layer("words", id: "words", version: "v1", author: .stt), key: key)
        let writer = rig.writer(.existing(docID: document.id))
        writer.submit("my own words")
        try await writer.flush(closingSession: true)
        return key
    }

    func listed() async -> [NoteKey] {
        await library.list(matching: nil, after: nil, limit: 10).rows.map(\.summary.id)
    }
}

@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(1))) struct VoiceNotesKeptCopiesTests {
    enum Gone: CaseIterable { case erased, fileLost, fileEmpty }

    @Test(arguments: Gone.allCases)
    func withoutADatabaseTheEditsAreListedAsACopyOfARemovedRecording(_ gone: Gone) async throws {
        let r = try VoiceRig()
        let key = try await r.editedNote()
        #expect(await r.listed() == [key])

        await r.voice.close()
        switch gone {
        case .erased:
            // What `PluginHost.eraseData` does: the key, then the folder.
            await r.voice.activate()
            try await r.voice.eraseKey()
            try FileManager.default.removeItem(at: r.directory)
        case .fileLost:
            try FileManager.default.removeItem(at: r.voice.databaseURL)
        case .fileEmpty:
            try Data().write(to: r.voice.databaseURL)
        }
        await r.voice.activate()
        await r.reconciler.sweep()

        #expect(await r.listed() == [key])
        #expect(try r.store.liveDocuments(key: key).isEmpty)
        #expect(try r.store.detachedOverlays().map(\.key) == [key], "shown as \"Recording removed\"")
        #expect(try r.store.keptCopyCount(owner: "voicenotes") == 1)
    }

    enum Unknown: CaseIterable { case keyLost, keychainLocked, switchedOff }

    @Test(arguments: Unknown.allCases)
    func whileTheAnswerIsUnknownNothingIsDetachedOrDeleted(_ unknown: Unknown) async throws {
        let r = try VoiceRig()
        let key = try await r.editedNote()
        await r.voice.close()
        await r.voice.activate()
        switch unknown {
        case .keyLost: r.keychain.state.withLock { $0.items = [:] }
        case .keychainLocked: r.keychain.failReads(with: .interactionNotAllowed)
        case .switchedOff:
            r.box.sources = []
            await r.library.refreshSources()
        }

        await r.reconciler.sweep()

        #expect(await r.listed() == [key])
        #expect(try r.store.liveDocuments(key: key).count == 1)
        #expect(try r.store.detachedOverlays().isEmpty)
    }

    @Test func someoneWhoNeverRecordedSeesNoErrorAndNoNewRow() async throws {
        let r = try VoiceRig()
        let manual = try r.store.createManualNote(body: "mine", now: r.rig.started)

        await r.reconciler.sweep()
        let listing = await r.library.list(matching: nil, after: nil, limit: 10)

        #expect(listing.rows.map(\.summary.id) == [manual])
        #expect(listing.unavailable.isEmpty)
        #expect(try r.store.detachedOverlays().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.directory.path).isEmpty)
        #expect(r.keychain.readCount == 0)
    }
}
