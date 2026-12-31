import Foundation
import LintelKit
import Testing
import os

@testable import NotesPlugin

/// A context for the Start tests: the flag, the shell's commands and shortcuts.
@MainActor
func makeStartContext(
    released: Set<String> = ["start"],
    commands: [CommandInfo] = [],
    shortcuts: [String: KeyShortcut] = [:],
    recorder: @escaping @MainActor @Sendable () -> (any LiveRecorder)? = { nil },
    sources: [any NoteSource] = [],
    openNote: @escaping @MainActor @Sendable (NoteKey) -> Bool = { _ in false },
    sourcesChanged: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
    openModels: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
    workspace: any WorkspaceClient = NoWorkspace(),
    keychain: any KeychainClient = CountingKeychain(),
    storage: URL? = nil,
    voiceRecorder: @escaping @MainActor @Sendable () -> (any VoiceRecording)? = { nil }
) -> PluginContext {
    PluginContext(
        storageDirectory: storage
            ?? FileManager.default.temporaryDirectory.appending(
                path: "lintel-start-tests-\(UUID().uuidString)", directoryHint: .isDirectory),
        settings: PluginSettings(pluginID: "notes", store: MemorySettings()),
        usage: NoUsage(),
        logger: Logger(subsystem: "com.lintelapp.tests", category: "notes"),
        keychain: keychain,
        pasteboard: NoPasteboard(),
        events: NoEvents(),
        workspace: workspace,
        permissions: NoPermissions(),
        clock: ContinuousClock(),
        availableCommands: { commands },
        openModels: openModels,
        commandShortcut: { shortcuts[$0] },
        noteSources: { sources },
        noteSourcesChanged: sourcesChanged,
        openNote: openNote,
        liveRecorder: recorder,
        releasedFeatures: released,
        voiceRecorder: voiceRecorder
    )
}

@MainActor
@Suite("Start: the section")
struct StartSectionTests {
    @Test func onlyTheFlagAddsTheSection() {
        #expect(NotesPlugin(context: makeStartContext(released: [])).workspaceSections.map(\.id) == ["notes"])
        #expect(NotesPlugin(context: makeStartContext()).workspaceSections.map(\.id) == ["start", "notes"])
    }

    @Test func startComesFirst() throws {
        let sections = NotesPlugin(context: makeStartContext()).workspaceSections
        let start = try #require(sections.first)
        let notes = try #require(sections.last)
        #expect(start.order < notes.order)
        #expect(String(localized: start.title) == "Start")
        #expect(start.symbolName == "house")
        // One sidebar row drawn by the shell, and the Notes routes stay with Notes.
        #expect(start.sidebar == nil)
        #expect(!start.handleRoute(NoteRoute.route(for: Fixtures.key("meetings", "m"))))
    }

    @Test func startOffersHideContent() throws {
        let plugin = NotesPlugin(context: makeStartContext())
        let start = try #require(plugin.workspaceSections.first)
        let notes = try #require(plugin.workspaceSections.last)
        let shortcut = NotesWorkspaceModel.hideContentShortcut
        let hide = try #require(start.menuItems.first { $0.shortcut == shortcut })
        let inNotes = try #require(notes.menuItems.first { $0.shortcut == shortcut })
        #expect(hide.title.key == inNotes.title.key)

        #expect(!plugin.workspace.hidesContent)
        hide.run()
        #expect(plugin.workspace.hidesContent)
        // One mode, whichever section switched it.
        inNotes.run()
        #expect(!plugin.workspace.hidesContent)
    }

    /// New Note and Go to Note work from Start too (an assumption of the spec, S7).
    @Test func startOffersNewNoteAndGoToNote() throws {
        let start = try #require(NotesPlugin(context: makeStartContext()).workspaceSections.first)
        #expect(
            start.menuItems.map(\.title.key) == ["New Note", "Go to Note…", "Hide content"])
    }
}
