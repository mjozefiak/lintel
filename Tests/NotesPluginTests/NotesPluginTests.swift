import Foundation
import LintelKit
import SwiftUI
import Synchronization
import Testing

@testable import NotesPlugin

@Suite @MainActor struct NotesPluginTests {
    @Test func manifestValues() {
        let manifest = NotesPlugin.manifest
        #expect(manifest.id == "notes")
        #expect(manifest.order == 5)
        #expect(manifest.defaultEnabled)
        #expect(!manifest.canBeDisabled)
        #expect(manifest.settingsGroup == .lintel)
    }

    @Test func theSectionStubIsRegisteredThroughWorkspaceSections() throws {
        let plugin: any LintelPlugin = NotesPlugin(context: makeContext())
        let section = try #require(plugin.workspaceSections.first)
        #expect(plugin.workspaceSections.count == 1)
        #expect(section.id == "notes")
        #expect(section.symbolName == "note.text")
        #expect(section.order == NotesPlugin.manifest.order)
        _ = section.makeView()
    }

    @Test func theOtherContributionsStayEmpty() {
        let plugin: any LintelPlugin = NotesPlugin(context: makeContext())
        #expect(plugin.searchSources.isEmpty)
        #expect(plugin.commands.isEmpty)
        #expect(plugin.panelModes.isEmpty)
        #expect(plugin.onboardingSteps.isEmpty)
        #expect(plugin.requiredPermissions.isEmpty)
        #expect(plugin.noteSources.isEmpty)
        #expect(plugin.modelUsage.count == 1)  // the optional notes model (step 4.7)
    }

    /// The listener that hands a change of the sources to the section's list ends with the plugin: after
    /// `deactivate()` its stream is over. `activate()` subscribes it last.
    @Test(.timeLimit(.minutes(5))) func deactivationEndsTheListenerOfTheSourceSet() async throws {
        let streams = Mutex<[(continuation: AsyncStream<Void>.Continuation, isOver: Bool)]>([])
        let plugin = NotesPlugin(
            context: makeContext(noteSourcesChanged: {
                let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                let index = streams.withLock {
                    $0.append((continuation, false))
                    return $0.count - 1
                }
                continuation.onTermination = { _ in streams.withLock { $0[index].isOver = true } }
                return stream
            }))
        try await plugin.activate()
        #expect(streams.withLock { $0.last?.isOver } == false)
        await plugin.deactivate()
        #expect(streams.withLock { $0.last?.isOver } == true)
    }

    @Test func activationAndDeactivationTouchNeitherFilesNorKeychain() async throws {
        let storage = FileManager.default.temporaryDirectory.appending(
            path: "lintel-notes-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let keychain = CountingKeychain()
        let plugin = NotesPlugin(context: makeContext(storage: storage, keychain: keychain))
        try await plugin.activate()
        _ = plugin.workspaceSections
        await plugin.deactivate()
        try await plugin.activate()
        await plugin.deactivate()
        #expect(keychain.calls == 0)
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        // Only the explicit Erase Data touches the Keychain (it removes the item), and it never opens the store.
        try await plugin.eraseData()
        #expect(keychain.calls == 1)
        #expect(!FileManager.default.fileExists(atPath: storage.path))
    }

    /// The lazy-store rule in a release build (spec "Phasing", step 7.1): on a fresh profile showing the section,
    /// listing, opening a note, reading its history and comments and the sweeps leave no Keychain item, no
    /// `notes.sqlite` and no `plugins.notes.*` key; only the first write (a new note) opens the library.
    @Test func aFreshProfileShowsTheSectionWithoutAKeychainItemAFileOrAKey() async throws {
        let storage = FileManager.default.temporaryDirectory.appending(
            path: "lintel-notes-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: storage) }
        let keychain = CountingKeychain()
        let settings = MemorySettings()
        let key = Fixtures.key("meetings", "orchard")
        let source = ScriptedNoteSource(
            "meetings",
            items: [NoteSummary(id: key, kind: .meeting, title: "Orchard", startedAt: Fixtures.epoch)])
        source.contents[key] = NoteContent(
            summary: source.items[0],
            layers: [NoteLayer(id: "notes", author: .agent, markdown: "Ship it.", version: "1")], speakers: [],
            details: [])
        let plugin = NotesPlugin(
            context: makeContext(
                storage: storage, settings: settings, keychain: keychain, noteSources: { [source] }))
        try await plugin.activate()
        let model = plugin.workspace
        await model.refresh()
        #expect(model.rows.map(\.id.key) == [key])
        model.open(.live(key))
        await model.loadContent(.live(key))
        await model.loadHistory(for: .live(key))
        await plugin.documents.flushAll()
        await model.environment.reconcile(key)
        #expect(keychain.calls == 0)
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        #expect(settings.isEmpty)
        // The first write is the first need: it opens the library.
        await model.newNote()
        #expect(keychain.calls > 0)
    }

    @Test func fixturesAppearOnlyWhenTheQAKeyIsOn() async {
        // Without fixtures the listing reads the store, which opens on that first need: in a temporary folder.
        let storage = FileManager.default.temporaryDirectory.appending(
            path: "lintel-notes-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: storage) }
        let off = NotesPlugin(context: makeContext(storage: storage, keychain: MemoryKeychain()))
        await off.workspace.refresh()
        #expect(off.workspace.rows.isEmpty)
        let settings = MemorySettings()
        PluginSettings(pluginID: "notes", store: settings).set(true, for: NotesSettingsKey.qaFixtures)
        let on = NotesPlugin(context: makeContext(settings: settings))
        await on.workspace.refresh()
        let notes = NotesQAFixtures.summaries().filter { !NoteCollection.isDictation(key: $0.id, kind: $0.kind) }
        #expect(on.workspace.rows.count == NotesQAFixtures.summaries().count)
        #expect(on.workspace.rows.count > 0)
        await on.workspace.setCollection(.dictations)
        #expect(on.workspace.rows.count == NotesQAFixtures.summaries().count - notes.count)
        #expect(on.workspace.rows.count == 2)
    }

    @Test func fixtureKeysBelongToTheirOwnersAndAreUnique() {
        let summaries = NotesQAFixtures.summaries()
        let keys = summaries.map(\.id)
        #expect(Set(keys).count == keys.count)
        for summary in summaries {
            let owner: PluginID = summary.kind == .meeting ? "meetings" : "dictation"
            #expect(summary.kind == .meeting || summary.kind == .dictation)
            #expect(summary.id.pluginID == owner)
            #expect(NotesQAFixtures.content(for: summary.id) != nil)
        }
    }

    @Test func theSectionHandlesAnOpenNoteRouteAndLeavesTheFullWindowBeforeTheWindowCloses() throws {
        let plugin = NotesPlugin(context: makeContext())
        let section = try #require(plugin.workspaceSections.first)
        #expect(!section.handleRoute(WorkspaceRoute(kind: "openModels", id: "x")))
        #expect(!section.handleClose())
        #expect(!section.hidesSidebar())
        #expect(section.handleRoute(NoteRoute.route(for: NotesQAFixtures.meetingID)))
        #expect(section.handleRoute(NoteRoute.route(for: NotesQAFixtures.dictationID)))
        // One note at a time: the second route replaced the first and is selected in the list.
        #expect(plugin.workspace.currentID == .live(NotesQAFixtures.dictationID))
        #expect(plugin.workspace.explorer.selection == .live(NotesQAFixtures.dictationID))
        #expect(section.hidesSidebar())
        // ⌘W leaves the full window first (the window stays), then closes the window.
        #expect(section.handleClose())
        #expect(!plugin.workspace.isFullWindow)
        #expect(!section.hidesSidebar())
        #expect(!section.handleClose())
    }

    @Test func deactivateWritesTheTypedTextBeforeTheStoreCloses() async throws {
        let harness = try NotesHarness()
        let plugin = NotesPlugin(
            context: makeContext(
                storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain))
        plugin.library.open()
        let store = try #require(plugin.library.store)
        let created = try store.insertDocument(.overlay("m1"))
        let key = NoteKey(pluginID: "meetings", id: "m1")
        let writer = RevisionWriter(store: store, target: .existing(docID: created.docID), log: harness.log)
        _ = plugin.documents.writer(for: .live(key, layer: "notes"), item: .live(key)) { writer }
        writer.submit("typed just before quitting")
        await plugin.deactivate()
        let reopened = try harness.openStore()
        #expect(try reopened.headRevision(of: created.docID)?.body == "typed just before quitting")
    }
}
