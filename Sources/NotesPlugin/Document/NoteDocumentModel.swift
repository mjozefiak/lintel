import Foundation
import LintelCore
import LintelKit
import Observation

/// The read-only document of one open note (spec "Code layout", `NoteDocumentModel`): UI state only, the text
/// belongs to the source. It holds what the source last returned, which layer is shown and where a quote chip
/// asked the transcript to scroll.
@MainActor @Observable
final class NoteDocumentModel {
    enum Phase: Equatable, Sendable {
        /// Nothing read yet.
        case loading
        case loaded
        /// The source did not answer (off, locked, slow): "unknown", never "gone".
        case unavailable
        /// The source answered and the note is not there any more.
        case gone
    }

    /// A request for the document to scroll to a block; `serial` makes asking twice for the same block count.
    struct ScrollRequest: Equatable {
        var blockIndex: Int
        var serial: Int
    }

    nonisolated static let transcriptLayerID = "transcript"
    /// The exact words of a voice note.
    nonisolated static let wordsLayerID = "words"

    let id: NoteItemID
    private(set) var phase: Phase = .loading
    /// The plugin's change number the content was read under (`NotesWorkspaceModel.Environment.changeNumber`).
    @ObservationIgnored var readNumber = 0
    private var sourceIsLate = false
    private(set) var gaveUp = false
    /// The source's change number at `gaveUp`.
    @ObservationIgnored private(set) var gaveUpNumber = 0
    /// What was read is dropped and its late source is waited for.
    var isAwaited: Bool { sourceIsLate && phase == .loading }
    private(set) var content: NoteContent?
    private(set) var layerID: String?
    /// The layer the explorer's preview asks for (its Notes or Transcript tab): `apply` shows it whenever the note
    /// has it, so a reload never leaves the transcript under the Notes tab. `nil` for a tab's document.
    var preferredLayerID: String?
    private(set) var blocks: [NoteBlock] = [] {
        didSet { firstBlockOfSpeaker = Self.firstBlocks(of: blocks) }
    }
    /// The index of each speaker's first block in `blocks`: a name suggestion is shown there, once per speaker.
    private(set) var firstBlockOfSpeaker: [String: Int] = [:]
    /// The transcript block "Show in Transcript" jumped to; cleared by `clearHighlight()` or by switching layers.
    private(set) var highlightedBlock: Int?
    private(set) var scrollRequest: ScrollRequest?
    /// The newest request a view has scrolled to (`takeScroll`).
    @ObservationIgnored private var servedScroll = 0
    /// The newest request a window that opened on it has ended with (`openedOnHighlight`); nothing moves the list for
    /// it any more. Tests wait for it.
    @ObservationIgnored private(set) var openedRequest: ScrollRequest?
    /// Words asked for before the note was read: shown when it is.
    @ObservationIgnored private var awaitedQuote: ActionQuote?
    /// A speaker asked to be named before the note was read and its names could be changed.
    @ObservationIgnored private var awaitedName: String?
    /// What the source offers for this note (finish an interrupted meeting, ...), read with the content.
    private(set) var actions: [NoteSourceAction] = []
    /// The source can rename the note's title (`NoteSourceEditing`): the header's title is a field (step 4.6).
    var canRenameTitle = false
    /// The source can answer a speaker name suggestion (`NoteSourceEditing`), read with the content.
    var canEditSpeakers = false
    /// Yes (`true`) or No on a speaker's name suggestion: the speaker's id and the name the screen showed. Set by
    /// the workspace model; without it the transcript shows no suggestion.
    @ObservationIgnored var answerSpeakerSuggestion:
        (@MainActor (_ speakerID: String, _ name: String, _ confirm: Bool) -> Void)?
    /// The speaker whose suggestion is being answered: its Yes and No wait, so a double click sends one answer.
    var answeringSpeaker: String?
    /// Renaming speakers and "This is me" in the transcript, with their undo.
    let speakerNaming = SpeakerNaming()
    @ObservationIgnored var speakerColumnCache: SpeakerColumnCache?
    /// An action of the source threw: the strip says so until it is dismissed or tried again.
    var actionFailed = false
    private var serial = 0
    /// Layers whose text the editor holds since the first keystroke (spec "Saving": seeding is pinned to what the
    /// editor shows). `apply` keeps their text and version.
    private(set) var frozenLayers: Set<String> = []
    private var parsed: [String: [NoteBlock]] = [:]
    /// The attribution of the layers that have an overlay (`NoteOverlayContent.attributions`); the others are the
    /// source's own text.
    private(set) var attributions: [String: LayerAttribution] = [:]

    /// Proposals waiting for Apply or Discard, by layer (step 6.3): read with the heads, so the tab and the
    /// History tab show them without the History being open.
    private(set) var proposals: [String: Int] = [:]
    var pendingProposals: Int { layerID.flatMap { proposals[$0] } ?? 0 }
    var totalPendingProposals: Int { proposals.values.reduce(0, +) }

    /// The History of the shown layer and the Compare on screen (step 4.5); both belong to the layer.
    private(set) var history: HistoryState = .idle
    private(set) var compare: CompareState?
    /// A discard of the user's own kept text waits for the confirmation (the revision id): the text is removed for good.
    private(set) var pendingDiscard: Int64?

    /// The comments of the shown layer (step 5.2), the chip that filters them and the thread the user picked (in the
    /// inspector or by putting the caret in its highlight).
    private(set) var comments: CommentsState = .idle
    var commentFilter: CommentFilter = .open
    var selectedThreadID: Int64?
    /// The editor's buffer while it is open: the quotes are looked for in it, so a highlight follows typing.
    private(set) var editorText: String?
    /// Where the open threads' quotes are now (a cache: see `NoteDocumentModel+Comments`). Only that extension
    /// writes it.
    var resolutions = CommentResolutions()
    /// How the quotes are searched; a test counts the calls.
    @ObservationIgnored var resolveAnchor: @MainActor (CommentAnchor, String) -> AnchorResolution = {
        AnchorResolver.resolve($0, in: $1)
    }
    /// The pending re-resolve after typing and how long it waits for more typing.
    @ObservationIgnored var resolutionTask: Task<Void, Never>?
    @ObservationIgnored var resolveDelay: Duration = .milliseconds(250)
    /// Counts the comment reads of this document, so a slow read that finishes late cannot overwrite a newer one.
    @ObservationIgnored var commentEpoch = 0

    /// The editor's connection to its writer while the note is being edited (step 4.4); `nil` when it is only read.
    private(set) var session: NoteEditingSession?
    /// A new note opens straight in the editor: set before its content is read, taken once it is loaded.
    var wantsEditing = false
    /// The full window shows My notes (the `mine` layer of a meeting) instead of a layer of the source. My notes is
    /// not one of `layers`: no source offers it and nothing but the user writes it (phase 3b).
    var showsMine = false
    /// The head of My notes as read with the note (`nil`: nothing written yet). Only the pad's first text: once
    /// the pad exists it holds what the user types.
    var mineMarkdown: String?
    /// My notes of this note, made when its tab is first shown (`MyNotesPad`).
    var myNotes: MyNotesPad?
    /// Editing ended (the pen, another layer): the session still has text to write. Set by the workspace model.
    var onEditingEnded: ((NoteEditingSession) -> Void)?

    /// Unfinished entries whose text lives only in a view: a reply, a new comment, a title.
    private(set) var entries: Set<UUID> = []

    /// The last of them was sent or dropped, or its view went. Set by the workspace model.
    var onEntriesEnded: (() -> Void)?

    func holdEntry(_ entry: UUID, _ unfinished: Bool) {
        if unfinished {
            entries.insert(entry)
        } else if entries.remove(entry) != nil, entries.isEmpty {
            onEntriesEnded?()
        }
    }

    init(id: NoteItemID) {
        self.id = id
    }

    /// A note of Notes' own: one `body` layer, a title of its own.
    var isManual: Bool { id.key.pluginID == NotesStore.manualPluginID }

    var isEditing: Bool { session != nil }

    /// The user's words are in it: an editor that was typed into or still has text to write, My notes still to be
    /// written, or an agent run. Such a document is not replaced.
    var holdsTyping: Bool { holdsEditor || myNotes?.isSaving == true }

    /// Typing where the source's text is: such a note is not read over. My notes are the user's own and stay
    /// through a wait, so they do not hold it.
    var holdsEditor: Bool {
        !entries.isEmpty || lock.isActive || (isEditing && !frozenLayers.isEmpty)
            || session?.writer.hasPendingText == true
    }

    /// The phase a view draws. A waiting note whose My notes are on screen is drawn as before: the field stays.
    func drawnPhase(showingPad: Bool) -> Phase {
        showingPad && isAwaited && myNotes != nil ? .loaded : phase
    }

    func startEditing(_ session: NoteEditingSession) {
        self.session = session
        wantsEditing = false
        // The editor starts from the writer's text, which can differ from the layer as it was read: the comment
        // highlights are found in the text the editor shows.
        if let start = session.startText, start != selectedLayer?.markdown { setEditorText(start) }
    }

    /// Leaves the editor. The session is handed to `onEditingEnded`, which writes what is typed and reloads.
    /// `notifying: false` is for a caller that reads the note again itself (a revise run that applied).
    func leaveEditing(notifying: Bool = true) {
        guard let ended = session else { return }
        ended.end()
        session = nil
        editorText = nil
        refreshResolutions()
        if notifying { onEditingEnded?(ended) }
    }

    /// An editor nothing was typed in shows what the source says now, also while the layer has no row (with a row,
    /// a reconciliation moves the head and the writer tells the editor).
    func offerSourceText() {
        guard let session, case .live = id, let content, let layer = selectedLayer, attributions[layer.id] == nil,
            OverlaySeeder.canSeed(state: content.summary.state, layer: layer)
        else { return }
        session.sourceChanged(to: layer.markdown, seed: OverlaySeeder.plan(content: content, layerID: layer.id))
    }

    /// After the last write: the layers show the head again instead of the text the editor froze.
    func unfreezeAll() { frozenLayers = [] }

    // MARK: Content

    var layers: [NoteLayer] { content?.layers ?? [] }
    var selectedLayer: NoteLayer? { layers.first { $0.id == layerID } }
    var summary: NoteSummary? { content?.summary }
    var state: NoteState? { content?.summary.state }
    var speakers: [NoteSpeaker] { content?.speakers ?? [] }
    var transcriptLayer: NoteLayer? { layers.first { $0.id == Self.transcriptLayerID } }

    /// The notes as they are now, whatever layer is on screen, have at least one task, done or not.
    var hasNoteTasks: Bool {
        guard var notes = layers.first(where: { $0.id == "notes" }) else { return false }
        // While they are being edited, the editor's text is what the notes are.
        if layerID == notes.id, let editorText { notes.markdown = editorText }
        return NoteBlocks.parse(notes).contains { block in
            guard case .list(let lines) = block.kind else { return false }
            return lines.contains { if case .task = $0.marker { true } else { false } }
        }
    }

    /// Takes what the source returned: `nil` means the note is gone. The shown layer stays when it still exists.
    func apply(
        _ incoming: NoteContent?, attributions: [String: LayerAttribution] = [:], proposals: [String: Int] = [:]
    ) {
        if incoming != nil { gaveUp = false }
        self.attributions = attributions
        self.proposals = proposals
        var content = incoming
        // The editor froze these layers at the first keystroke: the view never reloads them from the source.
        // Only while the editor is open: once it ends (or a Restore/Apply/reconcile moved the head and the editor is
        // not showing the layer) the layers show the head again.
        if !isEditing { frozenLayers = [] }
        if isEditing, var updated = content {
            for id in frozenLayers {
                if let old = self.content?.layers.first(where: { $0.id == id }),
                    let index = updated.layers.firstIndex(where: { $0.id == id })
                {
                    updated.layers[index] = old
                }
            }
            content = updated
        }
        guard let content else {
            forget()
            phase = .gone
            return
        }
        self.content = content
        phase = .loaded
        parsed = [:]
        // Never under an open editor: its text belongs to the layer it was opened on, and would be written there.
        if !isEditing, let preferred = preferredLayerID, preferred != layerID,
            content.layers.contains(where: { $0.id == preferred })
        {
            layerID = preferred
            highlightedBlock = nil
        } else if layerID == nil || !content.layers.contains(where: { $0.id == layerID }) {
            layerID = content.layers.first?.id
            highlightedBlock = nil
        }
        let tinted = highlightedBlock.flatMap { blocks.indices.contains($0) ? blocks[$0] : nil }
        blocks = blocks(of: layerID)
        // A reload may have moved the fragments: the tint follows its own or goes.
        highlightedBlock = tinted.flatMap { old in
            blocks.first { $0.segmentRef == old.segmentRef && $0.startMs == old.startMs && $0.source == old.source }?
                .index
        }
        refreshInfos()
        if let quote = awaitedQuote {
            awaitedQuote = nil
            jump(to: quote)
        }
    }

    #if DEBUG
    fileprivate func attributionsOverride(_ layer: String, _ attribution: LayerAttribution) {
        attributions[layer] = attribution
        refreshInfos()
    }
    #endif

    /// The layer a note that was never read shows once it is, when it has it.
    func restoreLayer(_ id: String?) { layerID = id }

    func freezeLayer(_ id: String) { frozenLayers.insert(id) }

    func setActions(_ actions: [NoteSourceAction]) { self.actions = actions }

    /// My notes are here and the source's text did not come after the note's own reads: the other tabs say so.
    func giveUp(at number: Int) {
        gaveUp = true
        gaveUpNumber = number
    }

    /// "Try Again" under such a note: it waits again.
    func waitAgain() { gaveUp = false }

    /// The source did not answer; what was shown before stays.
    func markUnavailable() {
        if content == nil { phase = .unavailable }
    }

    /// The note has no source (its plugin, or the dictation history, is off): nothing read from it stays. What is
    /// typed is written first.
    func withdraw() {
        leaveEditing()
        forget()
        phase = .unavailable
    }

    /// What the source gave goes. The pad of My notes stays: its text is the user's.
    func awaitSource() {
        let pad = myNotes
        forget()
        myNotes = pad
        sourceIsLate = true
        phase = .loading
    }

    /// Everything read of the note goes: the layers, their history, comparison and comments, and My notes.
    private func forget() {
        gaveUp = false
        content = nil
        layerID = nil
        highlightedBlock = nil
        blocks = []
        parsed = [:]
        blockInfos = []
        attributions = [:]
        proposals = [:]
        actions = []
        canRenameTitle = false
        canEditSpeakers = false
        speakerColumnCache = nil
        dropOverlayPanes()
        comments = .idle
        selectedThreadID = nil
        editorText = nil
        resolutionTask?.cancel()
        resolutionTask = nil
        resolutions = CommentResolutions()
        mineMarkdown = nil
        myNotes = nil
    }

    /// The history and the comparison of the shown layer, which only `notes.sqlite` knows.
    func dropOverlayPanes() {
        compare = nil
        history = .idle
        pendingDiscard = nil
    }

    // MARK: Attribution

    /// The attribution of a layer: its overlay's, else the source's own text (every block the layer's author).
    func attribution(ofLayer id: String) -> LayerAttribution {
        attributions[id] ?? .source(author: layers.first { $0.id == id }?.author ?? .stt)
    }

    /// Who wrote each block of the shown layer, and which blocks keep their quote chips.
    private(set) var blockInfos: [BlockAttributionInfo] = []

    private func refreshInfos() {
        guard let layerID else {
            blockInfos = []
            return
        }
        blockInfos = attribution(ofLayer: layerID).infos(blocks: blocks.map(\.source))
    }

    func info(forBlockAt index: Int) -> BlockAttributionInfo {
        index < blockInfos.count
            ? blockInfos[index]
            : BlockAttributionInfo(
                index: index, author: selectedLayer?.author ?? .stt, mark: nil, showsQuotes: true)
    }

    /// What a block is drawn as. In a block the user wrote, a single line break is a new line (LIN-144); a block of
    /// a model or of speech to text, or one with no known author, is drawn with its lines joined. Drawing only:
    /// `blocks` and the text stay as they are.
    func drawnKind(of block: NoteBlock) -> NoteBlock.Kind {
        guard block.index < blockInfos.count, blockInfos[block.index].author == .human else { return block.kind }
        return NoteBlocks.kind(of: block.source, keepsLineBreaks: true)
    }

    // MARK: Layers

    func setHistory(_ state: HistoryState) { history = state }

    func setCompare(_ state: CompareState?) { compare = state }

    func setPendingDiscard(_ id: Int64?) { pendingDiscard = id }

    #if DEBUG
    /// `plugins.notes.qaComments=popover`: the editor selects this text and opens the new-comment popover.
    var qaCommentQuote: String?
    #endif

    func setComments(_ state: CommentsState) {
        comments = state
        refreshResolutions()
    }

    /// The edit lock of this note's revise run (step 6.2) and how the last run ended, for the strips. The editor
    /// is read-only from `generating` to the end.
    let lock = EditLock()
    private(set) var reviseReport: ReviseOutcome?

    func setReviseReport(_ outcome: ReviseOutcome?) { reviseReport = outcome }

    /// `edit` (when the editor tells it) moves the highlights at once; the quotes are searched again after a pause.
    func setEditorText(_ text: String?, edit: NoteEditorEdit? = nil) {
        guard editorText != text else { return }
        editorText = text
        if let edit { resolutions.apply(edit) }
        if text == nil { refreshResolutions() } else { scheduleResolutions() }
    }

    func selectLayer(_ id: String) {
        // Going to another layer while the note is read ends the wait for some words of the transcript.
        awaitedQuote = nil
        awaitedName = nil
        guard layers.contains(where: { $0.id == id }), id != layerID else { return }
        compare = nil
        if history != .idle { history = .loading }
        if comments != .idle { comments = .loading }
        selectedThreadID = nil
        // The editor belongs to the layer it was opened on.
        leaveEditing()
        layerID = id
        highlightedBlock = nil
        blocks = blocks(of: id)
        refreshInfos()
    }

    private func blocks(of layerID: String?) -> [NoteBlock] {
        guard let layerID, let layer = layers.first(where: { $0.id == layerID }) else { return [] }
        if let cached = parsed[layerID] { return cached }
        let result = NoteBlocks.parse(layer)
        parsed[layerID] = result
        return result
    }

    /// The layer's name in the switch (Notes, Transcript, Cleaned, Original).
    static func title(ofLayer id: String) -> String {
        switch id {
        case "notes": String(localized: "Notes", comment: "Document: switch to the notes of a meeting")
        case "transcript": String(localized: "Transcript", comment: "Document: switch to the transcript of a meeting")
        case "cleaned": String(localized: "Cleaned", comment: "Document: switch to the cleaned text of a dictation")
        case "original": String(localized: "Original", comment: "Document: switch to the speech-to-text of a dictation")
        case wordsLayerID: String(localized: "Words", comment: "Document: the exact words of a voice note")
        default: id
        }
    }

    // MARK: Show in Transcript

    /// Shows the transcript at the fragment the words came from, tinted, and asks the view to scroll there. Before the
    /// note is read this waits for it. A fragment that is gone shows the transcript with nothing tinted: never another
    /// place.
    func showQuote(_ quote: ActionQuote) {
        guard content != nil else {
            awaitedQuote = quote
            return
        }
        jump(to: quote)
    }

    /// Shows the transcript at the speaker's first line with their name as a field: what is typed there goes the way of
    /// every rename and names them in the whole meeting. Before the note is read this waits (`askAwaitedName`). A
    /// speaker who is gone, or a note that takes no rename, shows the transcript and nothing more.
    func askName(of speakerID: String) {
        guard content != nil else {
            awaitedName = speakerID
            return
        }
        guard transcriptLayer != nil else { return }
        selectLayer(Self.transcriptLayerID)
        guard let target = firstBlockOfSpeaker[speakerID], blocks.indices.contains(target),
            nameableSpeaker(of: blocks[target]) != nil
        else { return }
        serial += 1
        highlightedBlock = target
        scrollRequest = ScrollRequest(blockIndex: target, serial: serial)
        beginRenaming(SpeakerPlace(speakerID: speakerID, block: target))
    }

    /// Called once the read note has its owner's ways of renaming.
    func askAwaitedName() {
        guard let speakerID = awaitedName, content != nil else { return }
        awaitedName = nil
        askName(of: speakerID)
    }

    private func jump(to quote: ActionQuote) {
        guard transcriptLayer != nil else { return }
        selectLayer(Self.transcriptLayerID)
        highlightedBlock = nil
        guard let target = block(of: quote) else { return }
        serial += 1
        highlightedBlock = target
        scrollRequest = ScrollRequest(blockIndex: target, serial: serial)
    }

    /// The first fragment of the transcript that holds every one of `words`, as `showQuote` takes it: the sentence a
    /// search found. `nil` when no one fragment does, or there are no words.
    func quote(holding words: [String]) -> ActionQuote? {
        guard !words.isEmpty else { return nil }
        let block = blocks(of: Self.transcriptLayerID).first { NoteSearch.covers(words, in: [$0.source]) }
        guard let block, let startMs = block.startMs else { return nil }
        return ActionQuote(text: block.source, startMs: startMs, segmentRef: block.segmentRef)
    }

    private func block(of quote: ActionQuote) -> Int? {
        guard let startMs = quote.startMs else { return nil }
        // The name and the start: an id a new transcription gave to another fragment matches no longer.
        if let ref = quote.segmentRef {
            return blocks.first { $0.segmentRef == ref && $0.startMs == startMs }?.index
        }
        // Words without a fragment's name (the second quote of a card): the one that starts then, when the words are
        // there or in what the same voice says right after.
        let starts = blocks.indices.filter { blocks[$0].startMs == startMs }
        guard starts.count == 1, let first = starts.first else { return nil }
        let run = blocks[first...].prefix { $0.speakerID == blocks[first].speakerID }
        let words = Self.letters(quote.text)
        guard !words.isEmpty, Self.letters(run.map(\.source).joined(separator: " ")).contains(words) else {
            return nil
        }
        return (run.first { Self.letters($0.source).contains(words) } ?? blocks[first]).index
    }

    /// Letters and digits only: a block's text is escaped Markdown.
    private static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The request a view has not scrolled to yet; a view that comes back later does not scroll there again.
    func takeScroll() -> ScrollRequest? {
        guard let scrollRequest, scrollRequest.serial > servedScroll else { return nil }
        servedScroll = scrollRequest.serial
        return scrollRequest
    }

    /// Asks for the tinted fragment once more, for a view that comes on screen after the request was served.
    /// `false` when nothing is tinted.
    func askForHighlightAgain() -> Bool {
        guard let highlightedBlock else { return false }
        serial += 1
        scrollRequest = ScrollRequest(blockIndex: highlightedBlock, serial: serial)
        return true
    }

    /// A window that opened on the tinted fragment has found its size and brought the fragment there.
    func openedOnHighlight() { openedRequest = scrollRequest }

    func clearHighlight() { highlightedBlock = nil }

    #if DEBUG
    /// The design gallery: the list goes to this block and tints nothing.
    func qaScroll(toBlock index: Int) {
        serial += 1
        scrollRequest = ScrollRequest(blockIndex: index, serial: serial)
    }
    #endif

    /// The name of the speaker of a transcript block.
    func speakerName(of block: NoteBlock) -> String? {
        guard let speakerID = block.speakerID else { return nil }
        let name = speakers.first { $0.id == speakerID }?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    // MARK: Export

    /// The Markdown of what is shown, for Copy Markdown and Save .md.
    var markdown: String? {
        guard let content, let layerID else { return nil }
        return NoteMarkdownExport.markdown(content, layerID: layerID)
    }
}

#if DEBUG
extension NoteDocumentModel {
    /// `plugins.notes.qaAttribution=mixed`: draws the agent's layers as if the user had added one block and the
    /// agent had revised another, so QA sees every bar, mark and chip rule without a store. Nothing is written.
    func qaMixAuthors() {
        for layer in layers where layer.author == .agent {
            let blocks = MarkdownBlocks.split(layer.markdown)
            guard blocks.count > 3 else { continue }
            var seeded = Set(blocks)
            var first = Dictionary(blocks.map { ($0, NoteAuthor.agent.rawValue) }) { first, _ in first }
            first[blocks[2]] = NoteAuthor.human.rawValue
            seeded.remove(blocks[2])
            first[blocks[3]] = NoteAuthor.agent.rawValue
            seeded.remove(blocks[3])
            qaSetAttribution(
                LayerAttribution(layerAuthor: .agent, firstAuthors: first, storedAuthors: nil, seededTexts: seeded),
                for: layer.id)
        }
    }

    private func qaSetAttribution(_ attribution: LayerAttribution, for layer: String) {
        attributionsOverride(layer, attribution)
    }
}
#endif
