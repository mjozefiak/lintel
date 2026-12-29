import Foundation
import LintelKit
import LintelTestSupport
import LintelUI
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Why `notes.sqlite` cannot be opened in a test.
enum ClosedNotes: String, CaseIterable, Sendable {
    /// The Keychain refuses the key of Notes; every other key is read as always.
    case keyRefused
    /// The file is there and cannot be read.
    case fileUnreadable
}

/// An in-memory Keychain that can refuse to give out the key of Notes.
private nonisolated final class RefusingNotesKeychain: KeychainClient {
    private let base = InMemoryKeychainClient()
    private let refuses = Mutex(false)

    func refuseNotesKey() { refuses.withLock { $0 = true } }
    func allowNotesKey() { refuses.withLock { $0 = false } }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        if service == "com.lintelapp.notes", refuses.withLock({ $0 }) { throw .accessDenied }
        return try base.readGenericPassword(service: service, account: account)
    }
    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.addGenericPassword(data, service: service, account: account)
    }
    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try base.deleteGenericPassword(service: service, account: account)
    }
    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.updateGenericPassword(data, service: service, account: account)
    }
}

/// Meetings, Dictation and Notes in the app's own wiring over a temporary data root, with (unless `seeds` is
/// false) one edited copy of a meeting and one of a dictation in Notes.
@MainActor
private struct NotesCopiesRig {
    let environment: AppEnvironment
    let keychain = RefusingNotesKeychain()

    init(seeds: Bool = true) throws {
        QuietMeetings.install()
        let name = "lintel-app-erase-\(UUID().uuidString)"
        let root = TestDirectory.root.appending(path: name, directoryHint: .isDirectory)
        try AppEnvironment.createPrivateDirectory(root, fileManager: .default)
        environment = AppEnvironment(
            dataRoot: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
            settings: InMemorySettingsStore(), keychain: keychain, pasteboardName: .init(name),
            usage: InMemoryUsageRecorder(), registersGlobalHotkeys: false)
        if seeds { try seedCopies() }
    }

    private var notesFile: URL {
        environment.storageDirectory(for: NotesPlugin.manifest.id).appending(path: NotesStore.fileName)
    }

    private func seedCopies() throws {
        let notes = NotesPlugin(context: environment.makeContext(for: NotesPlugin.manifest))
        notes.library.open()
        let store = try #require(notes.library.store)
        let recordings: [(PluginID, NoteKind)] = [
            (MeetingsPlugin.manifest.id, .meeting), (DictationPlugin.manifest.id, .dictation),
        ]
        for (owner, kind) in recordings {
            let key = NoteKey(pluginID: owner, id: "1")
            let layer = NoteLayer(id: "notes", author: .agent, markdown: "written", provenance: [], version: "v1")
            let content = NoteContent(
                summary: NoteSummary(
                    id: key, kind: kind, title: "Example", startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                    state: .ready),
                layers: [layer], speakers: [])
            let plan = try #require(OverlaySeeder.plan(content: content, layerID: "notes"))
            let document = try OverlaySeeder.seed(plan, in: store, now: Date(timeIntervalSince1970: 100))
            let attribution = BlockAttribution().stored(body: "edited by hand", author: "human", previous: [])
            try store.appendRevision(
                NewNoteRevision(
                    docID: document.id, author: "human", state: .applied, body: "edited by hand",
                    blocksJSON: attribution.json, now: Date(timeIntervalSince1970: 200),
                    expectedHeadID: document.headRevisionID))
        }
        notes.library.close()
    }

    func close(_ reason: ClosedNotes) throws {
        switch reason {
        case .keyRefused: keychain.refuseNotesKey()
        case .fileUnreadable:
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: notesFile.path)
        }
    }

    func started() async -> AppCoordinator {
        let coordinator = AppCoordinator(
            environment: environment,
            pluginTypes: [MeetingsPlugin.self, DictationPlugin.self, NotesPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        return coordinator
    }

    /// The copies of `owner` in the file, read after whatever closed it was undone.
    func copiesInTheFile(of owner: PluginID) throws -> Int {
        keychain.allowNotesKey()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: notesFile.path)
        let notes = NotesPlugin(context: environment.makeContext(for: NotesPlugin.manifest))
        notes.library.open()
        defer { notes.library.close() }
        return try #require(notes.library.store).keptCopyCount(owner: owner)
    }

    var hasNotesFile: Bool { FileManager.default.fileExists(atPath: notesFile.path) }

    func tearDown() { try? FileManager.default.removeItem(at: environment.dataRoot) }
}

/// Clear Library, Clear History and Erase Data of Meetings and Dictation, by whether Notes can be opened.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct EraseDataWithNotesTests {
    nonisolated static let owners = [MeetingsPlugin.manifest.id, DictationPlugin.manifest.id]

    /// What a row's "Erase Data…" reads before its sheet opens, in the row's order, and the sheet made from it.
    private func eraseSheet(
        _ controls: FeatureControls, of owner: PluginID, in host: PluginHost
    ) async throws -> DestructiveConfirmation {
        let manifest = try #require(host.entries.first { $0.manifest.id == owner }).manifest
        let unreadable = await controls.keptNoteCopiesAreUnreadable(of: owner)
        let count = unreadable ? 0 : await controls.keptNoteCopies(of: owner)
        return FeatureEraseRow.confirmation(for: manifest, keptCopies: count, copiesUnreadable: unreadable)
    }

    private func plugin<Plugin: LintelPlugin>(_ type: Plugin.Type, in host: PluginHost) throws -> Plugin {
        try #require(host.entries.first { $0.manifest.id == Plugin.manifest.id }?.plugin as? Plugin)
    }

    @Test(arguments: ClosedNotes.allCases, owners)
    func withNotesLockedEraseDataSaysSoAndNeverThatTheCopiesWent(reason: ClosedNotes, owner: PluginID) async throws {
        let rig = try NotesCopiesRig()
        defer { rig.tearDown() }
        try rig.close(reason)
        let coordinator = await rig.started()
        let controls = FeatureControls(host: coordinator.host) {}

        let sheet = try await eraseSheet(controls, of: owner, in: coordinator.host)
        #expect(sheet.note?.key == DestructiveConfirmation.notesLocked.key)
        #expect(sheet.option == nil)
        // The box ticked on a sheet that was read while Notes could still be opened.
        let message = await controls.erase(owner, alsoDeleteKeptCopies: true)
        #expect(message?.isEmpty == false)
        await coordinator.host.stop()
        #expect(try rig.copiesInTheFile(of: owner) == 1)
    }

    @Test(arguments: ClosedNotes.allCases)
    func withNotesLockedClearSaysSoAndNeverThatTheCopiesWent(reason: ClosedNotes) async throws {
        let rig = try NotesCopiesRig()
        defer { rig.tearDown() }
        try rig.close(reason)
        let coordinator = await rig.started()
        let meetings = try plugin(MeetingsPlugin.self, in: coordinator.host).ui.model
        let history = try plugin(DictationPlugin.self, in: coordinator.host).historyModel

        await meetings.refreshKeptCopies()
        await history.refreshKeptCopies()
        let library = MeetingsConfirmations.clearLibraryInMainWindow(
            keptCopies: meetings.keptCopyCount, copiesUnreadable: meetings.keptCopiesUnreadable)
        let entries = HistorySection.confirmationInMainWindow(
            keptCopies: history.keptCopyCount, copiesUnreadable: history.keptCopiesUnreadable)
        for sheet in [library, entries] {
            #expect(sheet.note?.key == DestructiveConfirmation.notesLocked.key)
            #expect(sheet.option == nil)
        }
        // The box ticked on a sheet that was read while Notes could still be opened.
        await meetings.clearLibrary(alsoDeleteKeptCopies: true)?.value
        await history.clear(alsoDeleteKeptCopies: true)?.value
        #expect(meetings.privacyFailed)
        #expect(meetings.privacyMessage?.isEmpty == false)
        #expect(history.errorMessage?.isEmpty == false)
        await coordinator.host.stop()
        for owner in Self.owners { #expect(try rig.copiesInTheFile(of: owner) == 1) }
    }

    @Test(arguments: owners)
    func withNotesOpenEraseDataOffersTheBoxAndDeletesTheCopies(owner: PluginID) async throws {
        let rig = try NotesCopiesRig()
        defer { rig.tearDown() }
        let coordinator = await rig.started()
        let controls = FeatureControls(host: coordinator.host) {}

        let sheet = try await eraseSheet(controls, of: owner, in: coordinator.host)
        #expect(sheet.note == nil)
        #expect(sheet.option != nil)
        #expect(await controls.erase(owner, alsoDeleteKeptCopies: true) == nil)
        await coordinator.host.stop()
        #expect(try rig.copiesInTheFile(of: owner) == 0)
    }

    @Test(arguments: owners)
    func withoutNotesTheSheetsSayNothingAboutThem(owner: PluginID) async throws {
        let rig = try NotesCopiesRig(seeds: false)
        defer { rig.tearDown() }
        let coordinator = await rig.started()
        let controls = FeatureControls(host: coordinator.host) {}
        let meetings = try plugin(MeetingsPlugin.self, in: coordinator.host).ui.model
        let history = try plugin(DictationPlugin.self, in: coordinator.host).historyModel

        let sheet = try await eraseSheet(controls, of: owner, in: coordinator.host)
        #expect(sheet.note == nil)
        #expect(sheet.option == nil)
        await meetings.refreshKeptCopies()
        await history.refreshKeptCopies()
        #expect(!meetings.keptCopiesUnreadable && !history.keptCopiesUnreadable)
        #expect(await controls.erase(owner, alsoDeleteKeptCopies: true) == nil)
        await coordinator.host.stop()
        #expect(!rig.hasNotesFile)
    }
}
