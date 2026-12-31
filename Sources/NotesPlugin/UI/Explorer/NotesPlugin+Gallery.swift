#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scenes of `NotesPlugin` (spec `2026-11-23-swiftui-design-gallery`; notes explorer
/// phase 3a). Every scene draws the REAL list, preview and sidebar block over a `NotesWorkspaceModel` that reads
/// `NotesQAFixtureSource` (invented text, a fixed "now") and the empty or locked variants of it. Nothing opens a store,
/// the Keychain, a model, the network or a file; a fresh model is made for every state, so states cannot affect each
/// other.
extension NotesPlugin: GalleryProviding {
    public static var galleryScenes: [GalleryScene] {
        [
            NotesExplorerGallery.explorer, NotesExplorerGallery.preview, NotesExplorerGallery.sidebar,
            NotesLayoutGallery.layout, NotesExplorerGallery.voice, NotesDocumentGallery.document,
            NotesLongListsGallery.scene, NotesSpeakerNamesGallery.names, NotesSpeakerMergeGallery.merge,
            StartGallery.day, StartGallery.firstDay,
            StartGallery.states,
            StartGallery.narrowScene, StartGallery.numbers, StartGallery.actions, StartGallery.paths,
            StartGallery.draft,
            RecordingPanelGallery.scene,
            NotesExplorerGallery.stillReading, NotesExplorerGallery.notRead, NotesFullWindowActionsGallery.scene,
            NotesEmptyPlacesGallery.scene,
        ] + ActionsGallery.scenes
    }
}

/// What one state needs: the sources behind the model, the collection and search the list shows, the note selected
/// for the preview and which of its tabs is on top.
@MainActor struct NotesExplorerGalleryCase {
    enum Sources {
        /// The fixture meetings and dictations.
        case fixtures
        /// Meetings and Dictation are on and have no notes.
        case empty
        /// Neither recording plugin is on.
        case none
        /// The key to the notes cannot be read.
        case locked
        /// The fixtures, every meeting without its notes: a finished meeting whose notes are off.
        case notesOff
        /// The fixtures, but the text of a note never arrives: the preview's skeleton.
        case slowText
        /// The fixtures and one note you wrote (`GalleryManualNote`).
        case withManualNote
        /// The fixtures with speakers that can be renamed (`NotesQASpeakerNames`).
        case editableSpeakers
        /// The fixtures and a voice-note source (`GalleryVoiceNotes`): two notes, or one in the state of `voice`.
        case withVoiceNotes
        /// The fixtures and one source that cannot be read.
        case oneUnread
        /// A source that cannot be read and no note from the others.
        case onlyUnread
        /// The fixtures, the meeting notes saying that points were left out of them.
        case leftOut
    }

    var sources: Sources = .fixtures
    var collection: NoteCollection = .all
    var query: String?
    var selected: NoteKey?
    /// The preview's tab; `nil` keeps Notes, as for every new selection.
    var tab: PreviewTab?
    /// `false` leaves the list before its first read: the list's skeleton.
    var readsList = true
    var dictationShortcut: KeyShortcut? = KeyShortcut(key: " ", modifiers: [.option])
    /// A recorder that can write the notes again (the "Try Again" button of a failed meeting) and start a meeting.
    var canRetry = false
    /// An action source that looks for actions, with no card of its own.
    var looksForActions = false
    /// The preview as a narrow section draws it (a window tiled to about 310 pt).
    var compact = false
    /// Another title for the selected note.
    var title: String?
    /// What the voice note of `.withVoiceNotes` is doing.
    var voice: GalleryVoice = .listed
    /// What the Record button shows; `nil` leaves it out.
    var recordButton: VoiceRecordingState?
    /// How times and lengths are written; the process's own for the pictures.
    var locale: Locale = .current
    /// My notes as the user sees them while typing (phase 3b): `nil` leaves the pad the section makes.
    var myNotes: GalleryMyNotes?
    /// "Show in Transcript" of a card was pressed for these words.
    var shownWords: ActionQuote?
    /// The state is about the note still being read: its picture is taken over the skeleton. Every other state is
    /// drawn only once what it reads is there (`galleryWaits`).
    var showsLoading = false
    /// The fixtures hand out their list and a note's text this long after they are asked (a test of the waiting).
    var readDelay: Duration?
    /// The unread source is still waited for.
    var stillReading = false
}

/// The voice notes of a gallery state: two for the sidebar's number, or one in a state of its own.
enum GalleryVoice {
    case listed, recording, waiting, noWords, ready
}

private final class GalleryVoiceRecording: VoiceRecording {
    let state: VoiceRecordingState
    init(_ state: VoiceRecordingState) { self.state = state }
    /// Says the state once and stays.
    func states() -> AsyncStream<VoiceRecordingState> {
        let state = state
        return AsyncStream { $0.yield(state) }
    }
    func start() async {}
    func stop() async -> NoteKey? { nil }
}

/// The My notes pad of a gallery state: what is typed and whether it is being written or failed to be.
enum GalleryMyNotes {
    case empty, saving, failed

    static let text = """
        Ask Ola for the budget numbers before Friday.
        - Send Marek the export deck
        - Check the pricing page copy
        """
}

/// A fixed moment (3 Nov 2024, noon UTC) and calendar, so no picture carries the date of the day it was made.
private let galleryNow = Date(timeIntervalSince1970: 1_730_635_200)
private let galleryCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

private final class GalleryRecorder: LiveRecorder, @unchecked Sendable {
    var pluginID: PluginID { "meetings" }
    func status() -> AsyncStream<LiveRecordingStatus> { AsyncStream { $0.finish() } }
    func start() async throws {}
    func stop(writeNotes: Bool) async {}
    func retryNotes(_ key: NoteKey) async throws {}
}

/// A source whose list cannot be read.
private struct GalleryUnreadSource: NoteSource {
    struct Unread: Error {}
    var pluginID: PluginID = "gallery"
    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage { throw Unread() }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { throw Unread() }
    func content(for key: NoteKey) async throws -> NoteContent? { throw Unread() }
    func delete(_ key: NoteKey) async throws { throw Unread() }
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

@MainActor func galleryModel(_ scenario: NotesExplorerGalleryCase) -> NotesWorkspaceModel {
    var sources: [any NoteSource]
    let overlays: any OverlayIndex & OverlayDetacher
    switch scenario.sources {
    case .fixtures:
        let style = scenario.readDelay.map { NotesQAFixtureSource.ContentStyle.answersLate($0) } ?? .normal
        sources = NotesQAFixtureSource.all(now: galleryNow, contentStyle: style)
        overlays = NoOverlays()
    case .empty:
        sources = NotesQAFixtureSource.all(now: galleryNow, empty: true)
        overlays = NoOverlays()
    case .none:
        sources = []
        overlays = NoOverlays()
    case .locked:
        sources = NotesQAFixtureSource.all(now: galleryNow, empty: true)
        overlays = NotesQALockedOverlays()
    case .notesOff:
        sources = NotesQAFixtureSource.all(now: galleryNow, contentStyle: .notesOff)
        overlays = NoOverlays()
    case .slowText:
        sources = NotesQAFixtureSource.all(now: galleryNow, contentStyle: .neverAnswers)
        overlays = NoOverlays()
    case .withManualNote:
        sources = NotesQAFixtureSource.all(now: galleryNow)
        overlays = GalleryManualNote.Overlays()
    case .withVoiceNotes:
        sources = NotesQAFixtureSource.all(now: galleryNow) + [GalleryVoiceNotes(voice: scenario.voice)]
        overlays = NoOverlays()
    case .editableSpeakers:
        sources = NotesQASpeakerNames.editable(NotesQAFixtureSource.all(now: galleryNow))
        overlays = NoOverlays()
    case .oneUnread:
        sources = NotesQAFixtureSource.all(now: galleryNow) + [GalleryUnreadSource()]
        overlays = NoOverlays()
    case .onlyUnread:
        sources = [GalleryUnreadSource(pluginID: "meetings")]
        overlays = NoOverlays()
    case .leftOut:
        sources = NotesQAFixtureSource.all(now: galleryNow, contentStyle: .leftOut)
        overlays = NoOverlays()
    }
    if let title = scenario.title, let key = scenario.selected {
        sources = sources.map { source in
            guard var fixtures = source as? NotesQAFixtureSource else { return source }
            fixtures.titles = [key: title]
            return fixtures
        }
    }
    // No source of a picture is ever "late": how fast the machine is must not change what is drawn.
    let patience = Duration.seconds(3600)
    var environment = NotesWorkspaceModel.Environment(
        library: .gallery(sources: { sources }, overlays: overlays, detacher: overlays),
        pasteboard: GalleryPasteboard(), now: { galleryNow }, calendar: galleryCalendar, locale: scenario.locale)
    environment.canCreateNotes = true
    if scenario.sources == .editableSpeakers { environment.installSpeakerEditing() }
    environment.dictationShortcut = { scenario.dictationShortcut }
    if scenario.canRetry { environment.liveRecorder = { GalleryRecorder() } }
    if scenario.looksForActions { environment.actionSources = { [NotesQAStartActions(items: [])] } }
    // A read is never given up on: on a busy machine the usual budget would turn a late text into "couldn't read
    // this note", and one that never ends (`slowText`) would do so part-way through a recording.
    environment.contentBudget = patience
    if scenario.sources == .withManualNote {
        environment.overlayHeads = { id in id.key == GalleryManualNote.key ? [GalleryManualNote.head] : [] }
    }
    if let state = scenario.recordButton {
        let recording = GalleryVoiceRecording(state)
        environment.voiceRecorder = { recording }
        environment.voiceShortcut = { KeyShortcut(key: "n", modifiers: [.control, .option]) }
    }
    let model = NotesWorkspaceModel(environment: environment)
    model.voiceState = scenario.recordButton
    model.animationsDisabled = true
    // A state about a late source sets that itself, after the one read its host makes. The section under it would
    // read the list too, and its answer would come after and say the source could not be read.
    model.holdsLoading = scenario.stillReading
    // The collection and the query are the model's before its view is made, so the list starts in the state the
    // gallery draws and nothing changes its placeholder or text in the `.task` after the first layout. That covers
    // the states that used to change their collection or query: Meetings, Dictations and search. It is a
    // mitigation, not a proven cause of the 1 pt golden flake: narrow-stacked flaked too with a constant
    // placeholder, and the flake did not reproduce locally. The field's geometry is pinned separately in
    // `ExplorerSearchField`.
    model.prepareCollection(scenario.collection)
    if let query = scenario.query { model.searchText = query }
    return model
}

/// Voice notes of the gallery. The sentences of a note without words are the ones of `VoiceNotesPlugin` (the same
/// catalog keys), which Notes cannot import.
private struct GalleryVoiceNotes: NoteSource {
    var voice = GalleryVoice.listed
    var pluginID: PluginID { NoteCollection.voicePlugin }

    static let key = NoteKey(pluginID: NoteCollection.voicePlugin, id: "first")

    private var one: NoteSummary {
        var summary = NoteSummary(
            id: Self.key, kind: .voice, startedAt: galleryNow.addingTimeInterval(-3600), durationMs: 95_000,
            state: .ready)
        switch voice {
        case .listed, .ready:
            summary.title = "Ideas for the export"
        case .recording:
            summary.state = .recording
            summary.durationMs = nil
        case .waiting:
            summary.state = .needsModel
            summary.notice = NoteNotice(
                label: LocalizedStringResource(
                    "Waiting for words", comment: "Voice note: its row while it has no words"),
                message: LocalizedStringResource(
                    "There is no speech model on this Mac, so there are no words yet. The recording is kept.",
                    comment: "Voice note: waiting because no speech model is installed"),
                canRetry: true, offersModels: true)
        case .noWords:
            summary.notice = NoteNotice(
                label: LocalizedStringResource("No words recognised", comment: "Voice note: nothing was recognised"),
                message: LocalizedStringResource(
                    "No words recognised. The recording is kept.",
                    comment: "Voice note: nothing was recognised, where the note is read"),
                canRetry: true)
        }
        return summary
    }

    private var items: [NoteSummary] {
        guard voice == .listed else { return [one] }
        return [("first", 1.0), ("second", 26.0)].map { id, hoursAgo in
            NoteSummary(
                id: NoteKey(pluginID: pluginID, id: id), kind: .voice, title: "Ideas for the export",
                startedAt: galleryNow.addingTimeInterval(-hoursAgo * 3600), durationMs: 95_000, state: .ready)
        }
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        NotePage(items: items, total: items.count)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys).intersection(items.map(\.id)) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        guard voice != .listed, key == Self.key else { return nil }
        let words = NoteLayer(
            id: NoteDocumentModel.wordsLayerID, author: .stt,
            markdown: """
                The export should keep the folders as they are. Ask Ola whether the dates belong in the file names.

                And check the Polish texts once more before Friday.
                """,
            provenance: [
                NoteBlockProvenance(blockIndex: 0, startMs: 0), NoteBlockProvenance(blockIndex: 1, startMs: 41_000),
            ], version: "gallery", isEditable: false)
        return NoteContent(summary: one, layers: voice == .ready ? [words] : [])
    }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// A note you wrote, read as the head of its own document (a manual note has no source).
private enum GalleryManualNote {
    static let key = NoteKey(pluginID: NotesStore.manualPluginID, id: "gallery-manual")
    static let head = OverlayLayerHead(
        layerID: "body",
        markdown: """
            - Short video of the export flow
            - Ask Ola for two customer quotes
            - Check the Polish texts before Friday
            """,
        provenance: [], seedSpeakers: [], attribution: nil)

    /// The overlay index of the gallery: this one note, nothing else.
    struct Overlays: OverlayIndex, OverlayDetacher {
        func overlays(for keys: [NoteKey]) async throws -> [OverlayRecord] { [] }
        func manualNotes() async throws -> [OverlayRecord] {
            [
                OverlayRecord(
                    docID: 1, key: key, layer: "body", kind: .manual, sourcePluginID: NotesStore.manualPluginID,
                    title: "Ideas for the Harbor launch", createdAt: galleryNow.addingTimeInterval(-3600),
                    updatedAt: galleryNow.addingTimeInterval(-3600), isKept: true)
            ]
        }
        func detachedOverlays() async throws -> [OverlayRecord] { [] }
        func keptOverlays(excludingPlugins excluding: Set<PluginID>) async throws -> [OverlayRecord] { [] }
        func liveOverlayKeys() async throws -> [NoteKey] { [] }
        func search(_ query: String) async throws -> [NoteSearchHit] { [] }
        func detach(_ key: NoteKey, reason: OverlayDetachReason) async throws {}
    }
}

struct GalleryPasteboard: PasteboardClient {
    @MainActor var changeCount: Int { 0 }
    @MainActor func string() -> String? { nil }
    @MainActor @discardableResult func setString(_ string: String) -> Int { 0 }
    @MainActor func types() -> [String] { [] }
}

extension NoteLibrary {
    /// A gallery's library: a source is never given up on. With the usual budget a list late on a busy machine
    /// would be drawn as a source that is down, a picture that settles like any other.
    ///
    /// Its sources are values, which a second load never finds the same (`NoteSourceSet.isSame`): that would end the
    /// reads of the list being waited for, and only the wish's budget would start them again. So the first set stays.
    static func gallery(
        sources: @escaping @MainActor @Sendable () -> [any NoteSource], overlays: any OverlayIndex,
        detacher: any OverlayDetacher
    ) -> NoteLibrary {
        NoteLibrary(
            sources: sources, overlays: overlays, detacher: detacher, budget: .seconds(3600), keepsSources: true)
    }
}

/// How a Notes gallery host waits for what it shows. It waits on the model, not on the end of its own calls: the
/// view under it reads by itself too, a newer read overtakes an older one, and an overtaken call returns at once
/// with nothing read.
extension NotesWorkspaceModel {
    /// It does not wait for `refresh()` to return: that also reads the open notes again, and the text of a state
    /// about loading never comes.
    func galleryList() async {
        Task { await refresh() }
        await galleryWait { loadState == .loading }
    }

    func galleryPreview(_ id: NoteItemID) async {
        await loadPreview(id)
        await galleryWait { previewDocument?.phase == .loading }
    }

    func galleryContent(_ id: NoteItemID) async {
        await loadContent(id)
        await galleryWait { currentDocument?.phase == .loading }
    }

    /// Looks again until the read is over. A read that never ends is the renderer's to fail, by the state's name.
    private func galleryWait(while isReading: () -> Bool) async {
        while isReading(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Whether something a picture shows is still being read: the list, the sidebar's numbers (they come after the
    /// list; a search reads none) or the text of a note.
    var galleryIsReading: Bool {
        let counts = explorer.counts
        let countsUnread = counts.all == nil && counts.meetings == nil && counts.dictations == nil
        return loadState == .loading || (!isSearching && countsUnread && unavailable.isEmpty)
            || previewDocument?.phase == .loading || currentDocument?.phase == .loading
    }
}

extension View {
    /// What every Notes gallery host says to the renderer: no picture until its steps are done and nothing it shows
    /// is still being read. A state about the reading itself says so (`NotesExplorerGalleryCase.showsLoading`).
    func galleryWaits(for model: NotesWorkspaceModel, done: Bool, showsLoading: Bool = false) -> some View {
        let isReading = model.galleryIsReading
        return galleryPending(!done || (isReading && !showsLoading))
    }
}

/// One of the two views over one model: the list column or the preview. They are drawn apart (the pictures stay
/// inside the golden budget); the live window shows them side by side.
private struct NotesExplorerGalleryHost: View {
    /// `stacked` is a section too narrow for two columns: the list over the preview.
    /// `section` is the whole section, list beside preview, as the window draws it.
    enum Part { case list, preview, stacked, section }

    let model: NotesWorkspaceModel
    let scenario: NotesExplorerGalleryCase
    let part: Part
    @State private var isDone = false
    @Environment(\.galleryReady) private var ready

    var body: some View {
        Group {
            switch part {
            case .list: NoteListView(model: model, width: 320)
            case .preview: NotePreviewView(model: model, compact: scenario.compact)
            case .stacked: NoteStackedExplorer(model: model)
            case .section: NotesSectionView(model: model)
            }
        }
        .background(LintelBrand.windowBackground)
        .galleryWaits(for: model, done: isDone, showsLoading: scenario.showsLoading)
        // The text of the `.slowText` state never arrives, and `refresh()` below waits for it: the picture is finished
        // as soon as the note that is selected waits for its text.
        .onChange(of: scenario.sources == .slowText && model.previewDocument?.phase == .loading, initial: true) {
            _, isDrawn in
            if isDrawn { ready() }
        }
        .task {
            defer {
                isDone = true
                ready()
            }
            guard scenario.readsList else { return }
            if scenario.query != nil {
                await model.runSearch()
            } else {
                await model.galleryList()
            }
            // The source threw, so nothing reads it again: the picture stays as it is.
            if scenario.stillReading { model.late.awaitForGallery() }
            guard let key = scenario.selected else { return }
            let id = NoteItemID.live(key)
            model.select(row: id)
            if let tab = scenario.tab { model.selectPreviewTab(tab) }
            // The text that never arrives stays a skeleton; otherwise wait for the one read the preview also waits
            // for, so the picture is never taken half way.
            guard scenario.sources != .slowText else { return }
            await model.galleryPreview(id)
            // The pad without a store: editable, with the saving line or the failed strip as the state asks.
            if let mine = scenario.myNotes, let document = model.previewDocument {
                let pad = MyNotesPad(text: mine == .empty ? "" : GalleryMyNotes.text, session: nil)
                pad.showForGallery(saving: mine == .saving, failed: mine == .failed)
                document.myNotes = pad
            }
            if let quote = scenario.shownWords { model.showPreviewTranscript(at: quote) }
        }
    }
}

private struct NotesSidebarGalleryHost: View {
    let model: NotesWorkspaceModel
    let collection: NoteCollection
    var actions: NotesSidebarActions?
    @State private var isDone = false
    @Environment(\.galleryReady) private var ready

    var body: some View {
        NotesSidebarBlock(
            model: model, context: WorkspaceSidebarContext(isSelected: true, activate: {}), actions: actions
        )
        .padding(8)
        .frame(width: 220)
        // As in the main window, whose sidebar has the window's colour.
        .background(LintelBrand.windowBackground)
        .galleryWaits(for: model, done: isDone)
        .task {
            model.prepareCollection(collection)
            await model.galleryList()
            isDone = true
            ready()
        }
    }
}

@MainActor enum NotesExplorerGallery {
    private static let listWindow = GalleryPresentation.window(width: 320, height: 620)
    private static let previewWindow = GalleryPresentation.window(width: 560, height: 500)
    /// What a window tiled to about 310 pt leaves the section after the sidebar rail (56 pt).
    private static let narrowWindow = GalleryPresentation.window(width: 254, height: 520)
    /// Only the worst cases: Medium light English and Extra Large Polish (the wrapping that matters).
    private static let narrowVariants = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    /// The preview's header where it is tightest: the preview alone `width` points wide, or (in
    /// `NotesPreviewHeaderTests`) the list beside the preview in a section that wide. The gallery's states are the
    /// preview alone, without the list, whose search field renders a point off now and then (#240): 378 pt is what
    /// an 880×560 window leaves it at Extra Large, 420 pt is where the buttons join the title at Medium.
    static func headerState(
        title: String, width: CGFloat, textSize: TextSize, previewOnly: Bool, model: NotesWorkspaceModel? = nil,
        id: String = "smallest-window",
        summary: String = "The preview in an 880×560 window at Extra Large: Open and Copy under the title."
    ) -> GalleryState {
        let scenario = headerCase(title: title)
        let part: NotesExplorerGalleryHost.Part = previewOnly ? .preview : .section
        return GalleryState(
            id: id, summary: summary, presentation: .window(width: width, height: 528),
            variants: [GalleryVariant(appearance: .light, textSize: textSize, language: "pl")], awaitsReady: true
        ) {
            AnyView(
                NotesExplorerGalleryHost(model: model ?? galleryModel(scenario), scenario: scenario, part: part))
        }
    }

    /// The meeting of the fixtures, selected, under `title`.
    static func headerCase(title: String) -> NotesExplorerGalleryCase {
        NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, title: title)
    }

    private static func state(
        _ id: String, _ summary: String, _ scenario: NotesExplorerGalleryCase,
        part: NotesExplorerGalleryHost.Part = .list, variants: [GalleryVariant] = GalleryVariant.ciSubset
    ) -> GalleryState {
        let narrow = scenario.compact || part == .stacked
        return GalleryState(
            id: id, summary: summary,
            presentation: narrow ? narrowWindow : part == .list ? listWindow : previewWindow,
            variants: narrow ? narrowVariants : variants, awaitsReady: true
        ) {
            AnyView(NotesExplorerGalleryHost(model: galleryModel(scenario), scenario: scenario, part: part))
        }
    }

    static var explorer: GalleryScene {
        GalleryScene(
            id: "notes.explorer", title: "Notes → Explorer: list, search and empty states",
            states: [
                state(
                    "all-notes",
                    "All notes: day groups, a ring and one meta line per row, the first row selected and its notes in the preview.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID)),
                state(
                    "meetings",
                    "Meetings: only meetings; rows still writing, interrupted, waiting for a download or failed carry their state in words beside the ring.",
                    NotesExplorerGalleryCase(collection: .meetings, selected: NotesQAFixtures.meetingID)),
                state(
                    "dictations",
                    "Dictations: only dictations; the meta line says the length in words and the preview has no tabs.",
                    NotesExplorerGalleryCase(collection: .dictations, selected: NotesQAFixtures.dictationID)),
                state(
                    "search",
                    "A search in All notes: the matching word is marked in the snippet of the one note that holds it.",
                    NotesExplorerGalleryCase(query: "postpone", selected: NotesQAFixtures.meetingID)),
                state(
                    "narrow-stacked",
                    "A narrow window (about 310 pt): the list on top, the selected note's preview under it, both as wide as the window.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, compact: true), part: .stacked),
                state(
                    "search-no-results-meetings",
                    "A search in Meetings that finds nothing: Hum asleep, Clear and Search All Notes under it.",
                    NotesExplorerGalleryCase(collection: .meetings, query: "zzzz")),
                state(
                    "empty-all",
                    "All notes with nothing yet: meetings and dictation are on, the dictation shortcut is read as it is now.",
                    NotesExplorerGalleryCase(sources: .empty)),
                state(
                    "empty-all-off",
                    "All notes with nothing yet and both recording features off: Open Settings.",
                    NotesExplorerGalleryCase(sources: .none)),
                state(
                    "empty-meetings",
                    "Meetings with nothing yet and no recorder: Hum asleep, the sentence and the help line.",
                    NotesExplorerGalleryCase(sources: .empty, collection: .meetings)),
                state(
                    "empty-dictations",
                    "Dictations with nothing yet, with the dictation shortcut.",
                    NotesExplorerGalleryCase(sources: .empty, collection: .dictations)),
                state(
                    "empty-dictations-no-shortcut",
                    "Dictations with nothing yet when the dictation shortcut is not set: the sentence says “your dictation shortcut”.",
                    NotesExplorerGalleryCase(sources: .empty, collection: .dictations, dictationShortcut: nil)),
                state(
                    "locked",
                    "The key to the notes cannot be read: one sentence, nothing was deleted, Try Again.",
                    NotesExplorerGalleryCase(sources: .locked)),
                state(
                    "loading",
                    "The first page is being read: grey bars where the rows will be, no spinner.",
                    NotesExplorerGalleryCase(readsList: false, showsLoading: true)),
            ])
    }

    /// The whole section at the two widths the states of a late source are approved at, with rows and without.
    private static func lateStates(stillReading: Bool) -> [GalleryState] {
        var cases: [(String, String, NotesExplorerGalleryCase)] = [
            ("results", "A search with a result", NotesExplorerGalleryCase(sources: .oneUnread, query: "postpone")),
            ("none", "A search with no result", NotesExplorerGalleryCase(sources: .oneUnread, query: "zzzz")),
            (
                "list", "The list with its rows",
                NotesExplorerGalleryCase(sources: .oneUnread, selected: NotesQAFixtures.meetingID)
            ),
        ]
        cases.append(("empty", "No note at all from the others", NotesExplorerGalleryCase(sources: .onlyUnread)))
        let says =
            stillReading
            ? "it says it is still reading." : "some notes could not be read, with Try Again beside or under it."
        return cases.flatMap { id, what, scenario in
            [600, 880].map { width in
                var scenario = scenario
                scenario.stillReading = stillReading
                return GalleryState(
                    id: "\(id)-\(width)", summary: "\(what) in a section \(width) pt wide: \(says)",
                    presentation: .window(width: CGFloat(width), height: 520), awaitsReady: true
                ) {
                    AnyView(
                        NotesExplorerGalleryHost(model: galleryModel(scenario), scenario: scenario, part: .section))
                }
            }
        }
    }

    static var stillReading: GalleryScene {
        GalleryScene(
            id: "notes.still-reading", title: "Notes → Explorer: a source is late",
            states: lateStates(stillReading: true))
    }

    static var notRead: GalleryScene {
        GalleryScene(
            id: "notes.not-read", title: "Notes → Explorer: a source could not be read",
            states: lateStates(stillReading: false))
    }

    static var preview: GalleryScene {
        GalleryScene(
            id: "notes.preview", title: "Notes → Explorer: the preview",
            states: [
                state(
                    "meeting-notes",
                    "A meeting's notes with the tabs Notes, My notes and Transcript as the note's own text.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID), part: .preview),
                state(
                    "meeting-left-out",
                    "A meeting's notes from which points were left out: one quiet line under the tabs says how many.",
                    NotesExplorerGalleryCase(sources: .leftOut, selected: NotesQAFixtures.summaryID), part: .preview),
                state(
                    "meeting-transcript",
                    "The Transcript tab: speakers and times, the text read-only.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, tab: .transcript), part: .preview),
                state(
                    "meeting-shown-words",
                    "The Transcript tab after “Show in Transcript”: the line the card quotes is tinted.",
                    NotesExplorerGalleryCase(
                        selected: NotesQAFixtures.meetingID, tab: .transcript,
                        shownWords: ActionQuote(text: "", startMs: 763_000, segmentRef: "2")),
                    part: .preview, variants: [GalleryVariant(appearance: .light, textSize: .medium, language: "en")]),
                state(
                    "my-notes",
                    "The My notes tab, empty: “Only you write here…” above the pad and what the pad is for.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, tab: .mine, myNotes: .empty),
                    part: .preview,
                    variants: [
                        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
                        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
                    ]),
                // The 25 MiB budget: the three My notes states share the CI subset (dark is the saving pad's, pl + XL
                // the failed one's) instead of three goldens each; the contact sheet shows every variant.
                state(
                    "my-notes-saving",
                    "My notes while what was typed is being written: “Saving…” on the right of the line.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, tab: .mine, myNotes: .saving),
                    part: .preview, variants: [GalleryVariant(appearance: .dark, textSize: .medium, language: "en")]),
                state(
                    "my-notes-failed",
                    "My notes could not be written: the strip “Your notes weren’t saved. Lintel keeps trying.” with Try Now; the text stays.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.meetingID, tab: .mine, myNotes: .failed),
                    part: .preview,
                    variants: [GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl")]),
                state(
                    "dictation",
                    "A dictation: its cleaned text, no tabs.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.dictationID), part: .preview),
                state(
                    "own-note",
                    "A note you wrote: its text, no tabs.",
                    NotesExplorerGalleryCase(sources: .withManualNote, selected: GalleryManualNote.key),
                    part: .preview),
                state(
                    "writing",
                    "The notes are being written (the meeting has its transcript): the Notes tab shows the working ring and one sentence.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.writingID), part: .preview),
                state(
                    "needs-model",
                    "The notes wait for a model (the meeting has its transcript): the Notes tab says so, with Download.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.needsModelID), part: .preview),
                state(
                    "failed-with-retry",
                    "The notes failed and a recorder can write them again: the Notes tab says the transcript is safe, Try Again.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.failedID, canRetry: true), part: .preview),
                state(
                    "narrow-failed",
                    "The notes failed in a narrow window (about 310 pt): the sentences wrap, the transcript is safe, Try Again sits under them; nothing is cut off.",
                    NotesExplorerGalleryCase(selected: NotesQAFixtures.failedID, canRetry: true, compact: true),
                    part: .preview),
                state(
                    "notes-off",
                    "A finished meeting without notes, Meetings off: “Notes are off for this meeting.” and no button.",
                    NotesExplorerGalleryCase(sources: .notesOff, selected: NotesQAFixtures.meetingID), part: .preview),
                state(
                    "loading",
                    "The note's text is being read: a skeleton of grey lines.",
                    NotesExplorerGalleryCase(
                        sources: .slowText, selected: NotesQAFixtures.meetingID, showsLoading: true), part: .preview),
                state(
                    "unreadable",
                    "The note's plugin did not answer: “Lintel couldn’t read this note. Nothing was deleted.” and Try Again.",
                    NotesExplorerGalleryCase(sources: .none, selected: NotesQAFixtures.meetingID), part: .preview),
                headerState(title: "Podsumowanie kwartalne", width: 378, textSize: .extraLarge, previewOnly: true),
                // Just above the threshold, where the buttons are pressed hardest beside the title.
                headerState(
                    title: "Podsumowanie kwartalne", width: 420, textSize: .medium, previewOnly: true,
                    id: "tiled-window",
                    summary: "The narrowest preview with Open and Copy whole in the title's row, at Medium."),
            ])
    }

    static var sidebar: GalleryScene {
        GalleryScene(
            id: "notes.sidebar", title: "Main window → Sidebar: the Notes block",
            states: ["all", "meetings", "dictations"].map { name in
                let collection = NoteCollection(stored: name)
                return GalleryState(
                    id: "selected-\(name)",
                    summary: "The Notes block with \(collection.rawValue) selected; the counts come from the sources.",
                    presentation: .window(width: 240), awaitsReady: true
                ) {
                    AnyView(
                        NotesSidebarGalleryHost(
                            model: galleryModel(NotesExplorerGalleryCase()), collection: collection))
                }
            } + [sidebarWithVoiceNotes, actionsSidebar])
    }

    static var voice: GalleryScene {
        func note(_ voice: GalleryVoice) -> NotesExplorerGalleryCase {
            NotesExplorerGalleryCase(
                sources: .withVoiceNotes, collection: .voice, selected: NoteKey(pluginID: "voicenotes", id: "first"),
                voice: voice)
        }
        func button(_ state: VoiceRecordingState, _ voice: GalleryVoice) -> NotesExplorerGalleryCase {
            NotesExplorerGalleryCase(sources: .withVoiceNotes, collection: .voice, voice: voice, recordButton: state)
        }
        return GalleryScene(
            id: "notes.voice", title: "Notes → Voice notes: the states of a note and the Record button",
            states: [
                state(
                    "recording", "A voice note being recorded: no title and no words yet.", note(.recording),
                    part: .preview),
                state(
                    "waiting",
                    "A voice note waiting for its words: why, Try Again and Open Models.",
                    note(.waiting), part: .preview),
                state(
                    "no-words", "Nothing was recognised: one sentence and Try Again.", note(.noWords), part: .preview),
                state(
                    "ready", "The words with the time each paragraph starts at; nothing edits them.", note(.ready),
                    part: .preview),
                state("button-record", "The header of Voice Notes with Record.", button(.idle, .listed)),
                state(
                    "button-stop", "While a voice note is recorded the same button ends it.",
                    button(.recording, .recording)),
                state(
                    "button-busy", "A meeting is recorded: the button is off and says so.",
                    button(.busy(.meeting), .listed)),
            ])
    }

    /// The row "Voice Notes" is there only with a voice-note source.
    private static var sidebarWithVoiceNotes: GalleryState {
        GalleryState(
            id: "selected-voice",
            summary: "The Notes block with a voice-note source: the Voice Notes row, selected, with its count.",
            presentation: .window(width: 240), awaitsReady: true
        ) {
            AnyView(
                NotesSidebarGalleryHost(
                    model: galleryModel(NotesExplorerGalleryCase(sources: .withVoiceNotes)), collection: .voice))
        }
    }

    private static var actionsSidebar: GalleryState {
        GalleryState(
            id: "selected-actions",
            summary: "The Actions row with the number waiting for you, selected (only while actions are on).",
            presentation: .window(width: 240), awaitsReady: true
        ) {
            AnyView(
                NotesSidebarGalleryHost(
                    model: galleryModel(NotesExplorerGalleryCase()), collection: .all,
                    actions: NotesSidebarActions(waiting: 3, isSelected: true)))
        }
    }
}
#endif
