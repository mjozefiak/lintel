import LintelKit
import LintelUI
import SwiftUI

/// The open note (prototype `.ed`): the header, then the blocks of the layer on screen. Read-only: notes with
/// their tables and quote chips, the transcript with speakers and times, a dictation's cleaned or original text.
struct NoteDocumentView: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel
    /// The meeting's Actions tab, the same as beside the list; `nil` while it has none.
    var actions: NotePreviewActions?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // With My notes there a wait keeps a way back to the field.
            switch document.drawnPhase(showingPad: document.compare == nil) {
            case .loading:
                NoteWaitingView(model: model, document: document)
            case .unavailable:
                message(Text("This note is not available right now.", comment: "Document: its source did not answer"))
            case .gone:
                message(Text("This note no longer exists.", comment: "Document: its source no longer has the note"))
            case .loaded:
                #if DEBUG
                if let mode = model.qaEditor, !mode.isEmpty {
                    NoteQAEditorDocument(model: model, document: document, readOnly: mode == "readonly")
                } else {
                    loaded
                }
                #else
                loaded
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: document.id) { await model.loadContent(document.id) }
        // A layer switch clears the comments: they are read again for the layer now on screen.
        .task(id: document.layerID) { await model.refreshComments(document.id) }
    }

    /// The editor while the note is being edited, else the read-only blocks.
    @ViewBuilder private var loaded: some View {
        Group {
            if let compare = document.compare {
                NoteCompareView(model: model, document: document, compare: compare)
                    .notesFade(.editorSwitch)
            } else if let actions, model.showsFullWindowActions {
                actionsTab(actions).notesFade(.editorSwitch)
            } else if document.showsMine {
                VStack(alignment: .leading, spacing: 0) {
                    if let summary = document.summary {
                        NoteDocumentHeader(model: model, document: document, summary: summary, actions: actions)
                    }
                    if let pad = document.myNotes {
                        MyNotesEditor(model: model, document: document, pad: pad).id(ObjectIdentifier(pad))
                    } else {
                        Color.clear.task { model.prepareMyNotes(document) }
                    }
                }
                .notesFade(.editorSwitch)
            } else if document.isAwaited {
                awaited
            } else if let session = document.session {
                // A new session makes a new view: its buffer starts from that session's text, never from the last.
                NoteEditingDocument(model: model, document: document, session: session, actions: actions)
                    .id(ObjectIdentifier(session))
                    .notesFade(.editorSwitch)
            } else {
                NoteDocumentBody(model: model, document: document, actions: actions)
                    .notesFade(.editorSwitch)
            }
        }
        .notesAnimation(.editorSwitch, value: document.isEditing)
        .notesAnimation(.editorSwitch, value: document.compare != nil)
        .notesAnimation(.editorSwitch, value: document.showsMine)
        .notesAnimation(.editorSwitch, value: model.showsFullWindowActions)
    }

    /// The Actions tab: the header stays, the cards scroll, and their left edge is the text's.
    private func actionsTab(_ actions: NotePreviewActions) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let summary = document.summary {
                NoteDocumentHeader(model: model, document: document, summary: summary, actions: actions)
            }
            ScrollView {
                actions.content()
                    .environment(\.actionsEscapeLeavesText, true)
                    .environment(\.noteHolder, document)
                    .padding(.leading, 5.4 * 12.5 * textSize.scale)
                    .padding(.trailing, 24 * textSize.scale)
                    .padding(.vertical, 8 * textSize.scale)
            }
        }
    }

    /// Another layer of a note whose source's text is awaited: the switch back to My notes, and the wait or, once
    /// its reads are spent, the words.
    private var awaited: some View {
        VStack(alignment: .leading, spacing: 0) {
            LayerSwitch(model: model, document: document)
                .padding(.horizontal, 24 * textSize.scale)
                .padding(.top, 16 * textSize.scale)
            if document.gaveUp {
                message(Text("This note is not available right now.", comment: "Document: its source did not answer"))
                Button {
                    Task { await model.retryContent(document.id) }
                } label: {
                    Text("Try Again", comment: "Notes: tries the failed step again")
                }
                .buttonStyle(LintelSecondaryButtonStyle())
                .padding(.horizontal, 24 * textSize.scale)
            } else {
                NoteWaitingView(model: model, document: document)
            }
        }
    }

    private func message(_ text: Text) -> some View {
        text
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .padding(24 * textSize.scale)
    }
}

/// The scrolling part: the header and one row per block. A quote chip asks the document to show the transcript;
/// the view then scrolls to the block it named.
struct NoteDocumentBody: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel
    var actions: NotePreviewActions?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let summary = document.summary {
                        NoteDocumentHeader(model: model, document: document, summary: summary, actions: actions)
                    }
                    NoteLayerNotices(
                        layer: document.selectedLayer, leading: 5.4 * 12.5 * textSize.scale,
                        trailing: 24 * textSize.scale)
                    if document.blocks.isEmpty {
                        (document.state == .interrupted
                            ? Text("No transcript yet.", comment: "Document: an interrupted meeting has no transcript")
                            : Text("This note has no text yet.", comment: "Document: the shown layer has no text"))
                            .font(textSize.font(.callout))
                            .foregroundStyle(LintelBrand.secondaryText)
                            .padding(.leading, 5.4 * 12.5 * textSize.scale)
                            .padding(.top, 8 * textSize.scale)
                    }
                    // Opened on a sentence the preview already went to (a search result, Show in Transcript), the
                    // window shows it too.
                    TranscriptRows(document: document, proxy: proxy, opensOnHighlight: true) { block in
                        NoteBlockRow(document: document, block: block, previous: previous(of: block))
                    }
                }
                .padding(.bottom, 24 * textSize.scale)
            }
        }
        .modifier(TranscriptLayoutScope(document: document))
    }

    private func previous(of block: NoteBlock) -> NoteBlock? {
        block.index > 0 && block.index - 1 < document.blocks.count ? document.blocks[block.index - 1] : nil
    }
}

/// What the source says about the layer on screen (`NoteLayer.notices`): a quiet line under the header of the
/// reading views. It is not part of the note's text, so no copy, export or editor gets it.
struct NoteLayerNotices: View {
    let layer: NoteLayer?
    let leading: CGFloat
    let trailing: CGFloat
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        ForEach(layer?.notices ?? [], id: \.self) { notice in
            Text(verbatim: notice)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .padding(.bottom, 4 * textSize.scale)
        }
    }
}

/// Title, the line of facts and the layer switch (prototype `.dh`).
struct NoteDocumentHeader: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel
    let summary: NoteSummary
    var actions: NotePreviewActions?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * textSize.scale) {
            // Hide content masks the title instead of only blurring it; the field (an AppKit text field) is not
            // shown at all then, and writes its draft as it goes.
            if !model.hidesContent, document.isManual || model.canRenameTitle(document) {
                NoteTitleField(model: model, document: document, summary: summary)
            } else {
                Text(verbatim: model.shown(model.presentation.title(summary)))
                    .font(textSize.lintelFont(.screenTitle))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            NoteFactsLine(model: model, summary: summary, speakers: document.speakers)
            if LayerSwitch.segments(of: document).count + (actions == nil ? 0 : 1) > 1 {
                LayerSwitch(model: model, document: document, offersActions: actions != nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20 * textSize.scale)
        .padding(.bottom, 8 * textSize.scale)
        .padding(.leading, 5.4 * 12.5 * textSize.scale)
        .padding(.trailing, 24 * textSize.scale)
    }
}

/// The segmented switch between layers (prototype `.vs`): Notes and Transcript, Cleaned and Original. A meeting
/// with actions has their tab in it, after its notes.
struct LayerSwitch: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel
    var offersActions = false
    @Environment(\.lintelTextSize) private var textSize

    /// One segment per layer, and for a meeting My notes after its notes (Notes · My notes · Transcript, like the
    /// preview's tabs). `nil` is My notes.
    static func segments(of document: NoteDocumentModel) -> [String?] {
        var result: [String?] = document.layers.map(\.id)
        guard NotesWorkspaceModel.isMeeting(document), !document.isManual else { return result }
        let notes = result.firstIndex { $0 == "notes" }.map { $0 + 1 } ?? 0
        result.insert(nil, at: min(notes, result.count))
        return result
    }

    /// One segment as it is drawn: a layer, My notes (`layer` is `nil`), or Actions, which is not a text of the note.
    private enum Segment: Hashable {
        case text(layer: String?)
        case actions
    }

    private var shownSegments: [Segment] {
        var result = Self.segments(of: document).map { Segment.text(layer: $0) }
        guard offersActions else { return result }
        let notes = result.firstIndex(of: .text(layer: "notes")).map { $0 + 1 } ?? 0
        result.insert(.actions, at: notes)
        return result
    }

    private func isOn(_ segment: Segment) -> Bool {
        if model.showsFullWindowActions { return segment == .actions }
        guard case .text(let layer) = segment else { return false }
        return layer == nil ? document.showsMine : (!document.showsMine && layer == document.layerID)
    }

    private func title(_ segment: Segment) -> String {
        switch segment {
        case .actions: ActionStrings.tabTitle
        case .text(let layer):
            layer.map { NoteDocumentModel.title(ofLayer: $0) } ?? NotePreviewView.title(of: .mine)
        }
    }

    private func choose(_ segment: Segment) {
        guard case .text(let layer) = segment else { return model.showFullWindowActions(document) }
        model.leaveFullWindowActions()
        if let layer { model.showLayer(layer, of: document) } else { model.showMyNotes(document) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(shownSegments, id: \.self) { segment in
                let isOn = isOn(segment)
                Button {
                    choose(segment)
                } label: {
                    Text(verbatim: title(segment))
                        .font(textSize.font(.callout, weight: isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? LintelBrand.ink : LintelBrand.secondaryText)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12 * textSize.scale)
                        .padding(.vertical, 2 * textSize.scale)
                        .background(isOn ? LintelBrand.card : Color.clear, in: LintelButtonMetrics.capsule)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(LintelBrand.fill, in: LintelButtonMetrics.capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Show", comment: "Accessibility label of the switch between a note's layers"))
    }
}

struct NoteWrapTrailingKey: LayoutValueKey {
    static let defaultValue = false
}

/// Lays its children out in rows, left to right, starting a new row when one does not fit (CSS `flex-wrap`).
struct NoteWrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(in: proposal.width ?? .infinity, subviews: subviews)
        let width =
            rows.map { $0.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max($0.count - 1, 0)) }.max() ?? 0
        let height =
            rows.reduce(CGFloat(0)) { $0 + (($1.map(\.size.height).max()) ?? 0) } + lineSpacing
            * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(in: bounds.width, subviews: subviews) {
            var x = bounds.minX
            let height = row.map(\.size.height).max() ?? 0
            for item in row {
                // The prototype's `.sp` spacer: a trailing item sits at the right end of its row.
                let left = subviews[item.index][NoteWrapTrailingKey.self] ? max(x, bounds.maxX - item.size.width) : x
                subviews[item.index].place(
                    at: CGPoint(x: left, y: y + (height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += height + lineSpacing
        }
    }

    private struct Item {
        var index: Int
        var size: CGSize
    }

    private func arrange(in width: CGFloat, subviews: Subviews) -> [[Item]] {
        var rows: [[Item]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].isEmpty ? size.width : used + spacing + size.width
            if needed > width, !rows[rows.count - 1].isEmpty {
                rows.append([])
                used = size.width
            } else {
                used = needed
            }
            rows[rows.count - 1].append(Item(index: index, size: size))
        }
        return rows
    }
}

/// The title of a manual note (`title_override`): a line you type over, in the header's face. It is written when
/// you press Return or leave the field, never on every key. Empty means "Untitled note" for a note you wrote.
struct NoteTitleField: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel
    let summary: NoteSummary
    @State private var draft: String
    /// The last words that were written: they hold the note no more, whenever the source says them back.
    @State private var saved: String?
    @FocusState private var focused: Bool
    @Environment(\.lintelTextSize) private var textSize

    init(model: NotesWorkspaceModel, document: NoteDocumentModel, summary: NoteSummary) {
        self.model = model
        self.document = document
        self.summary = summary
        _draft = State(initialValue: summary.title ?? "")
    }

    var body: some View {
        // A line field: it is as tall as its own letters, and a long title wraps to up to three lines. While it has
        // the cursor it is as tall as all of the title (at most 200 characters), so no further line shows under it.
        LintelLineField(
            String(localized: "Title", comment: "Accessibility label of a note's title field"), text: $draft,
            prompt: document.isManual
                ? Text("Untitled note", comment: "Notes: placeholder of a note's title field")
                : Text(verbatim: model.presentation.title(summary)),
            lines: focused ? 20 : 3
        )
        .textFieldStyle(.plain)
        .font(textSize.lintelFont(.screenTitle))
        .foregroundStyle(LintelBrand.ink)
        .focused($focused)
        .onSubmit(commit)
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        .onChange(of: summary.title) { _, title in if !focused { draft = title ?? "" } }
        .onDisappear(perform: commit)
        .holdsNote(document, while: draft != (summary.title ?? "") && draft != saved)
        .disabled(!model.canEditTitle(document))
        .accessibilityAddTraits(.isHeader)
    }

    private func commit() {
        let text = draft
        let document = document
        Task { if await model.setTitle(of: document, to: text) { saved = text } }
    }
}
