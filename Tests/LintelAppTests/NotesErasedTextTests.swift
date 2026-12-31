import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import DictationPlugin
@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// No place of Notes shows text read before the last deletion, or before the set of sources changed: in the app's own
/// wiring (`AppCoordinator`, `PluginHost`, Meetings, Dictation and Notes, encrypted databases), with invented words.

/// Each word says where it was written.
nonisolated private enum Word {
    /// The dictation: the cleaned text (copied into Notes when it is edited) and the speech text (never copied).
    static let cleaned = "kumkwat"
    static let speech = "melon"
    /// The meeting: the transcript (never copied) and the notes (copied into Notes when they are edited).
    static let transcript = "morela"
    static let notes = "agrest"
    /// The user's own, only in Notes: an edit, a comment and My notes.
    static let edit = "pigwa"
    static let comment = "nektaryna"
    static let mine = "porzeczka"

    static let ofDictation: Set<String> = [cleaned, speech, edit, comment]
    static let ofMeeting: Set<String> = [transcript, notes, edit, comment, mine]
}

nonisolated enum Subject: String, CaseIterable, Sendable {
    case dictation, meeting

    var owner: PluginID { self == .dictation ? "dictation" : "meetings" }
    fileprivate var words: Set<String> { self == .dictation ? Word.ofDictation : Word.ofMeeting }
    /// The words only the source holds.
    fileprivate var sourceOnly: Set<String> { self == .dictation ? [Word.speech] : [Word.transcript] }
}

/// The ways text goes away.
nonisolated enum Way: String, CaseIterable, Sendable {
    /// The entry or the meeting is deleted; the edited copy in Notes stays.
    case entry
    /// The copy of an entry that is already gone is deleted.
    case copy
    /// "Clear History…" / "Clear Library", without and with "Also delete kept copies".
    case clear, clearWithCopies
    /// "Erase Data" of the feature, without and with "Also delete kept copies".
    case erase, eraseWithCopies
    /// "Erase Notes Data…".
    case eraseNotes
    case historyOff, pluginOff

    fileprivate func applies(to subject: Subject) -> Bool { self != .historyOff || subject == .dictation }

    /// The words nobody can give the screen any more. Everything else is still stored and may be shown.
    fileprivate func forbidden(_ subject: Subject) -> Set<String> {
        switch self {
        case .entry, .clear, .erase, .historyOff, .pluginOff: subject.sourceOnly
        case .copy, .clearWithCopies, .eraseWithCopies: subject.words
        case .eraseNotes: subject == .dictation ? [Word.edit, Word.comment] : [Word.edit, Word.comment, Word.mine]
        }
    }
}

/// Every place of Notes that holds text. A new one belongs here and in `Rig.open` and `Rig.text`.
nonisolated enum Place: String, CaseIterable, Sendable {
    case list, search, palette, preview, deleteSheet
    case fullWindow, history, comments, compare, copy
    case myNotes

    /// The places one open screen holds at the same time.
    enum Screen: String, CaseIterable, Sendable {
        case explorer, document, mine
    }

    var screen: Screen {
        switch self {
        case .list, .search, .palette, .preview, .deleteSheet: .explorer
        case .fullWindow, .history, .comments, .compare, .copy: .document
        case .myNotes: .mine
        }
    }
}

nonisolated struct Case: Sendable, CustomTestStringConvertible {
    var way: Way
    var subject: Subject
    var screen: Place.Screen

    var testDescription: String { "\(way) \(subject) \(screen)" }

    static let all: [Case] = Way.allCases.flatMap { way in
        Subject.allCases.filter(way.applies).flatMap { subject in
            Place.Screen.allCases.filter { $0 != .mine || subject == .meeting }
                .map { Case(way: way, subject: subject, screen: $0) }
        }
    }
}

/// Stored properties that are not held text: the ports, what the user typed to search for (the field, the query, the
/// palette) and the editor's machinery, which holds what the user typed.
private let notHeldText: Set<String> = [
    "environment", "presentation", "_preferences", "preferences", "explorer", "_searchText", "_searchQuery", "query",
    "listedQuery",
    "_session", "session", "onEditingEnded", "_onEditingEnded", "answerSpeakerSuggestion", "resolveAnchor",
    "_$observationRegistrar",
]

/// Every string a value holds, wherever it is, walked by reflection: a new property that keeps text is looked at
/// without being named.
private func strings(in value: Any, seen: inout Set<ObjectIdentifier>, into result: inout [String]) {
    if let string = value as? String {
        result.append(string)
        return
    }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .class, !seen.insert(ObjectIdentifier(value as AnyObject)).inserted { return }
    var current: Mirror? = mirror
    while let level = current {
        for child in level.children where !notHeldText.contains(child.label ?? "") {
            strings(in: child.value, seen: &seen, into: &result)
        }
        current = level.superclassMirror
    }
}

private func words(_ words: Set<String>, in texts: [String]) -> Set<String> {
    words.filter { word in texts.contains { $0.localizedCaseInsensitiveContains(word) } }
}

@MainActor
private final class Rig {
    let environment: AppEnvironment
    private(set) var coordinator: AppCoordinator!
    private let pasteboardName: NSPasteboard.Name
    let subject: Subject

    init(subject: Subject) throws {
        QuietMeetings.install()
        self.subject = subject
        let name = "lintel-app-erased-\(UUID().uuidString)"
        pasteboardName = .init(name)
        let root = TestDirectory.root.appending(path: name, directoryHint: .isDirectory)
        try AppEnvironment.createPrivateDirectory(root, fileManager: .default)
        environment = AppEnvironment(
            dataRoot: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
            settings: InMemorySettingsStore(), keychain: InMemoryKeychainClient(), pasteboardName: pasteboardName,
            usage: InMemoryUsageRecorder(), registersGlobalHotkeys: false)
    }

    func start() async throws {
        coordinator = AppCoordinator(
            environment: environment,
            pluginTypes: [MeetingsPlugin.self, DictationPlugin.self, NotesPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        try seed()
    }

    func end() async {
        let notes = try? notes
        await coordinator.host.stop()
        // Closes the library this test opened, so that no work of its index runs while the process ends.
        notes?.library.close()
        NSPasteboard(name: pasteboardName).releaseGlobally()
        try? FileManager.default.removeItem(at: environment.dataRoot)
        FileManager.default.createFile(atPath: environment.dataRoot.path(percentEncoded: false), contents: nil)
    }

    private func plugin<Plugin: LintelPlugin>(_ type: Plugin.Type) throws -> Plugin {
        try #require(coordinator.host.entries.first { $0.manifest.id == Plugin.manifest.id }?.plugin as? Plugin)
    }

    var dictation: DictationPlugin { get throws { try plugin(DictationPlugin.self) } }
    var meetings: MeetingsPlugin { get throws { try plugin(MeetingsPlugin.self) } }
    var notes: NotesPlugin { get throws { try plugin(NotesPlugin.self) } }
    var model: NotesWorkspaceModel { get throws { try notes.workspace } }

    var notesStore: NotesStore {
        get throws {
            let notes = try notes
            notes.library.open()
            return try #require(notes.library.store)
        }
    }

    private var source: any NoteSource {
        get throws {
            if subject == .dictation { return try dictation.noteSource }
            return try meetings.noteSource
        }
    }

    // MARK: What there is

    private var noteKey: NoteKey!

    private func seed() throws {
        switch subject {
        case .dictation:
            let store = try #require(try dictation.history.store)
            let id = try store.insert(
                DictationEntry(
                    createdAt: Date().addingTimeInterval(-60), durationMs: 4_000,
                    rawText: "\(Word.speech) surowy", formattedText: "\(Word.cleaned) czysty", formatMode: .clean,
                    formatStatus: .ok, detectedLanguages: "pl", speechModelID: "m", formatterModel: "f",
                    targetBundleID: nil, pasteResult: .pasted))
            try dictation.history.refreshCount()
            noteKey = NoteKey(pluginID: "dictation", id: "\(try dictation.history.storeID ?? "")/\(id)")
        case .meeting:
            let store = try #require(try meetings.library.store)
            let uuid = UUID().uuidString.lowercased()
            let id = try store.insertMeeting(
                uuid: uuid, startedAt: Date().addingTimeInterval(-3_600), speechModelID: "m", status: .ready)
            let speaker = try store.insertSpeaker(meetingID: id, label: "S1", isSelf: true, channel: .mic)
            try store.insertSegment(
                meetingID: id, channel: .mic, startMs: 0, endMs: 1_000, text: "\(Word.transcript) w rozmowie",
                speakerID: speaker)
            try store.setNotes(id, markdown: "\(Word.notes) w notatkach", status: .ok)
            try store.setTitle(id, title: "\(Word.notes) spotkanie")
            noteKey = NoteKey(pluginID: "meetings", id: uuid)
        }
    }

    func seedAnother() throws -> NoteKey {
        let store = try #require(try meetings.library.store)
        let uuid = UUID().uuidString.lowercased()
        let id = try store.insertMeeting(
            uuid: uuid, startedAt: Date().addingTimeInterval(-7_200), speechModelID: "m", status: .ready)
        try store.setNotes(id, markdown: "Inne notatki", status: .ok)
        return NoteKey(pluginID: "meetings", id: uuid)
    }

    /// The copy in Notes: an edit and a comment of the user's, and for a meeting My notes.
    private func writeInNotes() async throws {
        let content = try #require(try await source.content(for: noteKey))
        let layer = try #require(content.layers.first)
        let store = try notesStore
        let plan = try #require(OverlaySeeder.plan(content: content, layerID: layer.id))
        let document = try OverlaySeeder.seed(plan, in: store, now: Date())
        let body = "\(layer.markdown)\n\n\(Word.edit) dopisek"
        let blocks = BlockAttribution().stored(body: body, author: "human", previous: [])
        let revision = try store.appendRevision(
            NewNoteRevision(
                docID: document.id, author: "human", state: .applied, body: body, blocksJSON: blocks.json,
                now: Date(), expectedHeadID: document.headRevisionID))
        let anchor = try #require(
            CommentAnchors.make(in: body, range: (body as NSString).range(of: Word.edit)))
        _ = try store.addThread(
            docID: document.id, author: "human", body: "\(Word.comment) uwaga", anchor: anchor,
            anchorRevisionID: revision, now: Date())
    }

    // MARK: The screen

    /// The section comes on screen, as `.task { model.run() }` does, and leaves it after `body`.
    func visit(_ body: @MainActor (NotesWorkspaceModel) async throws -> Void) async throws {
        let model = try model
        let shown = Latch()
        model.firstReadShown = { shown.open() }
        let run = Task { await model.run() }
        await shown.wait()
        await waitForObserved("every source to answer") { !model.late.isAwaited }
        try await body(model)
        model.firstReadShown = nil
        run.cancel()
        await run.value
    }

    func row(_ model: NotesWorkspaceModel, gone: Bool) async -> NoteRow? {
        await waitForObserved("the row of the note") {
            model.rows.contains { $0.id.key == noteKey && ($0.badge == .recordingRemoved) == gone }
        }
        return model.rows.first { $0.id.key == noteKey }
    }

    /// Writes into Notes and, for `copy`, deletes the entry first so that only the copy is left.
    func prepare(_ way: Way, _ model: NotesWorkspaceModel) async throws {
        _ = await row(model, gone: false)
        try await writeInNotes()
        if subject == .meeting {
            let id = try #require(await row(model, gone: false)).id
            model.open(id)
            await model.loadContent(id)
            let document = try #require(model.documents[id])
            model.showMyNotes(document)
            let pad = try #require(document.myNotes)
            let text = "\(Word.mine) moje"
            pad.edit(NoteEditorEdit(text: text, range: 0..<text.utf16.count, changeInLength: text.utf16.count))
            await pad.flush()
            document.showsMine = false
            model.closeFullWindow()
        }
        if way == .copy {
            try await source.delete(noteKey)
            _ = await row(model, gone: true)
        }
        await model.refresh()
    }

    /// Fills the places of `screen`.
    func open(_ screen: Place.Screen, _ way: Way, _ model: NotesWorkspaceModel) async throws {
        let id = try #require(await row(model, gone: way == .copy)).id
        switch screen {
        case .explorer:
            // The search field asks the sources (the notes store is not searched), so a copy is not found by it.
            if way != .copy {
                model.searchText = subject == .dictation ? Word.cleaned : Word.notes
                await model.runSearch()
            }
            model.select(row: id)
            await model.loadPreview(id)
            await loaded(model)
            model.showPalette()
            await model.requestDelete(id)
            await model.awaitRelease(id)
        case .document:
            model.open(id)
            await model.loadContent(id)
            await loaded(model)
            model.selectInspectorTab(.history)
            await model.loadHistory(for: id)
            let document = try #require(model.documents[id])
            await waitForObserved("the comments") { document.comments != .idle && document.comments != .loading }
            if case .loaded(let snapshot) = document.history, let last = snapshot.revisions.max(by: { $0.seq < $1.seq })
            {
                await model.showCompare(revisionID: last.id)
            }
        case .mine:
            model.open(id)
            await model.loadContent(id)
            await loaded(model)
            let document = try #require(model.documents[id])
            model.showMyNotes(document)
        }
    }

    /// A read the change of a source started may be the newer one, and still running.
    private func loaded(_ model: NotesWorkspaceModel) async {
        await waitForObserved("the note to be read") {
            (model.currentDocument ?? model.previewDocument)?.phase == .loaded
        }
    }

    /// What `place` holds now.
    func text(_ place: Place, _ model: NotesWorkspaceModel) throws -> [String] {
        var seen: Set<ObjectIdentifier> = []
        var result: [String] = []
        let document = model.currentDocument ?? model.previewDocument
        switch place {
        case .list:
            strings(in: model.rows, seen: &seen, into: &result)
            strings(in: model.groups, seen: &seen, into: &result)
        case .search:
            result = model.rows.compactMap { model.snippetText(of: $0) }
        case .palette:
            result = model.paletteItems.map { "\($0)" }
        case .preview, .fullWindow:
            result = (document?.layers.map(\.markdown) ?? []) + (document?.blocks.map(\.source) ?? [])
            result.append(document?.markdown ?? "")
        case .deleteSheet:
            result = [model.pendingDelete?.title ?? ""]
        case .history:
            strings(in: document?.history as Any, seen: &seen, into: &result)
        case .comments:
            strings(in: document?.comments as Any, seen: &seen, into: &result)
        case .compare:
            strings(in: document?.compare as Any, seen: &seen, into: &result)
        case .myNotes:
            result = [document?.myNotes?.text ?? "", document?.mineMarkdown ?? ""]
        case .copy:
            let pasteboard = NSPasteboard(name: pasteboardName)
            pasteboard.clearContents()
            model.copyMarkdown()
            result = [pasteboard.string(forType: .string) ?? ""]
        }
        return result
    }

    /// Every string the model holds, computed places included. Reading the observed properties first is what lets
    /// `waitForObserved` wake: reflection alone would not.
    func everything(_ model: NotesWorkspaceModel) -> [String] {
        _ = (model.rows, model.groups, model.pendingDelete, model.loadState, model.palette)
        for document in model.documents.values {
            _ = (document.phase, document.content, document.blocks, document.history, document.comments)
            _ = (document.compare, document.myNotes?.text, document.mineMarkdown)
        }
        var seen: Set<ObjectIdentifier> = []
        var result: [String] = []
        strings(in: model, seen: &seen, into: &result)
        result += model.paletteItems.map { "\($0)" }
        return result
    }

    // MARK: Deleting

    func delete(_ way: Way) async throws {
        let owner = subject.owner
        switch way {
        case .entry: try await source.delete(noteKey)
        case .copy:
            let removed = try await notes.deleteKeptNoteCopies(ofOwner: owner, ownerErased: false)
            #expect(removed)
        case .clear, .clearWithCopies:
            let copies = way == .clearWithCopies
            if subject == .dictation {
                await (try dictation.historyModel).clear(alsoDeleteKeptCopies: copies)?.value
            } else {
                await (try meetings.ui.model).clearLibrary(alsoDeleteKeptCopies: copies)?.value
            }
        case .erase, .eraseWithCopies:
            let message = await FeatureControls(host: coordinator.host) {}
                .erase(owner, alsoDeleteKeptCopies: way == .eraseWithCopies)
            #expect(message == nil)
        case .eraseNotes: try await notes.eraseNotesData()
        case .historyOff: try await dictation.historyModel.switchOff()
        case .pluginOff: await coordinator.host.setEnabled(false, for: owner)
        }
    }

    func gone(_ forbidden: Set<String>, _ model: NotesWorkspaceModel) async {
        await waitForObserved("\(forbidden) to leave Notes") {
            words(forbidden, in: everything(model)).isEmpty
        }
    }

    func expectNone(
        _ forbidden: Set<String>, _ places: [Place], _ model: NotesWorkspaceModel, _ when: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        for place in places {
            #expect(
                words(forbidden, in: try text(place, model)) == [], "\(place), \(when)", sourceLocation: sourceLocation)
        }
        #expect(
            words(forbidden, in: everything(model)) == [], "anywhere in the model, \(when)",
            sourceLocation: sourceLocation)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(10))) struct NotesErasedTextTests {
    @Test(arguments: Case.all, [false, true])
    func noPlaceShowsWhatWasDeleted(test: Case, onScreen: Bool) async throws {
        let (way, subject) = (test.way, test.subject)
        let forbidden = way.forbidden(subject)
        let places = Place.allCases.filter { $0.screen == test.screen }
        let rig = try Rig(subject: subject)
        try await rig.start()

        /// The check means something: what is about to be forbidden is on the places first.
        func expectFilled(_ model: NotesWorkspaceModel) throws {
            // The row of a copy whose entry is gone is named by its time and not found by a search: the list, the
            // search, the palette and the delete question hold none of its words from the start.
            for place in places where !(way == .copy && [.list, .search, .palette, .deleteSheet].contains(place)) {
                #expect(!words(subject.words, in: try rig.text(place, model)).isEmpty, "\(place) is empty")
            }
        }
        /// Back from the full window the note is the preview's: nothing comes back there either.
        func afterwards(_ model: NotesWorkspaceModel) async throws {
            await model.refresh()
            try rig.expectNone(forbidden, places, model, "after a refresh")
            guard model.isFullWindow else { return }
            model.closeFullWindow()
            if let id = model.explorer.selection { await model.loadPreview(id) }
            try rig.expectNone(forbidden, [.preview], model, "back in the list")
        }

        try await rig.visit { model in
            try await rig.prepare(way, model)
            try await rig.open(test.screen, way, model)
            try expectFilled(model)
            guard onScreen else { return }
            try await rig.delete(way)
            await rig.gone(forbidden, model)
            try rig.expectNone(forbidden, places, model, "on screen")
            try await afterwards(model)
        }
        if !onScreen {
            try await rig.delete(way)
            let model = try rig.model
            await rig.gone(forbidden, model)
            try rig.expectNone(forbidden, places, model, "before the section comes back")
            try await rig.visit { model in
                try rig.expectNone(forbidden, places, model, "at the return")
                try await afterwards(model)
            }
        }

        // A copy nobody asked to delete stays.
        if [.entry, .clear, .erase].contains(way) {
            #expect(try rig.notesStore.keptCopyCount(owner: subject.owner) == 1)
        }
        await rig.end()
    }

    /// The note being typed in is another one: its editor, its words and the selection stay, on screen and off it.
    @Test(arguments: [false, true])
    func deletingAnotherNoteLeavesTheEditorAlone(onScreen: Bool) async throws {
        let rig = try Rig(subject: .meeting)
        try await rig.start()
        let other = try rig.seedAnother()
        let typed = "dopisane bez zapisu"
        var edited: NoteItemID?
        var session: NoteEditingSession?

        func expectUntouched(_ model: NotesWorkspaceModel) throws {
            let id = try #require(edited)
            let document = try #require(model.documents[id])
            #expect(document.session === session)
            #expect(document.isEditing)
            #expect(document.content != nil)
            #expect(model.explorer.selection == id)
            #expect(model.currentID == id)
        }

        try await rig.visit { model in
            let id = try #require(await rig.row(model, gone: false)).id
            edited = id
            await waitForObserved("the other note") { model.rows.contains { $0.id.key == other } }
            model.open(id)
            await model.loadContent(id)
            await waitForObserved("the note to be read") { model.currentDocument?.phase == .loaded }
            model.toggleEditing()
            session = try #require(model.currentDocument?.session)
            session?.handle(
                NoteEditorEdit(text: typed, range: 0..<typed.utf16.count, changeInLength: typed.utf16.count))
            guard onScreen else { return }
            try await rig.meetings.noteSource.delete(other)
            await waitForObserved("the other row to go") { !model.rows.contains { $0.id.key == other } }
            try expectUntouched(model)
        }
        if !onScreen {
            try await rig.meetings.noteSource.delete(other)
            let model = try rig.model
            try expectUntouched(model)
            try await rig.visit { model in
                await waitForObserved("the other row to go") {
                    !model.rows.isEmpty && !model.rows.contains { $0.id.key == other }
                }
                try expectUntouched(model)
            }
        }
        _ = await session?.flush()
        let heads = try await rig.model.environment.overlayHeads(try #require(edited)) ?? []
        #expect(heads.contains { $0.markdown.contains(typed) })
        await rig.end()
    }

    /// Every stored property of the two models that keep a note's words is named here. A new one makes this test
    /// fail until it says whether it holds text; if it does, `Place` gets an entry too.
    @Test func everyStoredPropertyOfTheModelsIsAccountedFor() {
        let model = NotesWorkspaceModel(
            environment: .init(
                library: NoteLibrary(sources: { [] }, overlays: NoOverlays(), detacher: NoOverlays()),
                pasteboard: UnusedPasteboard()))
        func names(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap(\.label))
        }
        #expect(names(model) == KnownProperties.workspace)
        #expect(names(model.explorer) == KnownProperties.explorer)
        #expect(names(NoteDocumentModel(id: .live(NoteKey(pluginID: "notes", id: "a")))) == KnownProperties.document)
    }
}

nonisolated private struct UnusedPasteboard: PasteboardClient {
    @MainActor var changeCount: Int { 0 }
    @MainActor func string() -> String? { nil }
    @MainActor func setString(_ string: String) -> Int { 0 }
}

private enum KnownProperties {
    static let explorer: Set<String> = [
        "_collection", "_counts", "_selection", "_showsInbox", "settings", "lastOrder", "_$observationRegistrar",
    ]
    static let workspace: Set<String> = [
        "environment", "presentation", "preferences", "_inspectorVisible", "_inspectorTab", "_hidesContent", "_palette",
        "_inspectorFits", "_paneDrag", "_sectionWidth", "_inspectorHiddenForWidth", "_pendingDelete",
        "_previewRetryFailed", "_previewTab", "_loadState", "_rows", "_groups", "_total", "_unavailable",
        "_overlaysAvailable", "_activePlugins", "_historyOffPlugins", "shows", "rowsNumbers", "heldSelection",
        "_isEmptied", "_cursor",
        "_listEpoch", "_loadingPage", "_late", "_pageToken", "_isSaving", "_searchText",
        "_searchQuery", "_collapsed", "explorer", "_grouping", "_preferredLayers", "_holdsLoading", "_initialSearch",
        "_initialSelection", "_qaEditor", "_qaMixedAuthors", "_qaReplies",
        "_editorMode", "_animationsDisabled", "_documents",
        "firstReadShown", "_listFocusRequests", "previewReads", "documentReleases", "_openedID", "_isCreatingNote",
        "_isMakingNote", "_feedback", "_feedbackSerial", "_$observationRegistrar",
        // Flags, tasks, and which notes are being read (the document held weakly): no text.
        "isStopped", "counting", "readingContent", "lateContent", "backgroundCounting", "countsAgain", "composing",
        "wish", "shownWish", "rowBudgets", "contentTokens", "paneRereads", "countsAsked", "countsShown",
        // The section's parts beside the list. `actions` and `recording` hold words of a note and are walked like the
        // rest; no place here fills them (actions are off in this rig).
        "actions", "recording", "_voiceState",
        // What the user typed to search, and where a result leads: keys, numbers, tasks. No text of a note.
        "listedQuery", "searchLanding", "listTook", "moves", "routed", "routeTask", "discarding", "onPaletteNote",
        "paletteRequest", "isReadingPalette",
    ]
    static let document: Set<String> = [
        "id", "_phase", "readNumber", "_sourceIsLate", "_content", "_layerID", "_preferredLayerID", "_blocks",
        "_firstBlockOfSpeaker",
        "_highlightedBlock", "_scrollRequest", "_actions", "_canRenameTitle", "_canEditSpeakers",
        "answerSpeakerSuggestion", "_answeringSpeaker", "speakerColumnCache", "_actionFailed", "_serial",
        "_frozenLayers", "_parsed", "_attributions", "_proposals", "_history", "_compare", "_pendingDiscard",
        "_comments", "_commentFilter", "_selectedThreadID", "_editorText", "_resolutions", "resolveAnchor",
        "resolutionTask", "resolveDelay", "commentEpoch", "_session", "_wantsEditing", "_showsMine", "_mineMarkdown",
        "_myNotes", "_onEditingEnded", "_blockInfos", "_qaCommentQuote", "lock", "_reviseReport",
        "_$observationRegistrar", "_gaveUp", "gaveUpNumber", "_entries", "_onEntriesEnded",
        // Scroll numbers; the speaker to name; `awaitedQuote` and `speakerNaming` hold words asked for or typed.
        "openedRequest", "servedScroll", "awaitedName", "awaitedQuote", "speakerNaming",
    ]
}
