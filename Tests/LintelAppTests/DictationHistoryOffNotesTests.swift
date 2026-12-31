import Foundation
import LintelKit
import LintelTestSupport
import LintelUI
import Testing

@testable import DictationPlugin
@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Notes with a dictation history that is switched off, in the app's own wiring over a temporary data root:
/// `AppCoordinator` and `PluginHost` with Meetings, Dictation and Notes, encrypted databases, invented words.
@MainActor
private final class OffRig {
    static let words = ["Kumkwat alfa zmyslone", "Drugie dyktowanie beta"]
    static let edited = "poprawione recznie"

    let environment: AppEnvironment
    let settings = InMemorySettingsStore()
    private let pluginTypes: [any LintelPlugin.Type]
    private(set) var coordinator: AppCoordinator!

    init(dictation: Bool = true) throws {
        QuietMeetings.install()
        let name = "lintel-app-history-off-\(UUID().uuidString)"
        let root = TestDirectory.root.appending(path: name, directoryHint: .isDirectory)
        try AppEnvironment.createPrivateDirectory(root, fileManager: .default)
        environment = AppEnvironment(
            dataRoot: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
            settings: settings, keychain: InMemoryKeychainClient(), pasteboardName: .init(name),
            usage: InMemoryUsageRecorder(), registersGlobalHotkeys: false)
        pluginTypes =
            dictation
            ? [MeetingsPlugin.self, DictationPlugin.self, NotesPlugin.self] : [MeetingsPlugin.self, NotesPlugin.self]
    }

    func start() async {
        make()
        await coordinator.host.start()
    }

    /// `beforeStart` runs when the plugins exist and none is active yet.
    func start(beforeStart: @MainActor (OffRig) throws -> Void) async throws {
        make()
        try beforeStart(self)
        await coordinator.host.start()
    }

    private func make() {
        coordinator = AppCoordinator(
            environment: environment, pluginTypes: pluginTypes, registrar: InMemoryHotkeyRegistrar(),
            occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
    }

    /// The Notes of each start, to close at the end: one test starts the app twice.
    private var stopped: [NotesPlugin] = []

    func stop() async {
        if let notes = try? notes { stopped.append(notes) }
        await coordinator.host.stop()
    }

    func end() async {
        await stop()
        // Closes the library this test opened, so that no work of its index runs while the process ends.
        for notes in stopped { notes.library.close() }
        try? FileManager.default.removeItem(at: environment.dataRoot)
        FileManager.default.createFile(atPath: environment.dataRoot.path(percentEncoded: false), contents: nil)
    }

    private func plugin<Plugin: LintelPlugin>(_ type: Plugin.Type) throws -> Plugin {
        try #require(coordinator.host.entries.first { $0.manifest.id == Plugin.manifest.id }?.plugin as? Plugin)
    }

    var dictation: DictationPlugin { get throws { try plugin(DictationPlugin.self) } }
    var notes: NotesPlugin { get throws { try plugin(NotesPlugin.self) } }
    var model: NotesWorkspaceModel { get throws { try notes.workspace } }

    var notesStore: NotesStore {
        get throws {
            let notes = try notes
            notes.library.open()
            return try #require(notes.library.store)
        }
    }

    func storeHistoryOff() {
        settings.setValue(.bool(false), forKey: "plugins.dictation.historyEnabled")
    }

    func seed(_ texts: [String] = words) throws {
        let history = try dictation.history
        let store = try #require(history.store)
        for (index, text) in texts.enumerated() {
            _ = try store.insert(
                DictationEntry(
                    createdAt: Date().addingTimeInterval(-Double(index + 1) * 60), durationMs: 4_000, rawText: text,
                    formattedText: nil, formatMode: .raw, formatStatus: .none, detectedLanguages: "pl",
                    speechModelID: "m", formatterModel: nil, targetBundleID: nil, pasteResult: .pasted))
        }
        history.refreshCount()
    }

    /// The section comes on screen, as `.task { model.run() }` does, and `body` looks at what its first read showed.
    func visit(_ body: @MainActor (NotesWorkspaceModel) async throws -> Void = { _ in }) async throws {
        let model = try model
        let shown = Latch()
        model.firstReadShown = { shown.open() }
        let run = Task { await model.run() }
        await shown.wait()
        // A source that was only slow under load is read again by the model.
        await waitForObserved("every source to answer") { !model.late.isAwaited }
        try await body(model)
        model.firstReadShown = nil
        run.cancel()
        await run.value
    }

    /// The row's preview, and with `fullWindow` the note in the full window, as their views read them.
    func look(at id: NoteItemID, fullWindow: Bool) async throws {
        let model = try model
        model.select(row: id)
        await model.loadPreview(id)
        if fullWindow {
            model.open(id)
            await model.loadContent(id)
        }
    }

    /// Makes a copy in Notes of the dictation of `row`, with words the user wrote.
    @discardableResult
    func editCopy(of id: NoteItemID) async throws -> Int64 {
        let source = try dictation.noteSource
        let content = try #require(try await source.content(for: id.key))
        let layer = try #require(content.layers.first)
        let store = try notesStore
        let plan = try #require(OverlaySeeder.plan(content: content, layerID: layer.id))
        let document = try OverlaySeeder.seed(plan, in: store, now: Date())
        let blocks = BlockAttribution().stored(body: Self.edited, author: "human", previous: [])
        _ = try store.appendRevision(
            NewNoteRevision(
                docID: document.id, author: "human", state: .applied, body: Self.edited, blocksJSON: blocks.json,
                now: Date(), expectedHeadID: document.headRevisionID))
        return document.id
    }

    func head(of docID: Int64) throws -> String? { try notesStore.headRevision(of: docID)?.body }
}

/// Everything of the history's words that is on the model: rows, snippets, previews and the open note.
@MainActor
private func wordsOnScreen(_ model: NotesWorkspaceModel) -> [String] {
    var texts: [String] = []
    for row in model.rows {
        texts.append(row.summary.title ?? "")
        texts += row.summary.matches.map(\.snippet)
    }
    for document in model.documents.values {
        texts.append(document.summary?.title ?? "")
        texts += document.layers.map(\.markdown)
        texts += document.blocks.map(\.source)
        texts.append(document.markdown ?? "")
    }
    return texts.filter { text in
        ["kumkwat", "alfa", "beta", "drugie"].contains { text.localizedCaseInsensitiveContains($0) }
    }
}

@MainActor
private func expectNoMessage(_ model: NotesWorkspaceModel, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(model.unavailable.isEmpty, sourceLocation: sourceLocation)
    #expect(model.lateNotice == nil, sourceLocation: sourceLocation)
}

enum Erasure: String, CaseIterable, Sendable {
    case clearHistory, eraseData
}

enum SwitchedOff: String, CaseIterable, Sendable {
    case history, plugin
}

enum OldState: String, CaseIterable, Sendable {
    case noDatabase, database, databaseAndNote
}

/// What Dictation is, as the section has to tell it apart.
extension HistorySettingsModel {
    /// Off as the user does it: with entries the question comes first, and "Keep Old Entries" answers it.
    func switchOff() async {
        isEnabled = false
        await question?.value
        if asksAboutOldEntries { keepOldEntries() }
    }
}

enum DictationIs: String, CaseIterable, Sendable {
    case pluginOff, historyOff, on
    /// Switched off after its history was: off, like any switched-off plugin.
    case pluginAndHistoryOff
}

/// What an empty list says: the start and the end of its sentence (the whole one, unless it names the shortcut),
/// its line of help and whether it offers Settings.
private struct Said {
    var starts: String
    var ends: String
    var hint: String?
    var offersSettings: Bool
    /// The meetings list's own button.
    var records = false

    init(_ sentence: String, hint: String? = nil, settings: Bool = false, records: Bool = false) {
        (starts, ends, self.hint, offersSettings) = (sentence, sentence, hint, settings)
        self.records = records
    }

    init(from starts: String, to ends: String) {
        (self.starts, self.ends, hint, offersSettings) = (starts, ends, nil, false)
    }

    static func expected(_ collection: NoteCollection, _ dictation: DictationIs, meetings: Bool) -> Said {
        let meetingsSentence = "Your notes will appear here. Record a meeting and Lintel writes the notes."
        let turnOnDictation = "Turn on dictation in Settings."
        let history = Said("The dictation history is off. Turn it on in Settings → Dictation.", settings: true)
        switch (collection, dictation) {
        // The voice list is offered only with the voice notes feature, off here: the section stays on All notes.
        case (.voice, _): return expected(.all, dictation, meetings: meetings)
        case (.meetings, _):
            return meetings
                ? Said(
                    "Your meetings will show up here",
                    hint: "Record a conversation. Notes follow a moment later.", records: true)
                : Said("Meetings are off.", hint: "Turn on meetings in Settings.", settings: true)
        case (.dictations, .pluginOff), (.dictations, .pluginAndHistoryOff):
            return Said("Dictation is off.", hint: turnOnDictation, settings: true)
        case (.dictations, .historyOff): return history
        case (.dictations, .on): return Said(from: "Hold ", to: "Your dictations appear here.")
        case (.all, .pluginOff), (.all, .pluginAndHistoryOff):
            return meetings
                ? Said(meetingsSentence, hint: turnOnDictation, settings: true)
                : Said(
                    "Your notes will appear here.", hint: "Turn on meetings or dictation in Settings.", settings: true)
        case (.all, .historyOff): return meetings ? Said(meetingsSentence) : history
        case (.all, .on):
            return Said(
                from: meetings ? meetingsSentence : "Your notes will appear here. Hold ", to: "to dictate in any app.")
        }
    }
}

/// What the section says when it has nothing of dictation to show.
private struct Look: Equatable {
    var screens: [String] = []
    var counts: [Int?] = []
    var status: [String] = []
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct DictationHistoryOffNotesTests {
    @Test(arguments: Erasure.allCases, [false, true])
    func deletedDictationsLeaveThePreviewAndTheSearch(erasure: Erasure, fullWindow: Bool) async throws {
        for searching in [false, true] {
            let rig = try OffRig()
            await rig.start()
            try rig.seed()
            try await rig.visit { model in
                if searching {
                    model.searchText = "kumkwat"
                    await model.runSearch()
                }
                let first = try #require(model.rows.first)
                try await rig.look(at: first.id, fullWindow: fullWindow)
                #expect(!wordsOnScreen(model).isEmpty)
            }

            try await rig.dictation.historyModel.switchOff()
            switch erasure {
            case .clearHistory:
                try rig.dictation.historyModel.clear()
                #expect(try rig.dictation.historyModel.errorMessage == nil)
            case .eraseData:
                #expect(await FeatureControls(host: rig.coordinator.host) {}.erase("dictation") == nil)
            }

            try await rig.visit { model in
                #expect(wordsOnScreen(model) == [], "searching=\(searching)")
                #expect(model.rows.isEmpty)
                #expect(model.total == 0)
                expectNoMessage(model)
                if fullWindow {
                    #expect(model.currentDocument?.content == nil)
                    #expect(model.currentDocument?.phase == .unavailable)
                }
                if !searching { #expect(model.sidebarCount(of: .dictations) == 0) }
            }
            await rig.end()
        }
    }

    private func look(_ rig: OffRig) async throws -> Look {
        var look = Look()
        try await rig.visit { model in
            expectNoMessage(model)
            for collection in [NoteCollection.all, .dictations] {
                await model.setCollection(collection)
                look.screens.append("\(model.screen)")
                look.status.append("\(model.statusLine?.text ?? "-")|\(model.statusRight)")
            }
            look.counts = NoteCollection.allCases.map { model.sidebarCount(of: $0) }
            model.searchText = "nothingofthekind"
            await model.runSearch()
            look.screens.append("\(model.screen)")
            expectNoMessage(model)
            await model.clearSearch()
        }
        return look
    }

    /// The empty states differ on purpose: `theEmptySectionSaysWhatIsSwitchedOff`.
    @Test(arguments: OldState.allCases)
    func aStartWithTheHistoryOffFailsNothing(state: OldState) async throws {
        var looks: [Look] = []
        for dictation in [true, false] {
            let rig = try OffRig(dictation: dictation)
            if state != .noDatabase {
                await rig.start()
                if dictation { try rig.seed() }
                if state == .databaseAndNote {
                    let store = try rig.notesStore
                    let key = try store.createManualNote(now: Date(timeIntervalSince1970: 1_800_000_000))
                    try store.setTitleOverride(key: key, title: "Moja notatka", now: Date())
                }
                await rig.stop()
            }
            rig.storeHistoryOff()
            await rig.start()
            looks.append(try await look(rig))
            await rig.end()
        }
        #expect(looks[0] == looks[1])
    }

    @Test(arguments: DictationIs.allCases, [true, false])
    func theEmptySectionSaysWhatIsSwitchedOff(dictation: DictationIs, meetings: Bool) async throws {
        let rig = try OffRig()
        await rig.start()
        switch dictation {
        case .pluginOff: await rig.coordinator.host.setEnabled(false, for: "dictation")
        case .historyOff: try await rig.dictation.historyModel.switchOff()
        case .on: break
        case .pluginAndHistoryOff:
            try await rig.dictation.historyModel.switchOff()
            await rig.coordinator.host.setEnabled(false, for: "dictation")
        }
        if !meetings { await rig.coordinator.host.setEnabled(false, for: "meetings") }
        let recordingOff = (dictation == .pluginOff || dictation == .pluginAndHistoryOff) && !meetings

        try await rig.visit { model in
            for collection in NoteCollection.allCases {
                await model.setCollection(collection)
                let said = model.emptyContent
                let expected = Said.expected(collection, dictation, meetings: meetings)
                #expect(
                    said.message.hasPrefix(expected.starts) && said.message.hasSuffix(expected.ends),
                    "\(collection): \(said.message)")
                #expect(said.hint == expected.hint, "\(collection)")
                #expect(
                    said.action == (expected.offersSettings ? .openSettings : expected.records ? .recordMeeting : nil),
                    "\(collection)")
                #expect(model.screen == .empty(recordingOff: recordingOff), "\(collection)")
                #expect(model.statusLine?.text == (recordingOff ? "Recording off" : "Ready"), "\(collection)")
            }
        }
        await rig.end()
    }

    /// The section was on screen and left: a source that goes then takes its rows and its text with it at once, so
    /// that coming back draws nothing of it.
    @Test(arguments: SwitchedOff.allCases)
    func whatASwitchedOffSourceShowedLeavesWhileTheSectionIsAway(what: SwitchedOff) async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        try await rig.visit { model in
            let first = try #require(model.rows.first)
            try await rig.look(at: first.id, fullWindow: true)
        }
        let model = try rig.model
        #expect(!wordsOnScreen(model).isEmpty)

        switch what {
        case .history: try await rig.dictation.historyModel.switchOff()
        case .plugin: await rig.coordinator.host.setEnabled(false, for: "dictation")
        }

        await waitForObserved("the list is read off screen") { model.rows.isEmpty && wordsOnScreen(model).isEmpty }
        await rig.end()
    }

    @Test(arguments: SwitchedOff.allCases, [false, true])
    func switchingOffMidwayIsCleanAtTheFirstReturn(what: SwitchedOff, fullWindow: Bool) async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        try await rig.visit { model in
            let first = try #require(model.rows.first)
            try await rig.look(at: first.id, fullWindow: fullWindow)
        }

        switch what {
        case .history: try await rig.dictation.historyModel.switchOff()
        case .plugin: await rig.coordinator.host.setEnabled(false, for: "dictation")
        }

        try await rig.visit { model in
            #expect(wordsOnScreen(model) == [])
            #expect(model.rows.isEmpty)
            #expect(model.total == 0)
            #expect(model.sidebarCount(of: .dictations) == 0)
            expectNoMessage(model)
        }
        await rig.end()
    }

    @Test(arguments: [false, true])
    func switchingOnAgainBringsTheEntriesBack(fullWindow: Bool) async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        var opened: NoteItemID?
        try await rig.visit { model in
            let first = try #require(model.rows.first)
            opened = first.id
            try await rig.look(at: first.id, fullWindow: fullWindow)
        }
        try await rig.dictation.historyModel.switchOff()
        try await rig.visit()
        try rig.dictation.historyModel.isEnabled = true

        try await rig.visit { model in
            #expect(model.rows.count == 2)
            expectNoMessage(model)
            if fullWindow {
                let id = try #require(opened)
                #expect(model.documents[id]?.phase == .loaded)
                #expect(model.documents[id]?.markdown?.contains("Kumkwat") == true)
            }
        }
        await rig.end()
    }

    /// A copy of a dictation that was deleted while the history was off: once the history is on again Notes can ask
    /// about it, and does so without waiting for the ten-minute pass. Lintel is started again in between, so no
    /// pass of the sweep that began before is left to ask.
    @Test func aCopyOfADeletedDictationSaysSoAsSoonAsTheHistoryIsOnAgain() async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        var docID: Int64 = 0
        try await rig.visit { model in
            docID = try await rig.editCopy(of: try #require(model.rows.last).id)
        }
        try await rig.dictation.historyModel.switchOff()
        try rig.dictation.historyModel.clear()
        await rig.stop()
        let passes = LintelTestSupport.CountLatch()
        try await rig.start { try $0.notes.trashSweepPassFinished = { passes.increment() } }
        await passes.wait(atLeast: 1)
        try await rig.visit()
        try rig.dictation.historyModel.isEnabled = true

        try await rig.visit { model in
            await waitForObserved("the copy of a removed recording") {
                model.rows.map(\.badge) == [.recordingRemoved]
            }
            await waitForObserved("every source to answer") { !model.late.isAwaited }
            expectNoMessage(model)
        }
        #expect(try rig.head(of: docID) == OffRig.edited)
        await rig.end()
    }

    @Test(arguments: [false, true])
    func anEditedCopyStaysWithATrueLabel(cleared: Bool) async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        var docID: Int64 = 0
        var copy: NoteItemID?
        try await rig.visit { model in
            let row = try #require(model.rows.last)
            copy = row.id
            docID = try await rig.editCopy(of: row.id)
            await model.refresh()
            try await rig.look(at: row.id, fullWindow: true)
        }

        try await rig.dictation.historyModel.switchOff()
        if cleared { try rig.dictation.historyModel.clear() }

        try await rig.visit { model in
            let kept = try #require(copy)
            #expect(model.rows.map(\.id) == [kept])
            #expect(model.rows.first?.badge == .sourceOff("dictation"))
            #expect(model.total == 1)
            expectNoMessage(model)
        }
        #expect(try rig.head(of: docID) == OffRig.edited)
        await rig.end()
    }

    @Test func alsoDeletingTheKeptCopiesWorksWithTheHistoryOff() async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        try await rig.visit { model in
            let row = try #require(model.rows.last)
            try await rig.editCopy(of: row.id)
            await model.refresh()
            try await rig.look(at: row.id, fullWindow: true)
        }

        try await rig.dictation.historyModel.switchOff()
        let history = try rig.dictation.historyModel
        await history.clear(alsoDeleteKeptCopies: true)?.value
        #expect(try rig.dictation.historyModel.errorMessage == nil)

        try await rig.visit { model in
            #expect(model.rows.isEmpty)
            #expect(model.total == 0)
            expectNoMessage(model)
        }
        #expect(try rig.notesStore.keptCopyCount(owner: "dictation") == 0)
        await rig.end()
    }

    @Test func wordsTypedInTheOpenEditorAreKeptWhenTheHistoryGoesOff() async throws {
        let rig = try OffRig()
        await rig.start()
        try rig.seed()
        var docID: Int64 = 0
        var copy: NoteItemID?
        let typed = "dopisane bez zapisu"
        try await rig.visit { model in
            let row = try #require(model.rows.last)
            copy = row.id
            docID = try await rig.editCopy(of: row.id)
            await model.refresh()
            try await rig.look(at: row.id, fullWindow: true)
            model.toggleEditing()
            let session = try #require(model.currentDocument?.session)
            session.handle(NoteEditorEdit(text: typed, range: 0..<typed.utf16.count, changeInLength: 1))
        }

        try await rig.dictation.historyModel.switchOff()
        try await rig.visit { model in
            let id = try #require(copy)
            let document = try #require(model.documents[id])
            #expect(document.session == nil)
            #expect(document.content == nil)
        }
        let writers = try rig.notes.documents
        await writers.flushAll()
        #expect(try rig.head(of: docID) == typed)
        await rig.end()
    }
}
