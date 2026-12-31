import Foundation
import LintelCore
import LintelKit
import Observation
import Synchronization

/// The state of the Notes section (spec step 3.2, notes explorer phase 3b): the explorer's rows and groups, the note
/// open in the full window and one `NoteDocumentModel` per note on screen. The model never writes anything; the text
/// stays with the sources.
///
/// Everything is keyed by `NoteItemID`: an explorer row, the full window and a route name the same thing, so a note
/// opened from a route and from the explorer is one document.
@MainActor @Observable
final class NotesWorkspaceModel {
    /// What the model needs from the outside, replaced by fakes in tests.
    struct Environment {
        var library: NoteLibrary
        /// Where Copy Markdown writes (the context's pasteboard).
        var pasteboard: any PasteboardClient
        /// Where Save .md asks for a place and writes.
        var saver: any NoteFileSaving = NoteSavePanel()
        /// The context's `noteSourcesChanged`: one stream per call.
        var sourceSetChanges: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
        /// The active plugins whose history is off (`PluginContext.noteHistoryOffOwners`).
        var historyOffOwners: @MainActor () -> Set<PluginID> = { [] }
        /// Yields when Notes' own sweep detached or deleted something: one stream per call.
        var sweptChanges: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
        var openSettings: @MainActor () -> Void = {}
        /// `PluginContext.openRoute`.
        var openRoute: @MainActor (WorkspaceRoute) -> Bool = { _ in false }
        /// "Open Models" of the needs-model strip (`PluginContext.openModels`).
        var openModels: @MainActor () -> Void = {}
        /// The plugins whose recordings Notes lists; with none of them active the section says recording is off.
        var recordingPluginIDs: Set<PluginID> = ["meetings", "dictation"]
        var now: @Sendable () -> Date = { Date() }
        var calendar: Calendar = .current
        var locale: Locale = .current
        var pageSize = 100
        /// `plugins.notes.*`, for the inspector's Details toggles; `nil` keeps them in memory (tests).
        var settings: PluginSettings?
        /// The Details toggles shared with Settings → Notes; `nil` makes them from `settings`.
        var preferences: NoteViewPreferences?
        /// The clock and budget of a source's `content(for:)`, like the listing's: a source that does not answer in
        /// time leaves the note "unavailable" and does not hold up the others.
        var clock: any Clock<Duration> = ContinuousClock()
        var contentBudget: Duration = SourceFanOut.defaultBudget
        /// The open documents (one writer each). `nil` until the store is wired (tests, QA without a store).
        var registry: NoteDocumentRegistry?
        /// The overlaid layers of a note, read from `notes.sqlite` when it is opened: empty when it was read and
        /// there are none, `nil` when it cannot be read.
        var overlayHeads: @Sendable (NoteItemID) async -> [OverlayLayerHead]? = { _ in nil }
        /// The plugin's `changeNumbers`: what was read under another number of its source is not shown.
        var changeNumbers: @MainActor () -> ChangeNumbers = { ChangeNumbers() }
        /// Reconciles a note's overlays with its source when it is opened.
        var reconcile: @Sendable (NoteKey) async -> Void = { _ in }
        /// Asks for one trash pass now (the sweeps themselves run for the plugin's lifetime, `NotesPlugin`).
        var requestTrashSweep: @Sendable () async -> Void = {}
        /// New notes and editing need the store (and `plugins.notes.readOnly` off); without it ⌘N and the pen are off.
        var canCreateNotes = false
        var canEditNotes = false
        /// Creates a manual note (`notes:<uuid>`) and returns its key; `nil` when it could not be written.
        var createManualNote: @Sendable () async -> NoteKey? = { nil }
        /// "Make note" on a dictation: creates a NEW manual note that starts with this text (a copy, no link back) and
        /// returns its key; `nil` when it could not be written. The text is never logged.
        var createNote: @Sendable (String) async -> NoteKey? = { _ in nil }
        /// The recording was thrown away: its My notes become a new note (`NotesStore.makeNoteOfTyped`), here and at
        /// once, so that nothing typed comes in between. `nil` when there is nothing to keep.
        var keepTyped: @MainActor (NoteKey, _ title: (Date) -> String) throws -> NoteKey? = { _, _ in nil }
        /// Writes a manual note's `title_override` (`nil` clears it); `false` when it could not be written.
        var setTitle: @Sendable (NoteKey, String?) async -> Bool = { _, _ in false }
        /// The editor's session for a layer of a loaded note (its writer and the rules of seeding); `nil` when the
        /// layer cannot be edited now.
        var makeEditingSession: @MainActor (NoteContent, String, NoteDocumentModel) -> NoteEditingSession? = {
            _, _, _ in nil
        }
        /// My notes' session for a loaded recorded note (the `mine` layer, written only by `human`); `nil` when
        /// nothing can write here (no store wired, or Notes is read-only).
        var makeMineSession: @MainActor (NoteContent) -> NoteEditingSession? = { _ in nil }
        /// `plugins.notes.readOnly` was on when the section was built: My notes says so instead of "unavailable".
        var notesReadOnly = false
        /// The history of a layer (its revisions) from `notes.sqlite`; `.none` when the layer has no overlay.
        var loadHistory: @MainActor (NoteItemID, String) async -> HistoryState = { _, _ in .none }
        /// Restore: a new `human` revision with the text and authors of the revision, through the layer's one
        /// writer. `nil` when it was written, else why nothing was.
        var restoreRevision: @MainActor (NoteItemID, String, Int64) async -> RestoreFailure? = { _, _, _ in
            .other
        }
        /// Apply and Discard of a proposal (step 6.3), through the layer's one writer; `nil` when done, else why not.
        /// Apply takes the head the user compared (compare-and-set).
        var applyProposal: @MainActor (NoteItemID, String, Int64, Int64) async -> RestoreFailure? = { _, _, _, _ in
            .other
        }
        /// Discarding the user's own kept text needs `confirmedRemoval` (the store refuses it otherwise).
        var discardProposal: @MainActor (NoteItemID, String, Int64, Bool) async -> RestoreFailure? = { _, _, _, _ in
            .other
        }
        /// Delete: the owner first, the overlays only after it succeeded (`NoteDeleter`); throws a
        /// `NoteDeleter.Failure`. Off (`canDeleteNotes` false) without the store.
        var canDeleteNotes = false
        var deleteNote: @MainActor (NoteItemID) async throws -> Void = { _ in
            throw NoteDeleter.Failure.sourceUnavailable
        }
        /// The comments of a layer from `notes.sqlite`; `.none` when the layer has no overlay (step 5.2).
        var loadComments: @MainActor (NoteItemID, String) async -> CommentsState = { _, _ in .none }
        /// A reply, a resolve or a reopen on a loaded thread; `nil` when it was written, else why not.
        var writeComment: @MainActor (CommentWrite) async -> CommentFailure? = { _ in .other }
        /// "Revise with N comments" and "Ask agent" (step 6.2): runs the revise service for a layer document and says
        /// how the run ended; `nil` without the store or the agent, and the button stays off.
        var revise: (@MainActor (ReviseCall) async -> ReviseOutcome)?
        /// Cancel in the lock strip, a deleted note: stops the note's run (the document stays as it was). Going back to
        /// the list never cancels a run: it goes on and its result is applied (phase 3b).
        var cancelRevise: @MainActor (NoteItemID) -> Void = { _ in }
        /// Whether "Ask agent" on this thread waits behind a running run.
        var isReviseQueued: @MainActor (NoteItemID, Int64) -> Bool = { _, _ in false }
        /// Renames the title of a recorded note in its owner (`NoteSourceEditing`); `false` when it was not changed.
        var renameTitle: @MainActor (NoteKey, String) async -> Bool = { _, _ in false }
        /// Yes and No on a speaker's name suggestion in the transcript (speaker names, step 1.6b): the note, the
        /// speaker's id and the suggested name the screen showed, answered by the owner (`NoteSourceEditing`).
        /// Any error (`NoteEditingError.unsupported` too) leaves the note as it was and shows the failure strip.
        var confirmSpeakerName: @MainActor (NoteKey, String, String) async throws -> Void = { _, _, _ in
            throw NoteEditingError.unsupported
        }
        var rejectSpeakerName: @MainActor (NoteKey, String, String) async throws -> Void = { _, _, _ in
            throw NoteEditingError.unsupported
        }
        /// Renaming a speaker and "This is me" in the transcript (LIN-144), answered by the owner like the
        /// suggestion. `markSelf` answers with what `undoMarkSelf` takes it back with, `nil` when it cannot be.
        var renameSpeaker: @MainActor (NoteKey, String, String) async throws -> NoteRenameMark? = { _, _, _ in
            throw NoteEditingError.unsupported
        }
        var undoRenameSpeaker: @MainActor (NoteKey, NoteRenameMark) async throws -> Void = { _, _ in
            throw NoteEditingError.unsupported
        }
        var markSelf: @MainActor (NoteKey, String) async throws -> NoteSelfMark? = { _, _ in
            throw NoteEditingError.unsupported
        }
        /// The other speaker who has a name already, asked before the name is given, and the merge of two.
        var speakerHolding: @MainActor (NoteKey, String, String) async throws -> String? = { _, _, _ in nil }
        var mergeSpeakers: @MainActor (NoteKey, String, String) async throws -> Void = { _, _, _ in
            throw NoteEditingError.unsupported
        }
        var undoMarkSelf: @MainActor (NoteKey, NoteSelfMark) async throws -> Void = { _, _ in
            throw NoteEditingError.unsupported
        }
        /// The commands of the active plugins and the shell for the command palette (`PluginContext.availableCommands`).
        var availableCommands: @MainActor () -> [CommandInfo] = { [] }
        /// The dictation shortcut as it is right now (`PluginContext.commandShortcut`), for the empty states.
        var dictationShortcut: @MainActor () -> KeyShortcut? = { nil }
        /// The recorder of the meetings plugin, when it is on: the only way "Try Again" writes the notes again.
        var liveRecorder: @MainActor () -> (any LiveRecorder)? = { nil }
        /// The recording of voice notes; `nil` while the plugin is off.
        var voiceRecorder: @MainActor () -> (any VoiceRecording)? = { nil }
        var voiceShortcut: @MainActor () -> KeyShortcut? = { nil }
        /// The active plugins' action sources (`PluginContext.actionSources`), for the preview's Actions tab.
        var actionSources: @MainActor () -> [any ActionSource] = { [] }
        /// The connected apps, for what an action card says of its app (`PluginContext.connectors`).
        var connectors: any ActionConnectors = NoConnectors()
        /// Opens the link of a finished action.
        var openURL: @MainActor (URL) -> Void = { _ in }
    }

    enum LoadState: Equatable {
        case loading
        case loaded
    }

    static let sectionID = "notes"

    let environment: Environment
    /// The Actions tab of the previewed meeting.
    let actions: ActionsModel
    /// The recording as the section follows it, and the panel it gets beside the list (LIN-145).
    let recording: RecordingPanelModel
    let presentation: NoteRowPresentation
    /// The Details toggles (author bars, source quotes, wrapped lines).
    let preferences: NoteViewPreferences
    /// The inspector on the right (Comments, History and Details).
    var inspectorVisible = true
    var inspectorTab: NoteInspectorTab = .comments
    /// "Hide content" (⌘⇧H): the explorer, the document and the inspector are blurred and titles are masked, for
    /// screen sharing. Session-only: never written to a setting, so a new launch shows everything.
    var hidesContent = false
    /// The command palette (⌘P), `nil` while closed.
    var palette: PaletteState?
    /// The newest request to open or close the palette, so a read that was overtaken opens nothing.
    @ObservationIgnored var paletteRequest = 0
    /// `toggleAllNotesPalette` waits for its first page.
    @ObservationIgnored var isReadingPalette = false
    /// Set while the palette is drawn over another section of the plugin (Start): a note chosen there has to bring
    /// the Notes section on screen.
    @ObservationIgnored var onPaletteNote: (@MainActor (NoteItemID) -> Void)?
    /// Whether the section is wide enough for the inspector next to the document (it grows with the text size).
    var inspectorFits = true
    /// A divider drag in progress: the pane and the width shown. Never stored; `endPaneDrag` stores it.
    var paneDrag: (pane: NotesPane, width: CGFloat)?
    /// The section's last measured width (unbounded until the first measure).
    var sectionWidth: CGFloat = .infinity
    /// The inspector was hidden by a narrow section, not by the user: it comes back when the room does.
    var inspectorHiddenForWidth = false
    /// The question the delete sheet shows, `nil` when none is open.
    var pendingDelete: DeleteRequest?
    /// "Try Again" in the preview did not write the notes; the preview says so until the selection changes.
    var previewRetryFailed = false
    /// What the Record button of voice notes shows; `nil` while there is no voice recording.
    var voiceState: VoiceRecordingState?
    /// The tab of a meeting's preview: Notes for every newly selected note (a choice never carries over to the next).
    private(set) var previewTab: PreviewTab = .notes
    /// Grows with every note the user or a route goes to: a search for an action's note begun before ends there.
    @ObservationIgnored private(set) var moves = 0
    /// The note the list itself took the selection from, and the user's moves by then.
    @ObservationIgnored private(set) var listTook: (key: NoteKey, moves: Int)?
    /// The keeping of a thrown-away recording's text that runs or ran last (tests wait on it).
    @ObservationIgnored var discarding: Task<Void, Never>?
    /// The note a route selected that the list does not show yet, or at all: the selection stays on it.
    @ObservationIgnored private var routed: NoteItemID?
    /// The look for the note of the last action route.
    @ObservationIgnored private(set) var routeTask: Task<Void, Never>?

    private(set) var loadState: LoadState = .loading
    private(set) var rows: [NoteRow] = []
    private(set) var groups: [NoteGroup] = []
    private(set) var total = 0
    private(set) var unavailable: [UnavailableSource] = []
    /// `false` when `notes.sqlite` could not be read: the sources stay listed, writing is off (spec "Edge Cases").
    private(set) var overlaysAvailable = true
    private(set) var activePlugins: Set<PluginID> = []
    /// Plugins that are on with their history off: they hand out no source, so they are not in `activePlugins`.
    private(set) var historyOffPlugins: Set<PluginID> = []
    /// One per `run()` that has not returned: the section is on screen while one of them has not been cancelled.
    @ObservationIgnored private var shows: [Presence] = []
    /// The change numbers the rows on screen were read under.
    @ObservationIgnored private var rowsNumbers = ChangeNumbers()
    /// The selected note whose row went because its source changed and is late: it stays selected while that lasts.
    @ObservationIgnored private var heldSelection:
        (id: NoteItemID, query: NormalizedQuery?, collection: NoteCollection)?
    /// The list was emptied because something changed off screen: for a moment it says nothing (`Screen.blank`).
    private(set) var isEmptied = false
    /// How long an emptied list says nothing before it says that it is being read.
    static let emptiedQuiet: Duration = .milliseconds(150)
    private var cursor: NoteListCursor?
    /// Counts every `refresh()`: an answer that arrives after a newer refresh began is dropped.
    private var listEpoch = 0
    /// The listing a next page is being read for, so an old one never holds up the pages of a new one.
    private var loadingPage: Int?
    /// What waits for a source that did not answer in time.
    var late = LateSources()
    /// The plugin is off: nothing reads by itself any more.
    @ObservationIgnored private var isStopped = false
    /// The sidebar's numbers being read past a list.
    @ObservationIgnored private var counting: Task<Void, Never>?
    @ObservationIgnored private var backgroundCounting: Task<Void, Never>?
    @ObservationIgnored private var countsAgain = false
    /// The counts' reads by number: the one asked for last and the one on screen.
    @ObservationIgnored private var countsAsked = 0
    @ObservationIgnored private var countsShown = 0
    /// The last list being put together.
    @ObservationIgnored private var composing: Task<Composed, Never>?
    /// The list asked for now: every action replaces it with the next number (`NoteLibrary+Reading`). What waited for
    /// an older one leaves and starts nothing.
    @ObservationIgnored private(set) var wish = 0
    /// The newest wish whose list was put together.
    @ObservationIgnored private(set) var shownWish = 0
    /// The budget of the rows of a source that changed, counted from the first change the list on screen does not
    /// answer. It is only waited for while another list is asked for (`holdStaleRows`).
    @ObservationIgnored private var rowBudgets: [PluginID: RowBudget] = [:]
    private struct RowBudget {
        var end: @Sendable () async throws -> Void
        var timer: Task<Void, Never>?
    }
    /// The panes that are read again, one read of a pane at a time (`rereadPane`).
    @ObservationIgnored private var paneRereads: [PaneReread: Task<Void, Never>] = [:]
    private struct PaneReread: Hashable {
        var id: NoteItemID
        var isHistory: Bool
    }
    /// The content reads that run, one for a note: the document it is for and who waits for it.
    @ObservationIgnored private var readingContent: [NoteItemID: ContentRead] = [:]
    private struct ContentRead {
        /// Weak: the entry says which note is being read, it holds none of its text.
        weak var document: NoteDocumentModel?
        var token: Int
        /// Who waits for the read that runs.
        var waiters: [CheckedContinuation<Void, Never>] = []
        /// Who waited for a read that was old when it came: they leave after the next one.
        var last: [CheckedContinuation<Void, Never>] = []
        var task: Task<Void, Never>?
    }
    @ObservationIgnored private var contentTokens = 0
    /// The reads late notes ask for by themselves.
    @ObservationIgnored private var lateContent: [NoteItemID: Task<Void, Never>] = [:]
    /// Changes whenever the rows or the cursor change; the explorer's "load more" sentinel is keyed on it, so it
    /// asks again while it is still on screen after a page came in.
    private(set) var pageToken = 0
    private var isSaving = false

    /// What the explorer's search field holds; `runSearch()` lists with it.
    var searchText = ""
    /// The query the rows on screen answer, `nil` while browsing.
    private(set) var searchQuery: NormalizedQuery?
    /// The query of the listing that gave `rows`: behind `searchQuery` while a new search is being read.
    @ObservationIgnored private(set) var listedQuery: NormalizedQuery?
    /// The search result the preview was last sent to (`landOnSearchHit`).
    @ObservationIgnored var searchLanding: SearchLanding?
    var collapsed: Set<NoteGroupKey> = []

    /// What the explorer has chosen: the sidebar's collection, its counts and the selected row (phase 3a). Search,
    /// the count, the empty states, paging and the command palette follow the collection.
    let explorer: ExplorerModel

    /// The collection the list shows.
    var collection: NoteCollection { explorer.collection }

    /// Today, Yesterday, the weekday, then dates (spec "Layout"); the old By Time / By Source menu is gone.
    var grouping: NoteGrouping = .day {
        didSet { if grouping != oldValue { regroup() } }
    }

    #if DEBUG
    /// QA (`plugins.notes.qaOpen`): the layer a note shows once its content has been read.
    var preferredLayers: [NoteItemID: String] = [:]
    /// QA (`plugins.notes.qaState=loading`): `run()` never reads, so the loading screen stays. A gallery state about
    /// a late source sets it too: its host reads the list, not the section.
    var holdsLoading = false
    /// QA (`plugins.notes.qaSearch`): the text typed into the search field once the first list is in.
    var initialSearch: String?
    /// QA (`plugins.notes.qaSelect`): the row selected once the first list is in, and the preview's tab.
    var initialSelection: (id: NoteItemID, tab: PreviewTab?)?
    /// `plugins.notes.qaEditor`: `on` or `readonly` shows the open note in the editor.
    var qaEditor: String?
    /// `plugins.notes.qaAttribution=mixed`.
    var qaMixedAuthors = false
    /// A thread's card opens its reply field as it appears (tests: the link cannot be pressed without a window).
    var qaReplies = false
    #endif

    /// Formatted or Raw for every editor of this window. Kept in memory for the session only: no setting, so a new
    /// window or launch starts in Formatted. Switching never touches a note (`NoteEditorMode`).
    var editorMode: NoteEditorMode = .formatted

    /// QA runs (`--qa-notes`) show no animation, so a snapshot never catches one half way (`NotesMotion`).
    var animationsDisabled = false

    private(set) var documents: [NoteItemID: NoteDocumentModel] = [:]

    /// Called when `run()` has shown its first read: what a return to the section shows (a test seam).
    @ObservationIgnored var firstReadShown: (@MainActor () -> Void)?

    init(environment: Environment) {
        self.environment = environment
        presentation = NoteRowPresentation(calendar: environment.calendar, locale: environment.locale)
        preferences = environment.preferences ?? NoteViewPreferences(settings: environment.settings)
        let list = ExplorerModel(settings: environment.settings)
        explorer = list
        recording = RecordingPanelModel(
            recorder: environment.liveRecorder, changes: environment.sourceSetChanges,
            openModels: environment.openModels, openURL: environment.openURL, now: environment.now)
        actions = ActionsModel(
            ports: ActionsModel.Ports(
                sources: environment.actionSources, connectors: environment.connectors, clock: environment.clock,
                now: environment.now, openSettings: environment.openSettings, openRoute: environment.openRoute,
                openURL: environment.openURL,
                copyText: { [pasteboard = environment.pasteboard] text in pasteboard.setString(text) },
                meetings: { [library = environment.library, presentation, now = environment.now] keys in
                    try await ActionsInboxMeetings.sentences(
                        of: keys, in: library, presentation: presentation, now: now())
                },
                sourceSetChanges: environment.sourceSetChanges, actionsGone: { list.showsInbox = false }))
        recording.isElsewhere = { [weak self] in
            guard let self else { return false }
            return isFullWindow || explorer.showsInbox
        }
        recording.keepsRecordingPanel = { [weak self] in self?.recordingPanel != nil }
        recording.onRecording = { [weak self] in self?.showRecording($0, isNew: $1) }
        recording.onEnded = { [weak self] in self?.recordingEnded($0) }
        recording.onSettled = { [weak self] in self?.recordingSettled($0) }
        recording.onDiscarded = { [weak self] key, removed in
            self?.discarding = Task { await self?.recordingDiscarded(key, recordingRemoved: removed) }
        }
    }

    // MARK: Listing

    var hasMore: Bool { cursor != nil }

    /// Lists the first page again, reading anew what the sources had already answered, and refreshes the tabs'
    /// titles and the open documents. While a search is on, it is the search's first page. The list is shown when
    /// every source has answered, or one budget after this call: a late one is read on (`NoteLibrary+Reading`) and the
    /// list is put together again when it answers. Returns then, or at once when another list was asked for.
    func refresh(retrying: Bool = true) async {
        // The user asked, or the section came back: a note that was given up is read again.
        if retrying { for document in documents.values { document.waitAgain() } }
        await show(newWish())
    }

    /// The wish for the list of `searchQuery` and `collection`: it replaces the one before at once.
    private func newWish() -> Int {
        wish += 1
        late.start(searchQuery, collection)
        return wish
    }

    private func show(_ own: Int, sourcesFirst: Bool = false) async {
        guard own == wish, !isStopped else { return }
        holdStaleRows()
        let library = environment.library
        if sourcesFirst { await library.refreshSources() }
        guard own == wish else { return }
        let shown = collection
        let asked = environment.changeNumbers()
        await library.begin(
            wish: own, matching: searchQuery, limit: environment.pageSize, collection: shown, numbers: asked)
        guard await library.ready(wish: own, collection: shown) else { return }
        // What changed while it was waited for is asked again, within the same budget. One that changed again
        // meanwhile has nothing current, so nothing it said before stays.
        var outdated: Set<PluginID> = []
        let again = environment.changeNumbers()
        if asked != again {
            guard await askAgain(own) else { return }
            let now = environment.changeNumbers()
            outdated = Set(
                await library.activePluginIDs.filter {
                    asked.of($0) != again.of($0) && again.of($0) != now.of($0)
                })
        }
        guard own == wish else { return }
        // The caller gave up waiting. The wish stands: its list is put together when it can be, without them.
        if Task.isCancelled {
            Task { await show(own) }
            return
        }
        shownWish = own
        var composed = await compose(own, without: outdated)
        // Something was deleted while the list was put together.
        if composed.raced, !composed.leftVoiceList, own == wish, await askAgain(own) {
            let second = await compose(own)
            composed.changed += second.changed
            composed.leftVoiceList = second.leftVoiceList
        }
        if composed.leftVoiceList { return await refresh(retrying: false) }
        await library.shown(wish: own)
        guard own == wish else { return }
        await countAfterRead()
        for (_, task) in composed.changed { await task.value }
        guard own == wish else { return }
        await reloadOpenDocuments(except: Set(composed.changed.map(\.0)))
        closeDeleteRequestOfAGoneNote()
    }

    private func askAgain(_ own: Int) async -> Bool {
        await environment.library.ensure(
            wish: own, matching: searchQuery, limit: environment.pageSize, collection: collection,
            numbers: environment.changeNumbers())
        return await environment.library.ready(wish: own, collection: collection)
    }

    /// Something changed: the list on screen is put together from what the sources say now, and the open notes are
    /// read again. While the first list of a wish is waited for, the sources that changed are only asked again.
    private func update() async {
        guard !isStopped else { return }
        holdStaleRows()
        if shownWish == wish || late.shows(searchQuery, collection) {
            if await compose(wish).leftVoiceList { return await refresh(retrying: false) }
        } else {
            await environment.library.ensure(
                wish: wish, matching: searchQuery, limit: environment.pageSize, collection: collection,
                numbers: environment.changeNumbers())
        }
        guard !isStopped else { return }
        readOpenNotes { _ in true }
        countAndClose()
    }

    /// A source answered, or its budget passed.
    private func recompose() async {
        guard !isStopped, shownWish == wish || late.shows(searchQuery, collection) else { return }
        if await compose(wish).leftVoiceList { return await refresh(retrying: false) }
        guard !isStopped else { return }
        // A note that waits for a source the list has heard since, or whose text is old, is read again.
        readOpenNotes { document in
            document.content != nil && document.readNumber != changeNumber(of: document.id)
                || document.isAwaited && !unavailable.contains { $0.pluginID == document.id.key.pluginID }
        }
        countAndClose()
    }

    private func readOpenNotes(where needed: (NoteDocumentModel) -> Bool) {
        for (id, document) in documents
        where needed(document) && !isGivenUp(document) && readingContent[id]?.document !== document {
            Task { await loadContent(id) }
        }
    }

    private func countAndClose() {
        if late.held.isEmpty { countInBackground() }
        closeDeleteRequestOfAGoneNote()
    }

    // MARK: What was read before a change

    /// While another list is asked for than the one on screen, nothing puts the one on screen together again: the
    /// rows of a source that changed leave one budget after the first change anyway. A later change does not move that.
    private func holdStaleRows() {
        guard !isStopped else { return }
        let numbers = environment.changeNumbers()
        for source in Set(rows.map(\.id.key.pluginID))
        where rowBudgets[source] == nil && rowsNumbers.of(source) != numbers.of(source) {
            let clock = environment.clock
            rowBudgets[source] = RowBudget(end: NoteLibrary.end(clock, environment.contentBudget))
        }
        guard !late.shows(searchQuery, collection) else { return }
        for (source, budget) in rowBudgets where budget.timer == nil {
            rowBudgets[source]?.timer = Task {
                do { try await budget.end() } catch { return }
                dropStaleRows(of: source)
            }
        }
    }

    private func dropStaleRows(of source: PluginID) {
        rowBudgets[source] = nil
        guard !isStopped, rowsNumbers.of(source) != environment.changeNumbers().of(source) else { return }
        let kept = rows.filter { $0.id.key.pluginID != source }
        guard kept.count != rows.count else { return }
        holdSelection(leaving: kept, of: searchQuery, collection)
        total -= rows.count - kept.count
        rows = kept
        pageToken += 1
        regroup()
        reconcileSelection()
    }

    /// The delete sheet holds a title: it closes when its note is in neither the list nor an open document.
    private func closeDeleteRequestOfAGoneNote() {
        if let request = pendingDelete, row(for: request.id) == nil, documents[request.id]?.phase != .loaded,
            !late.held.contains(request.id.key.pluginID)
        {
            pendingDelete = nil
        }
    }

    /// One list is put together after the other, so none of them is lost to a later one.
    private func compose(_ own: Int, without outdated: Set<PluginID> = []) async -> Composed {
        let previous = composing
        let next = Task {
            _ = await previous?.value
            return await composeNow(own, without: outdated)
        }
        composing = next
        return await next.value
    }

    /// Whether a source changed while the list was put together, the reads of the changed notes' texts, and whether
    /// the voice list was left for All notes, which is then to be asked for.
    private typealias Composed = (raced: Bool, changed: [(NoteItemID, Task<Void, Never>)], leftVoiceList: Bool)

    private func composeNow(_ own: Int, without outdated: Set<PluginID>) async -> Composed {
        guard !isStopped, own == wish else { return (false, [], false) }
        listEpoch += 1
        let epoch = listEpoch
        let began = environment.changeNumbers()
        let query = searchQuery
        let shown = collection
        // What a note whose source changed shows is read at once, not after the list.
        let changedReads = documents.filter {
            $0.value.content != nil && $0.value.readNumber != changeNumber(of: $0.key) && !isReading($0.key)
        }
        .map { id, _ in (id, Task { await loadContent(id) }) }
        var listing = await environment.library.list(
            matching: query, after: nil, limit: environment.pageSize, collection: shown, numbers: began,
            keeping: true, waits: false, wish: own)
        let plugins = Set(await environment.library.activePluginIDs)
        guard epoch == listEpoch, own == wish, query == searchQuery, shown == collection, !isStopped else {
            return (false, changedReads, false)
        }
        // The voice list without its source (the feature is off) has no sidebar row: All notes, the choice kept.
        // The caller asks for that list: lists are put together one after the other.
        if shown == .voice, !plugins.contains(NoteCollection.voicePlugin), prepareCollection(.all) {
            activePlugins = plugins
            return (false, changedReads, true)
        }
        let numbers = environment.changeNumbers()
        if began != numbers { listing.drop(Set(plugins.filter { began.of($0) != numbers.of($0) })) }
        // Rows of a source that changed since they were read are not kept for it when it does not answer, once its
        // budget has passed.
        let kept = listing.held.subtracting(outdated)
        let unchanged = unchangedRows(under: numbers, held: kept)
        let before = (rows: unchanged, total: total - (rows.count - unchanged.count))
        holdSelection(leaving: unchanged, of: query, shown)
        var readUnder = numbers
        for id in kept { readUnder.keep(id, from: rowsNumbers) }
        rowsNumbers = readUnder
        for source in Array(rowBudgets.keys) where rowsNumbers.of(source) == numbers.of(source) {
            rowBudgets.removeValue(forKey: source)?.timer?.cancel()
        }
        rows = listing.rows
        listedQuery = query
        cursor = listing.next
        total = listing.total
        unavailable = listing.unavailable
        overlaysAvailable = listing.overlaysAvailable
        (rows, total) = late.show(listing, over: before, query: query, collection: shown)
        if late.isAwaited {
            follow(after: listing.version)
            sayWhenLong()
        } else {
            late.reading?.cancel()
            late.reading = nil
            // The list gave its late sources up: a note that waits for one and reads nothing says so too.
            let silent = Set(unavailable.map(\.pluginID))
            for (id, document) in documents
            where document.isAwaited && !isReading(id) && silent.contains(id.key.pluginID) {
                document.giveUp(at: changeNumber(of: id))
                if document.myNotes == nil { document.markUnavailable() }
            }
        }
        activePlugins = plugins
        historyOffPlugins = environment.historyOffOwners()
        // Nothing to show while a source is awaited: the list is still being read.
        if !late.isAwaited || !rows.isEmpty {
            loadState = .loaded
            isEmptied = false
        }
        pageToken += 1
        regroup()
        reconcileSelection()
        landOnSearchHit()
        return (began != numbers, changedReads, false)
    }

    /// The list is put together again when a source's state changes.
    private func follow(after version: Int) {
        late.reading?.cancel()
        let library = environment.library
        late.reading = Task { [weak self] in
            await library.nextUpdate(after: version)
            // On a task of its own: the list it puts together ends this wait.
            if !Task.isCancelled { Task { await self?.recompose() } }
        }
    }

    /// The sidebar's numbers. A slow source's count is not waited for: what changes next is read at once.
    private func countAfterRead() async {
        counting?.cancel()
        counting = nil
        guard late.limit != nil else { return await refreshCounts() }
        counting = Task { if !Task.isCancelled { await refreshCounts() } }
    }

    /// The numbers beside the list: one read runs, and one follows it when something changed meanwhile.
    private func countInBackground() {
        countsAgain = true
        guard backgroundCounting == nil else { return }
        backgroundCounting = Task {
            while countsAgain, !Task.isCancelled {
                countsAgain = false
                await refreshCounts()
            }
            backgroundCounting = nil
        }
    }

    func resumeReading() async {
        await environment.library.resume()
        isStopped = false
    }

    /// Ends everything that reads by itself (the plugin is switched off).
    func stopReading() async {
        isStopped = true
        late.reading?.cancel()
        late.hush()
        counting?.cancel()
        countsAgain = false
        backgroundCounting?.cancel()
        for task in lateContent.values { task.cancel() }
        lateContent = [:]
        for budget in rowBudgets.values { budget.timer?.cancel() }
        rowBudgets = [:]
        for task in paneRereads.values { task.cancel() }
        for read in readingContent.values { read.task?.cancel() }
        await environment.library.stop()
    }

    /// A pane whose answer came after a change is read again on its own, until one is current: whoever waits for
    /// the note's text does not wait for that.
    func rereadPane(_ id: NoteItemID, isHistory: Bool, _ isOld: @escaping @MainActor () async -> Bool) {
        let key = PaneReread(id: id, isHistory: isHistory)
        guard paneRereads[key] == nil, !isStopped else { return }
        paneRereads[key] = Task {
            while !Task.isCancelled, await isOld() {}
            paneRereads[key] = nil
        }
    }

    private func sayWhenLong() {
        guard !late.isSlow, late.saying == nil else { return }
        let clock = environment.clock
        late.saying = Task {
            do { try await clock.sleep(for: LateSources.quiet) } catch { return }
            late.isSlow = true
        }
    }

    /// The sidebar's numbers: browse counts only. A search leaves them as they were (its totals are hit counts).
    func refreshCounts() async {
        guard searchQuery == nil else { return }
        countsAsked += 1
        let number = countsAsked
        let counts = await SourceFanOut.$patience.withValue(late.limit) { await environment.library.counts() }
        guard !Task.isCancelled, number > countsShown else { return }
        countsShown = number
        explorer.setCounts(counts)
    }

    /// The sidebar's numbers and rows while another section of the plugin (Start) is on screen: the same loop as
    /// `run()` without the list, so nothing of the Notes section is read or consumed. Returns when cancelled.
    func runCounts() async {
        // Subscribed before the first read, so a change made while it runs is not lost.
        let changes = environment.library.changes(sourceSetChanges: environment.sourceSetChanges())
        await readSidebar()
        for await _ in changes {
            if Task.isCancelled { return }
            await readSidebar()
        }
    }

    private func readSidebar() async {
        // Not `refreshCounts()`: a search left in the Notes section must not hold the numbers still while its list is
        // not even on screen. They are browse counts, whatever the search.
        explorer.setCounts(await environment.library.counts())
        // Which rows the sidebar draws (Voice Notes exists with its source).
        activePlugins = Set(await environment.library.activePluginIDs)
    }

    func loadMore() async {
        // Not while a source is awaited: the read that comes replaces the page.
        guard let cursor, loadingPage != listEpoch, !late.isAwaited else { return }
        // A page is not added to rows that something changed under.
        let began = rowsNumbers
        guard began == environment.changeNumbers() else {
            await refresh(retrying: false)
            return
        }
        let epoch = listEpoch
        loadingPage = epoch
        defer { if loadingPage == epoch { loadingPage = nil } }
        let query = searchQuery
        let shown = collection
        let listing = await SourceFanOut.$patience.withValue(late.pageLimit) {
            await environment.library.list(
                matching: query, after: cursor, limit: environment.pageSize, collection: shown, keeping: true,
                waits: false, wish: wish)
        }
        // A refresh (or another query or view) began meanwhile: its rows and cursor are newer than this page.
        guard epoch == listEpoch, query == searchQuery, shown == collection else { return }
        guard listing.restarted == false, began == environment.changeNumbers() else {
            await refresh(retrying: false)
            return
        }
        // A source that answered the list and not this page: moving on would leave its older notes out for good.
        let missed = Set(listing.unavailable.map(\.pluginID)).subtracting(unavailable.map(\.pluginID))
        guard missed.isEmpty else { return }
        let known = Set(rows.map(\.id))
        rows += listing.rows.filter { !known.contains($0.id) }
        // Rows kept for a source that did not answer can be older than what this page brought.
        rows.sort { NoteSortPosition($0).isBefore(NoteSortPosition($1)) }
        self.cursor = listing.next
        total = listing.total
        unavailable = listing.unavailable
        pageToken += 1
        regroup()
        reconcileSelection()
    }

    // MARK: Collections

    /// A click on a sidebar row: shows that collection's list with the same search text and remembers the choice
    /// (`plugins.notes.explorer.collection`).
    func setCollection(_ next: NoteCollection) async {
        guard prepareCollection(next, persist: true) else { return }
        moves += 1
        await refresh()
    }

    /// The switch itself, without the read; `false` when nothing changes. The rows are dropped at once, so a
    /// dictation never flashes in the Meetings list. A note open in the full window stays open.
    @discardableResult
    func prepareCollection(_ next: NoteCollection, persist: Bool = false) -> Bool {
        guard explorer.setCollection(next, persist: persist) else { return false }
        listEpoch += 1
        rows = []
        groups = []
        total = 0
        cursor = nil
        unavailable = []
        loadState = .loading
        pageToken += 1
        return true
    }

    /// Opening a note (a route, ⌘O of the dictation history) that the shown collection does not list moves the list
    /// to All notes at once (the setting is not rewritten: it was not a choice of the user) and reads it in the
    /// background; the note is selected once it is listed.
    private func showCollection(of id: NoteItemID) {
        explorer.select(id)
        guard !collection.contains(id) else { return }
        guard prepareCollection(.all) else { return }
        let own = newWish()
        Task { await show(own) }
    }

    /// "Search All Notes": the search stays, the list widens to All notes (not stored).
    func searchAllNotes() async {
        guard prepareCollection(.all) else { return }
        await refresh()
    }

    // MARK: Selection and preview

    /// The rows in the order the list draws them (groups first, or the flat search answer).
    var visibleRows: [NoteRow] {
        isSearching ? rows : groups.filter { !collapsed.contains($0.key) }.flatMap(\.rows)
    }

    private func reconcileSelection() {
        // Nothing listed while its source is awaited says nothing about the selected note.
        if late.isAwaited && rows.isEmpty,
            unavailable.contains(where: { $0.pluginID == explorer.selection?.key.pluginID })
        {
            return
        }
        // The note in the full window stays selected while it is open, even when the list no longer shows it (a
        // search, another collection): the list gets it back when the user goes back.
        guard openedID == nil else { return }
        if let routed, explorer.selection == routed {
            guard visibleRows.contains(where: { $0.id == routed }) else { return }
            self.routed = nil
        }
        // A late source has not said that the selected note is gone: its preview waits with the list. Words typed
        // about it and not sent yet make it wait also once the source is given up.
        if let held = heldSelection, held.id == explorer.selection, held.query == searchQuery,
            held.collection == collection, late.isAwaited || hasUnfinishedEntry(held.id),
            !rows.contains(where: { $0.id == held.id }),
            unavailable.contains(where: { $0.pluginID == held.id.key.pluginID })
        {
            return
        }
        heldSelection = nil
        let previous = explorer.selection
        let next = explorer.reconcile(order: visibleRows.map(\.id))
        guard next != previous else { return }
        // A search or another collection is the user's own move away, not the list's.
        if let previous, !isSearching { listTook = (previous.key, moves) }
        previewTab = .notes
        previewRetryFailed = false
        // The row that was selected left the list: its preview goes. The view that shows the new selection reads it
        // (`loadPreview`).
        if let previous { dropPreview(previous) }
    }

    private func hasUnfinishedEntry(_ id: NoteItemID) -> Bool {
        documents[id]?.entries.isEmpty == false
    }

    /// Grows on every click on a row; the list takes the keyboard focus when it changes, so ↑ / ↓ and Return work
    /// right after a click instead of going to the search field (QA of #348, M-B).
    private(set) var listFocusRequests = 0

    /// A click on a row: selects it and asks the list for the keyboard focus.
    func click(row id: NoteItemID) {
        select(row: id)
        listFocusRequests += 1
    }

    /// A click or an arrow key: the preview shows this note. It does not open the full window.
    func select(row id: NoteItemID, landsOnSearchHit: Bool = true) {
        explorer.showsInbox = false
        recording.dismissStandalone()
        let previous = explorer.selection
        guard previous != id else { return }
        moves += 1
        // "Nothing heard" is about the note it stands over.
        if feedback?.isAboutDiscarded == true { show(nil) }
        routed = nil
        previewRetryFailed = false
        previewTab = .notes
        explorer.select(id)
        if let previous { dropPreview(previous) }
        if landsOnSearchHit { landOnSearchHit() }
    }

    /// A click on the preview's Notes, My notes or Transcript tab. A tab whose layer the note does not have stays
    /// on and says what is missing (`PreviewNotice`).
    func selectPreviewTab(_ tab: PreviewTab) {
        let leavesMine = previewTab == .mine && tab != .mine
        previewTab = tab
        // A tab chosen while the note is still being read is where the user wants to be.
        searchLanding?.isWaiting = false
        guard let document = previewDocument else { return }
        if leavesMine { flushMyNotes(document) }
        if tab == .mine { prepareMyNotes(document) }
        // In the full window the layer of a note that is read is the user's choice from then on, as after `open`:
        // no reload switches back to this one.
        let isShown = openedID == document.id && document.phase == .loaded
        document.preferredLayerID = isShown ? nil : tab.layerID ?? document.preferredLayerID
        if let layer = tab.layerID { document.selectLayer(layer) }
    }

    /// What the Notes tab of the selected meeting says instead of the notes; `nil` when the notes (or another tab)
    /// are shown, and always `nil` for a dictation or a note you wrote.
    func previewNotice(_ document: NoteDocumentModel) -> PreviewNotice? {
        guard Self.isMeeting(document) else { return nil }
        var state = document.state
        // Note writing was off: a read made while the meeting was processed must not say the notes are written.
        if state == .processing, case .live(let key) = document.id, key == recording.withoutNotes { state = nil }
        return PreviewNotice.make(
            tab: previewTab, state: state, hasNotes: document.layers.contains { $0.id == "notes" },
            canRetry: canRetryNotes(document.id))
    }

    /// A meeting has the three preview tabs; a dictation and a note you wrote have none.
    static func isMeeting(_ document: NoteDocumentModel) -> Bool {
        if let summary = document.summary {
            return NoteCollection.meetings.contains(key: summary.id, kind: summary.kind)
        }
        return NoteCollection.meetings.contains(document.id)
    }

    /// ↑ / ↓ in the list.
    func moveSelection(by step: Int) {
        let order = visibleRows.map(\.id)
        guard let next = explorer.neighbour(of: explorer.selection, in: order, step: step) else { return }
        select(row: next)
    }

    /// The model of the note the preview shows; `nil` while nothing is selected.
    var previewDocument: NoteDocumentModel? { explorer.selection.flatMap { documents[$0] } }

    /// Reads the selected note once for the preview (its document is the one the full window uses). The preview view calls
    /// it for the selection it shows, so no read runs in the background of a model nobody looks at.
    ///
    /// One read per note at a time: a second caller (the gallery host, a second `.task`) waits for the running one,
    /// so whoever awaits this sees the note loaded.
    func loadPreview(_ id: NoteItemID) async {
        guard explorer.selection == id else { return }
        preparePreview(id)
        if let running = previewReads[id] {
            await running.value
            return
        }
        guard documents[id]?.phase == .loading else { return }
        let read = Task { await self.loadContent(id) }
        previewReads[id] = read
        await read.value
        previewReads[id] = nil
    }

    /// The preview's document of a note, made and not read yet when there is none.
    @discardableResult
    private func preparePreview(_ id: NoteItemID) -> NoteDocumentModel {
        if let document = documents[id] { return document }
        let document = makeDocument(id)
        document.preferredLayerID = previewTab.layerID ?? "notes"
        documents[id] = document
        return document
    }

    @ObservationIgnored private var previewReads: [NoteItemID: Task<Void, Never>] = [:]
    /// Notes that left the screen whose writers are still being written and let go (`releaseDocuments`).
    @ObservationIgnored var documentReleases: [NoteItemID: (token: UUID, task: Task<Void, Never>)] = [:]

    /// Forgets a preview nobody sees. The note open in the full window keeps its document, and so does a note whose
    /// agent run is going on: the run is never cancelled by a click elsewhere, and its document is dropped once the
    /// run has ended (`runRevise`).
    func dropPreview(_ id: NoteItemID) {
        guard id != openedID, id != explorer.selection, let document = documents[id] else { return }
        guard !document.lock.isActive else { return }
        if document.isEditing { document.leaveEditing() }
        releaseDocuments(document)
        documents[id] = nil
        contentReadEnded(id)
    }

    // MARK: Search

    /// Lists with the text in the search field: every source's `list(matching:)` and the full-text hits of
    /// `notes.sqlite` (manual notes, kept copies, corrected text) merged newest first, paged like the browse list.
    /// An empty (or blank) field goes back to the browse list.
    func runSearch() async {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = trimmed.isEmpty ? nil : TextNormalizer.query(trimmed)
        let next = (query?.isEmpty == false) ? query : nil
        if next == searchQuery { return }
        searchQuery = next
        await refresh(retrying: false)
    }

    /// The field's clear button and Escape.
    func clearSearch() async {
        searchText = ""
        await runSearch()
    }

    var isSearching: Bool { searchQuery != nil }

    /// While a search is on: the first matched layer's snippet (plain text; the view marks the query's words).
    func snippetText(of row: NoteRow) -> String? {
        // Hide content: a snippet is the note's own text, so it is not drawn at all (blur alone is not enough).
        guard searchQuery != nil, !hidesContent else { return nil }
        let text = row.summary.matches.first?.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// The section's lifetime: reads the list, then again whenever a source (or the set of sources) changes.
    /// Returns when cancelled.
    func run() async {
        #if DEBUG
        if holdsLoading { return }
        #endif
        let presence = Presence()
        shows.append(presence)
        defer { shows.removeAll { $0 === presence } }
        await withTaskCancellationHandler {
            await follow()
        } onCancel: {
            presence.leave()
            // What a change left behind is dropped as the section is left, not when a slow read ends.
            Task { @MainActor [weak self] in self?.leftScreen() }
        }
    }

    private func follow() async {
        let quiet = isEmptied ? Task { await endQuiet() } : nil
        defer { quiet?.cancel() }
        let sweeps = Task { await environment.requestTrashSweep() }
        defer { sweeps.cancel() }
        // Subscribed before the first read, so a sweep that ends during it is not missed.
        let swept = environment.sweptChanges()
        let afterSweeps = Task {
            for await _ in swept {
                if Task.isCancelled { return }
                await readAllAnew()
            }
        }
        defer { afterSweeps.cancel() }
        // Subscribed before the first read, so a change made during it is not missed.
        let changes = environment.library.changes(sourceSetChanges: environment.sourceSetChanges())
        // A source that came or went while the section was off screen: the first read asks today's sources.
        await environment.library.refreshSources()
        await refresh()
        firstReadShown?()
        #if DEBUG
        if let text = initialSearch {
            initialSearch = nil
            searchText = text
            await runSearch()
        }
        if let (id, tab) = initialSelection {
            initialSelection = nil
            select(row: id)
            if let tab { selectPreviewTab(tab) }
        }
        #endif
        for await _ in changes {
            if Task.isCancelled { return }
            let said = await environment.library.takeSignalled()
            // Where nothing counts the changes, the signal alone says that what was read of a source is old.
            if environment.changeNumbers() == ChangeNumbers() {
                for id in said.sources { await environment.library.invalidate(id) }
            }
            if said.set { await readAllAnew() } else { await update() }
        }
    }

    /// Nothing says which source a change of the set, or a sweep, touched: each one that answered is asked again.
    private func readAllAnew() async {
        await environment.library.forgetAnswers()
        await update()
    }

    private func endQuiet() async {
        do { try await environment.clock.sleep(for: Self.emptiedQuiet) } catch { return }
        isEmptied = false
    }

    // MARK: Changes

    /// What `id`'s text has to have been read under to be shown.
    func changeNumber(of id: NoteItemID) -> Int { environment.changeNumbers().of(id.key.pluginID) }

    /// The rows that may stay: of a source that has not changed since they were read, or that is `held`.
    private func unchangedRows(under numbers: ChangeNumbers, held: Set<PluginID> = []) -> [NoteRow] {
        rows.filter {
            let source = $0.id.key.pluginID
            return held.contains(source) || rowsNumbers.of(source) == numbers.of(source)
        }
    }

    /// The selected row is about to go because its source changed: the selection is remembered for a late source.
    private func holdSelection(leaving kept: [NoteRow], of query: NormalizedQuery?, _ collection: NoteCollection) {
        guard let selected = explorer.selection, rows.contains(where: { $0.id == selected }),
            !kept.contains(where: { $0.id == selected })
        else { return }
        heldSelection = (selected, query, collection)
    }

    /// Something was deleted, or a source came or went. On screen `run()` reads again by itself; off screen what was
    /// read earlier is dropped at once and read again, so that coming back draws none of it.
    func somethingChanged() {
        forgetStaleAnswers()
        readPaletteAgain()
        if dropStale() {
            Task { await readDropped() }
        } else if isOnScreen {
            // The budget of what is on screen counts from here, not from when the list gets to it.
            holdStaleRows()
            Task { await update() }
        }
    }

    /// `somethingChanged()` that returns when the list was read again.
    func sourceSetChanged() async {
        forgetStaleAnswers()
        guard dropStale() else { return }
        await readDropped()
    }

    /// What the library still holds from before a change is text that may be deleted: it goes with the change.
    private func forgetStaleAnswers() {
        let numbers = environment.changeNumbers()
        Task { await environment.library.forgetStale(numbers) }
    }

    private var isOnScreen: Bool { shows.contains { !$0.hasLeft } }

    /// The section was left: what a change made while it was on screen has not replaced yet goes now.
    private func leftScreen() {
        guard
            rowsNumbers != environment.changeNumbers()
                || documents.values.contains(where: { $0.content != nil && $0.readNumber != changeNumber(of: $0.id) })
        else { return }
        somethingChanged()
    }

    private func readDropped() async {
        // A list never read stays unread.
        guard isEmptied || loadState == .loaded else { return }
        await show(newWish(), sourcesFirst: true)
    }

    /// Takes off the list, and out of the open notes, what was read from a source before it changed; `false` while the
    /// section is on screen. A note with the user's words still in it stays: the next read decides about it.
    private func dropStale() -> Bool {
        guard !isOnScreen else { return false }
        let numbers = environment.changeNumbers()
        let unchanged = unchangedRows(under: numbers)
        // A list with no row left says nothing for a moment; one never read has nothing to drop.
        if unchanged.isEmpty, !rows.isEmpty { isEmptied = true }
        holdSelection(leaving: unchanged, of: searchQuery, collection)
        listEpoch += 1
        late.reading?.cancel()
        late.hush()
        total -= rows.count - unchanged.count
        rows = unchanged
        cursor = nil
        if isEmptied {
            total = 0
            unavailable = []
            loadState = .loading
        }
        regroup()
        pageToken += 1
        if let request = pendingDelete,
            rowsNumbers.of(request.id.key.pluginID) != numbers.of(request.id.key.pluginID)
        {
            pendingDelete = nil
        }
        for (id, document) in documents
        where document.readNumber != changeNumber(of: id) && !document.holdsTyping {
            previewReads[id] = nil
            documents[id] = renewed(document)
        }
        return true
    }

    /// The document of the same note with nothing read in it. It keeps where the user was: the layer, My notes and
    /// an editor that nothing was typed into.
    private func renewed(_ old: NoteDocumentModel) -> NoteDocumentModel {
        let fresh = makeDocument(old.id)
        fresh.preferredLayerID = old.preferredLayerID
        // A note that was shown waits for a late source as it would on screen.
        if old.content != nil || old.isAwaited { fresh.awaitSource() }
        fresh.restoreLayer(old.layerID)
        fresh.showsMine = old.showsMine
        fresh.wantsEditing = old.wantsEditing || old.isEditing
        fresh.commentFilter = old.commentFilter
        fresh.setReviseReport(old.reviseReport)
        old.leaveEditing(notifying: false)
        releaseDocuments(old)
        return fresh
    }

    /// Lets go of everything read of a note that is gone or may not be shown. What is typed is written first.
    private func letGo(_ document: NoteDocumentModel, keepingPad: Bool = false) {
        document.leaveEditing()
        releaseDocuments(document, keepingPad: keepingPad)
        if pendingDelete?.id == document.id { pendingDelete = nil }
    }

    /// Drops the text of a note whose source is late, keeping where the user was.
    private func wait(for document: NoteDocumentModel) {
        guard !document.isAwaited else { return }
        let layer = document.layerID
        document.wantsEditing = document.wantsEditing || document.isEditing
        letGo(document, keepingPad: true)
        document.awaitSource()
        document.restoreLayer(layer)
    }

    private func regroup() {
        // A search answer is one flat list, best newest first, so the groups would only get in the way.
        guard searchQuery == nil else {
            groups = []
            return
        }
        groups = NoteGroupingRules.group(
            rows, by: grouping, now: environment.now(), calendar: environment.calendar)
    }

    func row(for id: NoteItemID) -> NoteRow? { rows.first { $0.id == id } }

    /// The explorer shows the date next to the time outside today and yesterday.
    func showsDate(_ row: NoteRow) -> Bool {
        switch NoteGroupingRules.timeKey(row.startedAt, now: environment.now(), calendar: environment.calendar) {
        case .today, .yesterday: false
        default: true
        }
    }

    func title(of row: NoteRow) -> String { presentation.title(row.summary) }

    /// The row's title as the explorer draws it: masked while Hide content is on.
    func shownTitle(of row: NoteRow) -> String { shown(title(of: row)) }

    func title(of group: NoteGroup) -> String {
        switch group.key {
        case .today: String(localized: "Today", comment: "Explorer: group of today's notes")
        case .yesterday: String(localized: "Yesterday", comment: "Explorer: group of yesterday's notes")
        case .previousSevenDays:
            String(localized: "Previous 7 Days", comment: "Explorer: group of the last week's notes")
        case .previousThirtyDays:
            String(localized: "Previous 30 Days", comment: "Explorer: group of the last month's notes")
        case .earlier: String(localized: "Earlier", comment: "Explorer: group of older notes")
        case .day: ExplorerRowText(presentation: presentation).title(of: group.key, now: environment.now())
        case .source(let id):
            switch id.rawValue {
            case "meetings": String(localized: "Meetings", comment: "Explorer: group of meeting notes")
            case "dictation": String(localized: "Dictation", comment: "Explorer: group of dictations")
            case "notes": String(localized: "Notes", comment: "Explorer: group of manual notes")
            default: id.rawValue
            }
        }
    }

    // MARK: Full window

    /// The note shown in the full window (Open, a double click, Return, a route, the palette), `nil` while the
    /// explorer's list and preview are shown. One note at a time: the tab bar of the workspace is gone (notes explorer
    /// spec, phase 3b). The note stays selected in the list, so going back shows it there.
    private(set) var openedID: NoteItemID?

    /// The shell hides its sidebar and the section hides its list while a note fills the window.
    var isFullWindow: Bool { openedID != nil }

    var currentID: NoteItemID? { openedID }
    var currentDocument: NoteDocumentModel? { openedID.flatMap { documents[$0] } }

    /// Opens a note in the full window: it is selected in the list (the list moves to All notes when the shown
    /// collection does not have it) and its document is the one the preview used. The text is read by
    /// `loadContent`. A note that was open before is left the way "‹ All notes" leaves it: its typing is written
    /// and an agent run on it goes on.
    func open(_ id: NoteItemID) {
        // The meeting being recorded has no full window: its panel stands beside the list.
        if case .live(let key) = id, recording.panelKey == key { return showInPreview(key) }
        moves += 1
        routed = nil
        explorer.showsInbox = false
        if let previous = openedID, previous != id {
            leave(previous)
            openedID = nil
        }
        let previousSelection = explorer.selection
        if previousSelection != id {
            // A note opened from a route, the palette or "Make note" starts on its Notes, like a new selection.
            previewTab = .notes
            previewRetryFailed = false
        }
        showCollection(of: id)
        if let previousSelection, previousSelection != id { dropPreview(previousSelection) }
        let document = documents[id] ?? makeDocument(id)
        documents[id] = document
        // The full window shows what the preview's tab showed (My notes included); after that the layer is the
        // user's choice, so a reload never switches it back.
        document.showsMine = previewTab == .mine
        if document.showsMine { prepareMyNotes(document) }
        if let layer = previewTab.layerID, document.phase == .loaded { document.selectLayer(layer) }
        document.preferredLayerID = nil
        openedID = id
    }

    /// A document model whose editor, when it ends, writes what is typed and reads the note again.
    private func makeDocument(_ id: NoteItemID) -> NoteDocumentModel {
        let document = NoteDocumentModel(id: id)
        document.onEditingEnded = { [weak self] session in
            Task { @MainActor in await self?.finishEditing(id, session) }
        }
        // What changed while an entry held the note is read now.
        document.onEntriesEnded = { [weak self, weak document] in
            guard let self, let document, documents[id] === document else { return }
            // A selection the entry held is settled now.
            if heldSelection?.id == id { reconcileSelection() }
            guard documents[id] === document, document.readNumber != changeNumber(of: id) else { return }
            Task { await self.loadContent(id) }
        }
        return document
    }

    /// "‹ All notes" (⌘[, Esc) and ⌘W: back to the list with the note still selected and its preview on the tab it
    /// showed. What is typed is written first; an agent run on the note is NOT cancelled (it goes on, the lock strip
    /// shows again when the note is opened, and its result is applied).
    func closeFullWindow() {
        guard let id = openedID else { return }
        leave(id)
        openedID = nil
        listFocusRequests += 1
    }

    /// Leaves the full window of `id`: the editor ends (which writes), a comparison closes, and the preview's tab
    /// follows what was shown.
    private func leave(_ id: NoteItemID) {
        guard let document = documents[id] else { return }
        if document.isEditing { document.leaveEditing() }
        if document.compare != nil { document.setCompare(nil) }
        flushMyNotes(document)
        guard explorer.selection == id else { return }
        previewTab =
            document.showsMine
            ? .mine : (document.layerID == NoteDocumentModel.transcriptLayerID ? .transcript : .notes)
        document.preferredLayerID = previewTab.layerID ?? document.layerID
    }

    /// A detach re-keyed an open note: its document moves from `.live(key)` to `.detached(key, startedAtMs:)` and
    /// is labelled "Recording removed". A new live note with the same key (a recreated store's row 1) is a
    /// different identity.
    @discardableResult
    func rekeyDetached(key: NoteKey, startedAtMs: Int64) -> Bool {
        let old = NoteItemID.live(key)
        let new = NoteItemID.detached(key, startedAtMs: startedAtMs)
        guard openedID == old || explorer.selection == old, documents[new] == nil else { return false }
        documents[new] = documents.removeValue(forKey: old).map { _ in makeDocument(new) }
        contentReadEnded(old)
        if openedID == old { openedID = new }
        if explorer.selection == old { explorer.select(new) }
        Task { await loadContent(new) }
        return true
    }

    /// ⌘W (`WorkspaceSection.handleClose`): leaves the full window and keeps the window open (`true`); in the list
    /// it does nothing, so the window closes.
    @discardableResult
    func handleClose() -> Bool {
        guard isFullWindow else { return false }
        closeFullWindow()
        return true
    }

    /// Esc in the full window (owner decision on M1 of the QA of #360): back to the list ("‹ All notes") unless the
    /// focus is in text (the My notes pad, a layer editor, a field), where Esc stays with the text, so typing never
    /// leaves the note; also unless the palette or a comparison is open, which Esc closes first. Returns `true`
    /// when it went back, and the key is then consumed. ⌘[ and ⌘W do not ask: they always go back.
    @discardableResult
    func handleEscape(textHasFocus: Bool) -> Bool {
        // The merge question of a speaker's name is answered first: Escape is its Cancel.
        if !textHasFocus, !hidesContent, palette == nil, let document = shownTranscript, document.mergeOffer != nil {
            document.cancelMerge()
            return true
        }
        guard isFullWindow, !textHasFocus, palette == nil else { return false }
        if let document = currentDocument, document.compare != nil { return false }
        closeFullWindow()
        return true
    }

    /// `WorkspaceSection.handleRoute`: an `openNote` route selects the note and opens it in the full window, a
    /// `showActions` route shows an action on its meeting's Actions tab. Any other route, or an id that is not a key,
    /// is not handled.
    func handle(_ route: WorkspaceRoute) -> Bool {
        if route.kind == WorkspaceRoute.Kind.showActions { return showAction(route.id) }
        if route.kind == WorkspaceRoute.Kind.showLiveRecording {
            // The recording panel stands beside the list: a note across the window and the inbox give it the place.
            closeFullWindow()
            explorer.showsInbox = false
            return true
        }
        guard let id = NoteRoute.itemID(for: route) else { return false }
        // A route (Start, a meeting's ⌘O) opens the note on its Notes, also the one that was already chosen.
        actions.selectTab(false)
        if explorer.selection == id {
            previewTab = .notes
            if let document = documents[id] { flushMyNotes(document) }
        }
        open(id)
        return true
    }

    // MARK: An action's route

    /// A key opens its card on the meeting's Actions tab; no key opens the inbox, and so does a card that is not
    /// there, without an error. The inbox is offered only while a source looks for actions. Answers at once; the
    /// note of a key is looked for afterwards.
    private func showAction(_ raw: String) -> Bool {
        let sources = environment.actionSources()
        let offersInbox = sources.contains(where: \.looksForActions)
        guard let key = ActionKey(rawValue: raw), let source = sources.first(where: { $0.pluginID == key.pluginID })
        else {
            if offersInbox { showInbox() }
            return offersInbox
        }
        moves += 1
        let move = moves
        routeTask = Task {
            let note = await Self.note(of: key, in: source)
            guard move == moves else { return }
            if let note {
                show(key, of: note)
            } else if offersInbox {
                showInbox()
            }
        }
        return true
    }

    /// A key does not name its note: the source's list of all actions does.
    private static func note(of key: ActionKey, in source: any ActionSource) async -> NoteKey? {
        var after: ActionKey?
        while let page = try? await source.inbox(after: after, limit: 100), let last = page.last?.key, last != after {
            if let item = page.first(where: { $0.key == key }) { return item.noteKey }
            after = last
        }
        return nil
    }

    /// The preview of the note, with its Actions tab and the card beside the list.
    private func show(_ key: ActionKey, of note: NoteKey) {
        showInPreview(note)
        actions.open(key, of: note)
    }

    /// The list with this note selected and its preview beside it, whatever was on screen.
    func showInPreview(_ note: NoteKey) {
        let id = NoteItemID.live(note)
        if isFullWindow { closeFullWindow() }
        if !searchText.isEmpty || isSearching { Task { await clearSearch() } }
        searchLanding = nil
        // A card or a route is not a search result.
        select(row: id, landsOnSearchHit: false)
        routed = id
        showCollection(of: id)
    }

    // MARK: The recording

    /// A recording seen for the first time: its row is chosen, so its panel stands beside the list. Nothing is taken
    /// from somebody who is typing; the row "Now" is there to click. A recording already known only brings back the
    /// list when its meeting was opened before the recorder said it records.
    private func showRecording(_ key: NoteKey, isNew: Bool) {
        let id = NoteItemID.live(key)
        let wasOpened = openedID == id
        if wasOpened { closeFullWindow() }
        guard openedID == nil, wasOpened || (isNew && !recording.isTyping()) else { return }
        let previous = explorer.selection
        if previous != id {
            moves += 1
            previewRetryFailed = false
            previewTab = .notes
            if feedback?.isAboutDiscarded == true { show(nil) }
        }
        routed = id
        showCollection(of: id)
        if let previous, previous != id { dropPreview(previous) }
    }

    /// The end of a recording is a save point of what was typed in the panel's My notes.
    private func recordingEnded(_ key: NoteKey) {
        if let document = documents[.live(key)] { flushMyNotes(document) }
    }

    /// The panel gives way to today's preview, on its Notes. Whoever is typing keeps the field under the cursor: the
    /// preview then opens on My notes.
    private func recordingSettled(_ key: NoteKey) {
        let id = NoteItemID.live(key)
        guard explorer.selection == id, openedID == nil, documents[id]?.myNotes != nil, recording.isTyping() else {
            return
        }
        actions.selectTab(false)
        selectPreviewTab(.mine)
    }

    // MARK: The Actions inbox

    /// The sidebar's Actions row without its click; `nil` while no source looks for actions. No number while content
    /// is hidden, as on every row.
    var actionsSidebarRow: NotesSidebarActions? {
        actions.sidebarWaiting.map {
            NotesSidebarActions(waiting: hidesContent ? nil : $0, isSelected: explorer.showsInbox)
        }
    }

    /// The sidebar's Actions row.
    func showInbox() {
        moves += 1
        if isFullWindow { closeFullWindow() }
        explorer.showsInbox = true
    }

    /// A click on the meeting over an action: the meeting opens on its notes, as every meeting does.
    func showMeeting(_ note: NoteKey) {
        showInPreview(note)
        actions.selectTab(false)
        previewTab = .notes
    }

    /// "Show in Transcript" of a card in the inbox.
    func showTranscript(of note: NoteKey, at quote: ActionQuote? = nil) {
        showInPreview(note)
        actions.selectTab(false)
        showPreviewTranscript(at: quote)
    }

    /// The Transcript tab of the previewed meeting, at the words a card quotes. The note may not be read yet: its
    /// document keeps the place until it is. In the full window it is that window's own Transcript.
    func showPreviewTranscript(at quote: ActionQuote?) {
        leaveFullWindowActions()
        if let document = currentDocument {
            showLayer(NoteDocumentModel.transcriptLayerID, of: document)
        }
        selectPreviewTab(.transcript)
        guard let quote, let id = currentID ?? explorer.selection else { return }
        preparePreview(id).showQuote(quote)
    }

    /// "Speaker 3 · who is this?" of a card on the previewed meeting: its Transcript with that name as a field.
    func showPreviewSpeaker(_ speakerID: String) {
        showPreviewTranscript(at: nil)
        guard let id = currentID ?? explorer.selection else { return }
        preparePreview(id).askName(of: speakerID)
    }

    /// The same from a card in the inbox.
    func showSpeaker(_ speakerID: String, of note: NoteKey) {
        showInPreview(note)
        actions.selectTab(false)
        showPreviewSpeaker(speakerID)
    }

    // MARK: Documents

    /// Reads a note's content from its source. A source that is off or slow leaves the note "unavailable"; only
    /// an answer of "no such note" makes it gone.
    /// - Parameter attempt: which of the reads a late note asks for by itself this one is; 0 for any other.
    func loadContent(_ id: NoteItemID, attempt: Int = 0) async {
        guard let document = documents[id] else { return }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            // This read replaces one that runs, and who waited for that one waits for this one. A change of the
            // source never gets here while a read runs (`isReading`), so changes do not add reads.
            let before = readingContent[id]
            before?.task?.cancel()
            contentTokens += 1
            let token = contentTokens
            var read = ContentRead(document: document, token: token)
            read.waiters = (before.map { $0.waiters + $0.last } ?? []) + [waiter]
            readingContent[id] = read
            readingContent[id]?.task = Task { await readUntilCurrent(id, token: token, attempt: attempt) }
        }
    }

    /// Reads until what came was not old when it came. Each round waits for the source.
    private func readUntilCurrent(_ id: NoteItemID, token: Int, attempt: Int) async {
        var attempt = attempt
        while readingContent[id]?.token == token {
            let isOld = await readContent(id, token: token, attempt: attempt)
            attempt = 0
            guard var read = readingContent[id], read.token == token else { return }
            // Nobody waits for more than one read after the one they asked for, however often the source changes.
            let done = read.last + (isOld ? [] : read.waiters)
            read.last = isOld ? read.waiters : []
            read.waiters = []
            readingContent[id] = read
            for waiter in done { waiter.resume() }
            if !isOld || documents[id] !== read.document { break }
        }
        if readingContent[id]?.token == token { contentReadEnded(id) }
    }

    /// Lets go of a text that was read before its source last changed, before it is read again.
    private func withdrawStale(_ document: NoteDocumentModel) {
        if document.content != nil, !document.holdsEditor { wait(for: document) }
    }

    /// One read; `true` when its answer is already old.
    private func readContent(_ id: NoteItemID, token: Int, attempt: Int) async -> Bool {
        guard let document = documents[id] else { return false }
        let began = changeNumber(of: id)
        let isDetached = if case .detached = id { true } else { false }
        // A detached note shows only its overlaid layers; the source is never asked (it would answer with the text
        // of another recording, or of none). A manual note has no source: its text is the head of its own document.
        if isDetached || document.isManual {
            let heads = await environment.overlayHeads(id)
            guard isCurrent(token, id, document) else { return false }
            guard began == changeNumber(of: id) else { return true }
            guard let heads else {
                document.markUnavailable()
                return false
            }
            let content = NoteOverlayContent.compose(
                item: id, source: nil, heads: heads, summary: row(for: id)?.summary)
            show(content, heads: heads, of: document, began: began)
            guard content != nil else { return false }
            document.setActions([])
            if isDetached {
                prepareMyNotesIfShown(document)
            } else if document.wantsEditing {
                beginEditing(id)
            }
            finishSearchLanding()
            await refreshPanes(id)
            return changedUnderPanes(token, id, document, began)
        }
        guard let source = await environment.library.source(for: id.key) else {
            if isCurrent(token, id, document) {
                letGo(document)
                document.withdraw()
            }
            return false
        }
        let key = id.key
        await environment.reconcile(key)
        guard isCurrent(token, id, document) else { return false }
        // A note that waits for a late source is read with the list's limits, never less than its last read had.
        let patience = max(late.limit ?? .zero, LateSources.limits[max(attempt, 1) - 1])
        // A note that an entry holds keeps its text: its read waits as long as the last one, for the source's word.
        let held = document.entries.isEmpty ? nil : LateSources.limits.last
        let outcome = await SourceFanOut.$patience.withValue(document.isAwaited ? patience : held) {
            await SourceFanOut.call(budget: environment.contentBudget, clock: environment.clock) {
                try await source.content(for: key)
            }
        }
        // The note was left, or a newer read of this note began: its answer wins.
        guard isCurrent(token, id, document) else { return false }
        if case .cancelled = outcome { return false }
        // Read before the last change: not shown, and nothing is decided by it.
        guard began == changeNumber(of: id) else {
            withdrawStale(document)
            return true
        }
        switch outcome {
        case .value(let read):
            let heads = await environment.overlayHeads(id).map { NoteOverlayContent.usable($0, over: read) }
            guard isCurrent(token, id, document) else { return false }
            guard began == changeNumber(of: id) else {
                withdrawStale(document)
                return true
            }
            let content = NoteOverlayContent.compose(item: id, source: read, heads: heads ?? [], summary: nil)
            show(content, heads: heads, of: document, began: began)
            guard content != nil else { return false }
            document.offerSourceText()
            document.setActions(source.actions(for: key))
            document.canRenameTitle = source is any NoteSourceEditing
            prepareMyNotesIfShown(document)
            wireSpeakerSuggestions(document, editable: source is any NoteSourceEditing)
            document.askAwaitedName()
            finishSearchLanding()
            if document.wantsEditing { beginEditing(id) }
            await refreshPanes(id)
            #if DEBUG
            if qaMixedAuthors { document.qaMixAuthors() }
            if let layer = preferredLayers.removeValue(forKey: id) { document.selectLayer(layer) }
            #endif
            return changedUnderPanes(token, id, document, began)
        case .failed, .timedOut:
            // What was read before the last change is not kept for a source that does not answer.
            let stale = document.content != nil && document.readNumber != changeNumber(of: id)
            // A read begun before the entry had the usual time only: the note is read again, with a held note's.
            if case .timedOut = outcome, held == nil, !document.entries.isEmpty { return true }
            guard stale || document.isAwaited, !document.holdsEditor else {
                document.markUnavailable()
                return false
            }
            let isLate = if case .timedOut = outcome { true } else { false }
            if isLate, attempt < LateSources.limits.count {
                // Only late: read again by itself, whether or not the list is still waited for.
                wait(for: document)
                lateContent[id]?.cancel()
                guard !isStopped else { return false }
                lateContent[id] = Task { [weak self, weak document] in
                    guard !Task.isCancelled, let self, let document, documents[id] === document, document.isAwaited
                    else { return }
                    await loadContent(id, attempt: attempt + 1)
                }
            } else if document.myNotes != nil || (isLate && late.isAwaited) {
                // Neither says that the note is gone: My notes stay, and a list read that comes asks again.
                wait(for: document)
                // The list has answered and the text has not come: the field stays, the other tabs say so.
                if document.myNotes != nil, !late.isAwaited { document.giveUp(at: began) }
            } else {
                letGo(document)
                document.withdraw()
            }
        case .cancelled:
            break
        }
        return false
    }

    /// The panes are read after the text is on screen: a change that came meanwhile reads the note once more.
    private func changedUnderPanes(
        _ token: Int, _ id: NoteItemID, _ document: NoteDocumentModel, _ began: Int
    ) -> Bool {
        guard isCurrent(token, id, document), began != changeNumber(of: id) else { return false }
        withdrawStale(document)
        return true
    }

    /// "Try Again" under a note whose text did not come.
    func retryContent(_ id: NoteItemID) async {
        documents[id]?.waitAgain()
        await loadContent(id)
    }

    /// Puts what was just read into the document. `heads` is `nil` when `notes.sqlite` could not be read: then what
    /// only it knows stays as it was.
    private func show(
        _ content: NoteContent?, heads: [OverlayLayerHead]?, of document: NoteDocumentModel, began: Int
    ) {
        let changed = document.readNumber != began
        document.readNumber = began
        if content == nil { letGo(document) }
        let known = heads ?? []
        document.apply(
            content, attributions: NoteOverlayContent.attributions(heads: known),
            proposals: NoteOverlayContent.proposals(heads: known))
        guard let heads, content != nil else { return }
        document.mineMarkdown = NoteOverlayContent.mine(heads: heads)
        guard changed else { return }
        // Something was deleted since the last read: what this layer's overlay said goes with an overlay that went,
        // and My notes with a text that is no longer stored.
        if !heads.contains(where: { $0.layerID == document.layerID }) { document.dropOverlayPanes() }
        if let pad = document.myNotes, !pad.isSaving, pad.text != (document.mineMarkdown ?? "") {
            document.myNotes = nil
            prepareMyNotesIfShown(document)
        }
    }

    /// The note is gone (deleted): the full window goes back to the list and the document goes without writing
    /// anything again (the registry already discarded the writers).
    func dropDocument(_ id: NoteItemID) {
        lateContent[id]?.cancel()
        lateContent[id] = nil
        heldSelection = nil
        environment.cancelRevise(id)
        if openedID == id {
            openedID = nil
            listFocusRequests += 1
        }
        documents[id] = nil
        contentReadEnded(id)
    }

    /// "Try Again" is on screen and the note's source has not changed since.
    private func isGivenUp(_ document: NoteDocumentModel) -> Bool {
        document.gaveUp && document.gaveUpNumber == changeNumber(of: document.id)
    }

    /// A read of this document's content runs.
    private func isReading(_ id: NoteItemID) -> Bool {
        guard let read = readingContent[id] else { return false }
        return read.document === documents[id]
    }

    /// Returns when the content read that runs has ended.
    private func contentRead(_ id: NoteItemID) async {
        await withCheckedContinuation { continuation in
            guard readingContent[id] != nil else { return continuation.resume() }
            readingContent[id]?.waiters.append(continuation)
        }
    }

    private func contentReadEnded(_ id: NoteItemID) {
        guard let read = readingContent.removeValue(forKey: id) else { return }
        for waiter in read.waiters + read.last { waiter.resume() }
    }

    // MARK: What Notes knows is gone

    /// These notes are gone and Notes knows it: their rows, preview and open note go now, before anything is read.
    func remove(_ items: Set<NoteItemID>) {
        let taken = takeRows(items)
        for id in items where documents[id] != nil || openedID == id { dropDocument(id) }
        if taken { reconcileSelection() }
    }

    /// Their rows go now; an open note of one says for itself that it is gone, once it is read.
    func removeRows(_ items: Set<NoteItemID>) {
        if takeRows(items) { reconcileSelection() }
    }

    private func takeRows(_ items: Set<NoteItemID>) -> Bool {
        if let request = pendingDelete, items.contains(request.id) { pendingDelete = nil }
        if let held = heldSelection, items.contains(held.id) { heldSelection = nil }
        let gone = rows.count { items.contains($0.id) }
        guard gone > 0 else { return false }
        rows.removeAll { items.contains($0.id) }
        total = max(rows.count, total - gone)
        pageToken += 1
        regroup()
        return true
    }

    /// The copies with these documents were deleted.
    func removeCopies(_ documentIDs: Set<Int64>) {
        remove(
            Set(
                rows.filter { row in
                    row.isCopy && !row.overlays.isEmpty && row.overlays.allSatisfy { documentIDs.contains($0.docID) }
                }.map(\.id)))
    }

    /// Notes' data was erased: the notes written here and the copies are gone. What a source lists stays.
    func removeOwnRows() {
        remove(Set(rows.filter { $0.isCopy || $0.id.key.pluginID == NotesStore.manualPluginID }.map(\.id)))
    }

    /// The set of sources is now `active`: the rows of a source that left go at once, and so does what an open note
    /// read from it. What is typed there is written first.
    func keepSources(_ active: Set<PluginID>) {
        func hasLeft(_ id: NoteItemID) -> Bool {
            guard case .live(let key) = id else { return false }
            return key.pluginID != NotesStore.manualPluginID && !active.contains(key.pluginID)
        }
        for (id, document) in documents where hasLeft(id) && document.content != nil {
            letGo(document)
            document.withdraw()
        }
        removeRows(Set(rows.filter { !$0.isCopy && hasLeft($0.id) }.map(\.id)))
    }

    private func isCurrent(_ token: Int, _ id: NoteItemID, _ document: NoteDocumentModel) -> Bool {
        readingContent[id]?.token == token && documents[id] === document
    }

    /// Every document on screen (the full window, the preview, a note whose agent run goes on) is read on its own,
    /// so a source that does not answer holds up only its own note.
    private func reloadOpenDocuments(except read: Set<NoteItemID>) async {
        // A read of the note that runs since its source last changed is not started over, only waited for.
        let ids = documents.filter { !read.contains($0.key) && !isGivenUp($0.value) }.keys
            .sorted { $0.key.rawValue < $1.key.rawValue }
        // A note that already waits for its source is not waited for here: a slow one would hold the next read.
        let reads = ids.map { id in
            (
                waits: documents[id]?.isAwaited == true && activePlugins.contains(id.key.pluginID),
                task: Task { if isReading(id) { await contentRead(id) } else { await loadContent(id) } }
            )
        }
        for (waits, task) in reads where !waits { await task.value }
    }

    // MARK: New notes (step 4.4)

    /// ⌘N and the explorer's "New note" button: possible with the store open for writing.
    var canCreateNote: Bool { environment.canCreateNotes && overlaysAvailable && !isCreatingNote }

    private var isCreatingNote = false

    /// Creates a manual note, lists it, and opens it in the full window with the editor ready. A search in the
    /// explorer is cleared first, so the new row is visible. Returns the note it made, `nil` when it made none.
    @discardableResult
    func newNote() async -> NoteItemID? {
        guard canCreateNote else { return nil }
        isCreatingNote = true
        defer { isCreatingNote = false }
        guard let key = await environment.createManualNote() else {
            show(.createFailed)
            return nil
        }
        if isSearching { await clearSearch() } else { await refresh() }
        let id = NoteItemID.live(key)
        open(id)
        documents[id]?.wantsEditing = true
        await loadContent(id)
        return id
    }

    // MARK: Make note (owner feedback H)

    /// The dictation layers whose text a made note starts with: the cleaned text, else (no cleaned text was kept)
    /// the transcript the dictation was pasted with. The raw transcript of an entry that has a cleaned text stays
    /// in the dictation only.
    static let dictationTextLayers = ["cleaned", "original"]

    /// "Make note" is running: the action is off until it ends, so one tap makes one note.
    private(set) var isMakingNote = false

    static func dictationText(in content: NoteContent) -> String? {
        for id in dictationTextLayers {
            guard let layer = content.layers.first(where: { $0.id == id }) else { continue }
            let text = MarkdownText.strippingBidiAndControls(layer.markdown)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    /// Offered for a live dictation while notes can be written (not with `plugins.notes.readOnly`, not without the
    /// store) and no other "Make note" is running.
    func canMakeNote(_ id: NoteItemID) -> Bool {
        guard environment.canCreateNotes, environment.canEditNotes, overlaysAvailable, !isMakingNote else {
            return false
        }
        if case .detached = id { return false }
        return NoteCollection.isDictation(id)
    }

    /// Copies the dictation's text into a NEW manual note, opens it in the editor in the full window and shows the
    /// Notes list. The note is independent: no link back, so deleting either never touches the other, and the dictation
    /// gets no overlay, revision or comment. A second call after this one ended makes a second note. When the note
    /// cannot be written nothing changes and a strip says so; the dictation still holds the text.
    func makeNote(from id: NoteItemID) async {
        guard canMakeNote(id) else { return }
        isMakingNote = true
        defer { isMakingNote = false }
        guard let text = await dictationText(of: id) else {
            show(.makeNoteFailed)
            return
        }
        guard let key = await environment.createNote(text) else {
            show(.makeNoteFailed)
            return
        }
        prepareCollection(.all)
        if isSearching { await clearSearch() } else { await refresh() }
        let made = NoteItemID.live(key)
        open(made)
        documents[made]?.wantsEditing = true
        await loadContent(made)
        show(.noteMade)
    }

    /// The text of a dictation: from its open document, else from its source (under the content budget).
    private func dictationText(of id: NoteItemID) async -> String? {
        if let document = documents[id], document.phase == .loaded, let content = document.content,
            document.readNumber == changeNumber(of: id)
        {
            return Self.dictationText(in: content)
        }
        guard let source = await environment.library.source(for: id.key) else { return nil }
        let key = id.key
        let outcome = await SourceFanOut.call(budget: environment.contentBudget, clock: environment.clock) {
            try await source.content(for: key)
        }
        guard case .value(.some(let content)) = outcome else { return nil }
        return Self.dictationText(in: content)
    }

    /// Whether the title of a recorded note is a field: its owner supports renaming and the note is still there.
    func canRenameTitle(_ document: NoteDocumentModel) -> Bool {
        if case .detached = document.id { return false }
        return document.canRenameTitle && !document.isManual
    }

    /// Whether the title field accepts typing: a manual note needs the store; a recorded one only its owner.
    func canEditTitle(_ document: NoteDocumentModel) -> Bool {
        document.isManual ? environment.canEditNotes : canRenameTitle(document)
    }

    /// A manual note's title: the line above its text. Trimmed and cleaned like `NotesStore.cleanTitle`; an empty
    /// one clears it. Nothing happens when it did not change.
    func setTitle(_ id: NoteItemID, to text: String) async {
        guard let document = documents[id] else { return }
        await setTitle(of: document, to: text)
    }

    /// The same for the document the title field belongs to, which may already be gone: the field writes its last
    /// draft when it disappears (⌘W, "‹ All notes", the window), after the document was left.
    @discardableResult
    func setTitle(of document: NoteDocumentModel, to text: String) async -> Bool {
        guard document.isManual || canRenameTitle(document) else { return false }
        let id = document.id
        let clean = NotesStore.cleanTitle(text)
        let current = NotesStore.cleanTitle(row(for: id)?.summary.title ?? document.summary?.title)
        guard clean != current else { return true }
        // A manual note's title is Notes' own (`title_override`); a recorded note's belongs to its owner and is
        // renamed through `NoteSourceEditing`, never in `notes.sqlite`.
        let written =
            document.isManual
            ? await environment.setTitle(id.key, clean) : await environment.renameTitle(id.key, clean ?? "")
        guard written else {
            show(.titleFailed)
            return false
        }
        await refresh()
        return true
    }

    // MARK: Editing (step 4.4)

    /// The most that opens in the editor; a longer layer (a 3-hour transcript) stays read-only with Export.
    static let editableLimit = 200_000

    /// Whether the pen is on for the open layer (spec: seeding only in the states it allows, an overlay or a manual
    /// note always, never with `plugins.notes.readOnly`, never beyond the size limit, on a detached note or on a
    /// layer nobody may change).
    func canEdit(_ document: NoteDocumentModel) -> Bool {
        guard environment.canEditNotes, document.phase == .loaded, !document.showsMine, let content = document.content,
            let layer = document.selectedLayer, layer.isEditable
        else { return false }
        if case .detached = document.id { return false }
        if layer.markdown.utf16.count > Self.editableLimit { return false }
        if document.isManual || document.attributions[layer.id] != nil { return true }
        return OverlaySeeder.canSeed(state: content.summary.state, layer: layer)
    }

    /// The pen of the full window's bar: the editor for the shown layer, or back to reading.
    func toggleEditing() {
        guard let id = currentID, let document = documents[id] else { return }
        if document.isEditing {
            document.leaveEditing()
        } else {
            leaveFullWindowActions()
            beginEditing(id)
        }
    }

    func beginEditing(_ id: NoteItemID) {
        // Never under the Actions tab, where the editor would not be seen (a revise run opens it again by itself).
        guard !(id == openedID && showsFullWindowActions),
            let document = documents[id], !document.isEditing, canEdit(document), let content = document.content,
            let layerID = document.layerID,
            let session = environment.makeEditingSession(content, layerID, document), session.isEditable
        else { return }
        document.startEditing(session)
    }

    /// Editing ended: what is typed is written, the layers show the head again and the note is read once more.
    func finishEditing(_ id: NoteItemID, _ session: NoteEditingSession) async {
        _ = await session.flush(closingSession: true)
        guard let document = documents[id] else { return }
        document.unfreezeAll()
        await loadContent(id)
    }

    // MARK: Status bar

    /// "27 notes · 1 writing".
    var statusSummary: String {
        let notes =
            switch collection {
            case .dictations:
                String(
                    localized: "\(total) dictations", comment: "Notes status bar: how many dictations the list holds")
            case .meetings:
                String(localized: "\(total) meetings", comment: "Notes status bar: how many meetings the list holds")
            case .all:
                String(localized: "\(total) notes", comment: "Notes status bar: how many notes the list holds")
            case .voice:
                String(
                    localized: "\(total) voice notes",
                    comment: "Notes status bar: how many voice notes the list holds")
            }
        let writing = writingCount
        guard writing > 0 else { return notes }
        let active = String(
            localized: "\(writing) writing", comment: "Notes status bar: how many notes are being written")
        return "\(notes) · \(active)"
    }

    var writingCount: Int {
        rows.filter { if case .writing = $0.badge { true } else { false } }.count
    }

    // MARK: Copy and save

    /// Why a restore wrote nothing.
    enum RestoreFailure: Equatable, Sendable {
        case changed, readOnly, badTarget, other
        /// Discard of the user's own kept text without the confirmation.
        case needsConfirmation
    }

    /// What the full window's bar just did, in words for the screen and for VoiceOver.
    enum Feedback: Equatable {
        case copied
        case saved
        case saveFailed
        case createFailed
        /// The recording was thrown away (the pill's words); over the note made of what was typed.
        case nothingHeard
        /// The same, and the removal of the recording is confirmed.
        case recordingRemoved
        /// The same, over the note made of what was typed: it says that the notes stay.
        case recordingRemovedNotesStay
        /// "Make note" made a note / could not (the dictation is unchanged either way).
        case noteMade
        case makeNoteFailed
        case titleFailed
        case restored
        case restoreFailed
        /// The note changed under the restore (the head moved): nothing was written.
        case restoreChanged
        case restoreReadOnly
        /// The version is not an earlier applied version of this note.
        case restoreTargetInvalid
        /// A proposal was applied or discarded (a short message on the bar).
        case proposalApplied
        case proposalDiscarded
        /// The note changed after the comparison: nothing was applied.
        case proposalChanged
        case proposalFailed
        case deleted
        case deleteFailed
        case copyNotRemoved
        /// A comment could not be written; the text is still in the popover or the reply field.
        case commentFailed
        /// Comments are read-only (`plugins.notes.readOnly`, a newer database).
        case commentReadOnly
        /// The selected text is not in the saved note, so it cannot be commented on.
        case commentChanged
        /// The comment is longer than `NotesStore.commentLimit`; nothing was cut or written.
        case commentTooLong
        /// The selected passage is longer than `CommentAnchors.maxQuoteLength`.
        case commentSelectionTooLong
        /// The selection is empty, blank or no longer inside the note.
        case commentSelectionInvalid

        /// Said about a recording that was thrown away.
        var isAboutDiscarded: Bool {
            switch self {
            case .nothingHeard, .recordingRemoved, .recordingRemovedNotesStay: true
            default: false
            }
        }

        /// A message that stays as a strip until dismissed, instead of fading from the bar.
        var isStrip: Bool {
            switch self {
            case .saveFailed, .makeNoteFailed, .nothingHeard, .recordingRemoved, .recordingRemovedNotesStay,
                .restoreFailed, .restoreChanged, .restoreReadOnly, .restoreTargetInvalid, .proposalChanged,
                .proposalFailed, .deleteFailed,
                .copyNotRemoved, .commentFailed, .commentReadOnly, .commentChanged, .commentTooLong,
                .commentSelectionTooLong, .commentSelectionInvalid:
                true
            default: false
            }
        }
    }

    private(set) var feedback: Feedback?
    /// Changes with every `feedback`, so the view can clear a message after a moment and announce it.
    private(set) var feedbackSerial = 0

    #if DEBUG
    /// QA (`plugins.notes.qaState=saveError`): shows the save-error strip without writing anything.
    func qaShow(_ feedback: Feedback) { show(feedback) }
    #endif

    func show(_ feedback: Feedback?) {
        self.feedback = feedback
        feedbackSerial += 1
    }

    func dismissFeedback() {
        if feedback != nil { show(nil) }
    }

    /// ⌘⇧C: the Markdown of the layer on screen goes to the pasteboard with the transient and concealed markers,
    /// for this Mac only.
    func copyMarkdown() {
        guard let document = currentDocument, let text = shownMarkdown(document), !text.isEmpty else { return }
        NoteClipboard.copy(text, to: environment.pasteboard)
        show(.copied)
    }

    /// Save .md…: a save panel, then the file. A cancelled panel says nothing; a failed write says so. `retry`
    /// writes to the place that just failed instead of asking again ("Try again" of the save-error strip).
    func saveMarkdown(retry: Bool = false) async {
        guard let document = currentDocument, let text = shownMarkdown(document), let summary = document.summary else {
            return
        }
        // One save panel at a time: a second ⌘S while the panel is open would stack another.
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let name = NoteMarkdownExport.fileName(summary)
        do {
            let saved =
                retry
                ? try await environment.saver.retry(text, suggestedName: name)
                : try await environment.saver.save(text, suggestedName: name)
            show(saved ? .saved : nil)
        } catch {
            show(.saveFailed)
        }
    }

    // MARK: Chrome

    func openSettings() { environment.openSettings() }
}

/// Whether one `run()` of the section was cancelled. The cancellation says so at once, while the run itself may still
/// be finishing a read.
private final class Presence: Sendable {
    private let left = Mutex(false)

    var hasLeft: Bool { left.withLock { $0 } }

    func leave() { left.withLock { $0 = true } }
}
