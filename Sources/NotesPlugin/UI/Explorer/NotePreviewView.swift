import LintelKit
import LintelUI
import SwiftUI

/// The Actions tab in a meeting's preview, after Notes (spec `2026-12-09-post-meeting-actions`). The section passes
/// one only while actions are on; the running app does not yet.
struct NotePreviewActions {
    var isSelected: Bool
    var select: @MainActor (Bool) -> Void = { _ in }
    /// `false` draws the whole tab at its own height, for the gallery.
    var scrolls = true
    /// The mark of a task with an action, in the Notes tab.
    var taskAccessory: NoteTaskAccessory?
    var content: @MainActor () -> AnyView
}

/// The preview of the selected note (spec "Layout", phases 3a and 3b): the notes, My notes (the user's own pad,
/// `MyNotesEditor`) and the transcript of a meeting as tabs; the cleaned text of a dictation and the text of a note you wrote without tabs.
/// It reads the same `NoteDocumentModel` a tab would use, so nothing is read twice. A failed or switched-off set of
/// notes says so in words, and "Try Again" appears only when a recorder can really write them again.
struct NotePreviewView: View {
    let model: NotesWorkspaceModel
    /// The preview sits under the list in a narrow section (`NotesPaneLayout.isCompact`): smaller side margins and
    /// the title's buttons under it, so nothing is cut off.
    var compact = false
    /// The Actions tab of a meeting; `nil` while there are no actions to offer (today: always).
    var actions: NotePreviewActions?
    @Environment(\.lintelTextSize) private var textSize
    /// The preview's width as laid out (unmeasured: wide). The section decides it, so the header's arrangement
    /// cannot change it back.
    @State private var width = CGFloat.infinity

    /// A preview narrower than this (times the text scale) is narrow: the title's buttons go under it and the tabs
    /// stand closer, so no word breaks.
    static let headerRowMinimumWidth: CGFloat = 420

    /// A preview narrower than this (times the text scale) has the smaller title and margins, so an ordinary meeting
    /// title is one line. An 880 pt window leaves the preview 421 pt at Medium: there the margins (48), Open and
    /// Copy in Polish (157), the spacing (8) and "Spotkanie 30 paź o 23:59" (204) still stand beside each other.
    static let largeTitleMinimumWidth: CGFloat = 460

    /// Whether a preview `width` pt wide is narrow; a stacked one (`compact`) always is.
    static func isNarrow(width: CGFloat, compact: Bool, textScale: CGFloat) -> Bool {
        compact || width < headerRowMinimumWidth * textScale
    }

    /// Whether the title is `.columnTitle`, with the smaller margins; every narrow preview has it.
    static func hasSmallTitle(width: CGFloat, compact: Bool, textScale: CGFloat) -> Bool {
        compact || width < largeTitleMinimumWidth * textScale
    }

    /// The side margin of everything in the preview, in points at Medium.
    static func sideMargin(width: CGFloat, compact: Bool, textScale: CGFloat) -> CGFloat {
        if compact { return 14 }
        return hasSmallTitle(width: width, compact: false, textScale: textScale) ? LintelSpacing.xl : LintelSpacing.xxl
    }

    private var isNarrow: Bool { Self.isNarrow(width: width, compact: compact, textScale: textSize.scale) }
    private var hasSmallTitle: Bool {
        Self.hasSmallTitle(width: width, compact: compact, textScale: textSize.scale)
    }
    private var sideMargin: CGFloat { Self.sideMargin(width: width, compact: compact, textScale: textSize.scale) }
    private var gutter: CGFloat { sideMargin * textSize.scale }

    var body: some View {
        Group {
            if let id = model.explorer.selection {
                Group {
                    if let document = model.previewDocument {
                        // A narrow section is short too: the whole preview scrolls (title, tabs and text together)
                        // instead of being cut off at the window's edge.
                        if compact {
                            ScrollViewReader { proxy in
                                ScrollView { content(id: id, document: document, proxy: proxy) }
                                    .scrollBounceBehavior(.basedOnSize)
                            }
                        } else {
                            content(id: id, document: document, proxy: nil)
                        }
                    } else {
                        NoteSkeletonDocument()
                    }
                }
                .id(id)
                .task(id: id) { await model.loadPreview(id) }
            } else if model.offersSelection {
                EmptyStateView(
                    figure: .none,
                    message: Text("Select a note to read it here.", comment: "Preview: nothing is selected"))
            } else {
                // An empty, loading or locked list says it all; the preview has nothing to add.
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .lintelColumnFill()
        .environment(\.notesCompact, compact)
        .environment(\.noteTextMargins, NoteTextMargins(leading: sideMargin, trailing: sideMargin))
        .hiddenContent(model.hidesContent)
    }

    /// - Parameter proxy: the scroll view around the whole preview, in a stacked section.
    @ViewBuilder private func content(
        id: NoteItemID, document: NoteDocumentModel, proxy: ScrollViewProxy?
    ) -> some View {
        // With My notes there a wait keeps the tabs, so the field can be gone back to.
        switch document.drawnPhase(showingPad: isMeeting(document)) {
        case .loading:
            NoteWaitingView(model: model, document: document)
        case .unavailable:
            unreadable { await model.loadContent(id) }
        case .gone:
            EmptyStateView(
                figure: .symbol("questionmark.folder"),
                message: Text("This note is no longer there.", comment: "Preview: the note was removed"))
        case .loaded:
            loaded(id: id, document: document, proxy: proxy)
        }
    }

    private func unreadable(retry: @escaping @MainActor () async -> Void) -> some View {
        EmptyStateView(
            figure: .symbol("exclamationmark.triangle"),
            message: Text(
                "Lintel couldn’t read this note. Nothing was deleted.",
                comment: "Preview: the source did not answer"),
            actionTitle: Text("Try Again", comment: "Notes: tries the failed step again")
        ) {
            Task { await retry() }
        }
    }

    private func isMeeting(_ document: NoteDocumentModel) -> Bool { NotesWorkspaceModel.isMeeting(document) }

    private func showsMine(_ document: NoteDocumentModel) -> Bool {
        isMeeting(document) && model.previewTab == .mine
    }

    @ViewBuilder private func loaded(
        id: NoteItemID, document: NoteDocumentModel, proxy: ScrollViewProxy?
    ) -> some View {
        let notice = model.previewNotice(document)
        VStack(alignment: .leading, spacing: 0) {
            header(document, showsText: notice == nil && !showsMine(document) && actions?.isSelected != true)
            if isMeeting(document) {
                NotePreviewTabs(tabs: Self.tabs(model: model, actions: actions), inset: gutter, tight: isNarrow)
            }
            if isMeeting(document), let actions, actions.isSelected {
                actionsTab(actions, of: document)
            } else if document.isAwaited, !showsMine(document) {
                if document.gaveUp {
                    unreadable { await model.retryContent(id) }
                } else {
                    NoteWaitingView(model: model, document: document)
                }
            } else if let notice {
                self.notice(problem(notice, id: id))
            } else if let said = document.summary?.notice {
                // The source's own sentence about the note, above what there is of its text.
                self.notice(problem(said, id: id), fills: document.blocks.isEmpty)
                if !document.blocks.isEmpty { blocks(document, proxy: proxy) }
            } else if showsMine(document) {
                if let pad = document.myNotes {
                    MyNotesEditor(model: model, document: document, pad: pad).id(ObjectIdentifier(pad))
                } else {
                    Color.clear.task { model.prepareMyNotes(document) }
                }
            } else {
                NoteLayerNotices(layer: document.selectedLayer, leading: gutter, trailing: gutter)
                blocks(document, proxy: proxy)
            }
        }
    }

    // MARK: Header and tabs

    /// - Parameter showsText: Copy is offered only while the text it would copy is the text on screen.
    private func header(_ document: NoteDocumentModel, showsText: Bool) -> some View {
        let titleText = Text(verbatim: model.shown(title(document)))
            // A smaller preview has no room for a title in the large size.
            .font(textSize.lintelFont(hasSmallTitle ? .columnTitle : .screenTitle))
            .foregroundStyle(LintelBrand.ink)
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(3)
            .accessibilityAddTraits(.isHeader)
        let buttons = HStack(spacing: 8 * textSize.scale) {
            Button {
                model.open(document.id)
            } label: {
                Text("Open", comment: "Preview: opens the note in the full window")
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            // Without text there is nothing to copy; the button is left out rather than shown disabled with no reason.
            if showsText, let text = document.markdown {
                Button {
                    NoteClipboard.copy(text, to: model.environment.pasteboard)
                } label: {
                    Text("Copy", comment: "Preview: copies the note as Markdown")
                }
                .buttonStyle(LintelSecondaryButtonStyle())
            }
        }
        .fixedSize()
        // Two lines at most here; the full window shows the whole line.
        let facts = document.summary.map {
            NoteFactsLine(model: model, summary: $0, speakers: document.speakers, lineLimit: 2)
        }
        return VStack(alignment: .leading, spacing: 8 * textSize.scale) {
            if isNarrow {
                titleText
                facts
                buttons
            } else {
                // With the small title the gap is one, not one on each side of the spacer.
                HStack(alignment: .firstTextBaseline, spacing: hasSmallTitle ? 0 : 8 * textSize.scale) {
                    titleText
                    Spacer(minLength: hasSmallTitle ? 8 * textSize.scale : 0)
                    buttons
                }
                // The column's whole width, under the buttons too.
                facts
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, gutter)
        .padding(.top, LintelSpacing.xl * textSize.scale)
        // Air over the tabs; without them the text's own padding follows.
        .padding(.bottom, (isMeeting(document) ? LintelSpacing.m : LintelSpacing.xs) * textSize.scale)
    }

    private func title(_ document: NoteDocumentModel) -> String {
        guard let summary = document.summary else { return "" }
        return model.presentation.title(summary)
    }

    /// The preview's tabs, in order; Actions stands after the notes while there are actions to offer.
    static func tabs(model: NotesWorkspaceModel, actions: NotePreviewActions?) -> [NotePreviewTabs.Tab] {
        var result: [NotePreviewTabs.Tab] = []
        for tab in PreviewTab.allCases {
            result.append(
                NotePreviewTabs.Tab(
                    title: title(of: tab), isSelected: actions?.isSelected != true && model.previewTab == tab
                ) {
                    actions?.select(false)
                    model.selectPreviewTab(tab)
                })
            if tab == .notes, let actions {
                result.append(
                    NotePreviewTabs.Tab(title: ActionStrings.tabTitle, isSelected: actions.isSelected) {
                        actions.select(true)
                    })
            }
        }
        return result
    }

    @ViewBuilder private func actionsTab(
        _ actions: NotePreviewActions, of document: NoteDocumentModel
    ) -> some View {
        let tab = actions.content().environment(\.noteHolder, document)
            .padding(.horizontal, gutter).padding(.vertical, 8 * textSize.scale)
        if compact || !actions.scrolls {
            tab
        } else {
            ScrollView { tab }
        }
    }

    /// A meeting always has the three tabs: what is missing from one is said inside it.
    static func title(of tab: PreviewTab) -> String {
        switch tab {
        case .notes: NoteDocumentModel.title(ofLayer: "notes")
        case .mine: String(localized: "My notes", comment: "Preview: the tab with your own notes")
        case .transcript: NoteDocumentModel.title(ofLayer: NoteDocumentModel.transcriptLayerID)
        }
    }

    // MARK: Body

    @ViewBuilder private func blocks(_ document: NoteDocumentModel, proxy: ScrollViewProxy?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if compact {
                blockList(document, proxy: proxy)
            } else {
                ScrollViewReader { proxy in
                    ScrollView { blockList(document, proxy: proxy) }
                }
                .modifier(TranscriptLayoutScope(document: document))
            }
            if actions?.taskAccessory != nil, model.previewTab == .notes {
                ActionFootnote(symbol: "cursorarrow", text: ActionStrings.hoverHint)
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 8 * textSize.scale)
            }
        }
        .environment(\.noteTaskAccessory, actions?.taskAccessory)
    }

    private func blockList(_ document: NoteDocumentModel, proxy: ScrollViewProxy?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TranscriptRows(document: document, proxy: proxy) { block in
                NoteBlockRow(
                    document: document, block: block,
                    previous: block.index > 0 && block.index - 1 < document.blocks.count
                        ? document.blocks[block.index - 1] : nil
                )
            }
            if document.blocks.isEmpty {
                Text("This note has no text yet.", comment: "Document: the shown layer has no text")
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .padding(.leading, gutter)
            }
        }
        .padding(.vertical, 8 * textSize.scale)
    }

    // MARK: States of the notes

    /// What replaces the notes: a sentence and maybe one button. Plain values, so the view stays simple.
    private struct Problem {
        var message: String
        var buttonTitle: String?
        var perform: (@MainActor () -> Void)?
        var secondTitle: String?
        var second: (@MainActor () -> Void)?
        var failed = false
        var isWriting = false
    }

    /// What the note's source says, with what can be done about it.
    private func problem(_ said: NoteNotice, id: NoteItemID) -> Problem {
        var result = Problem(message: String(localized: said.message), failed: model.previewRetryFailed)
        if said.canRetry {
            result.buttonTitle = String(localized: "Try Again", comment: "Notes: tries the failed step again")
            result.perform = { Task { await model.recognizeAgain(id) } }
        }
        if said.offersModels {
            result.secondTitle = NotesWorkspaceModel.openModelsTitle
            result.second = { model.environment.openModels() }
        }
        return result
    }

    /// The words and button of a notice; the choice of notice is `PreviewNotice.make`, tested without a view.
    private func problem(_ notice: PreviewNotice, id: NoteItemID) -> Problem {
        switch notice {
        case .failed(let canRetry):
            let text =
                canRetry
                ? String(
                    localized:
                        "Lintel couldn’t write the notes for this meeting. The recording and transcript are safe. Try again, or read the transcript.",
                    comment: "Preview: the notes failed and can be written again")
                : String(
                    localized:
                        "Lintel couldn’t write the notes for this meeting. The recording and transcript are safe. You can read the transcript.",
                    comment: "Preview: the notes failed and cannot be written from here")
            var result = Problem(message: text, failed: model.previewRetryFailed)
            if canRetry {
                result.buttonTitle = String(localized: "Try Again", comment: "Notes: tries the failed step again")
                result.perform = { Task { await model.retryNotes(id) } }
            }
            return result
        case .needsModel:
            return Problem(
                message: String(
                    localized: "Notes are written once Lintel has downloaded what it needs.",
                    comment: "Preview: the notes wait for a download"),
                buttonTitle: String(localized: "Download", comment: "Preview: opens the model download"),
                perform: { model.environment.openModels() })
        case .writing:
            return Problem(
                message: String(
                    localized: "Lintel is writing the notes.", comment: "Preview: the notes are being written"),
                isWriting: true)
        case .notesOff(let canWrite):
            // Without a recorder nothing here can write them; the sentence names the switch for new meetings.
            // There is no route from Notes to the Meetings pane yet (an owner question on #348).
            var result = Problem(
                message: canWrite
                    ? String(localized: "Notes are off for this meeting.", comment: "Preview: no notes were written")
                    : String(
                        localized:
                            "Notes are off for this meeting. For new meetings, turn on “Write notes after each meeting” in Settings → Meetings.",
                        comment: "Preview: no notes were written and they cannot be written from here"),
                failed: model.previewRetryFailed)
            if canWrite {
                result.buttonTitle = String(
                    localized: "Write Notes", comment: "Preview: writes the notes of a meeting that has none")
                result.perform = { Task { await model.retryNotes(id) } }
            }
            return result
        case .noText:
            return Problem(
                message: String(
                    localized: "This note has no text yet.", comment: "Document: the shown layer has no text"))
        }
    }

    /// - Parameter fills: `false` leaves the room under the sentence to the text of the note.
    private func notice(_ problem: Problem, fills: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            HStack(spacing: 10 * textSize.scale) {
                if problem.isWriting { LintelRing(.processing(progress: nil), baseSize: 18) }
                Text(verbatim: problem.message)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if problem.failed {
                Text(
                    "That didn’t finish. Nothing was changed.",
                    comment: "Notes: strip when an action of the source failed"
                )
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusError)
            }
            if problem.buttonTitle != nil || problem.secondTitle != nil {
                WrappingRow(spacing: 8 * textSize.scale, lineSpacing: 6 * textSize.scale) {
                    if let title = problem.buttonTitle, let perform = problem.perform {
                        Button(action: perform) { Text(verbatim: title) }
                            .buttonStyle(LintelSecondaryButtonStyle())
                    }
                    if let title = problem.secondTitle, let perform = problem.second {
                        Button(action: perform) { Text(verbatim: title) }
                            .buttonStyle(LintelSecondaryButtonStyle())
                    }
                }
            }
        }
        .padding(.horizontal, gutter)
        .padding(.vertical, 12 * textSize.scale)
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }
}

/// The tabs over the preview: capsules that wrap onto more lines when they do not fit.
struct NotePreviewTabs: View {
    struct Tab {
        var title: String
        var isSelected: Bool
        var select: @MainActor () -> Void
    }

    let tabs: [Tab]
    /// The preview's side margin, in points as laid out; the capsules start a little left of the title, so their
    /// words stand near it.
    let inset: CGFloat
    /// A narrow preview: less room between the words, so Transcript stays in the row.
    var tight = false
    @Environment(\.lintelTextSize) private var textSize

    private var gap: CGFloat { (tight ? LintelSpacing.xxs : LintelSpacing.xs) * textSize.scale }

    var body: some View {
        WrappingRow(spacing: gap, lineSpacing: LintelSpacing.xxs * textSize.scale) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { _, tab in button(tab) }
        }
        .padding(.horizontal, inset - LintelSpacing.xs * textSize.scale)
        // With the padding of what follows: about 18 pt to the first line under the tabs.
        .padding(.bottom, LintelSpacing.s * textSize.scale)
    }

    private func button(_ tab: Tab) -> some View {
        Button(action: tab.select) {
            Text(verbatim: tab.title)
                .font(textSize.lintelFont(tab.isSelected ? .bodyStrong : .body))
                .foregroundStyle(tab.isSelected ? LintelBrand.ink : LintelBrand.secondaryText)
                .padding(.horizontal, (tight ? LintelSpacing.s : LintelSpacing.m) * textSize.scale)
                .padding(.vertical, LintelSpacing.xs * textSize.scale)
                .background(
                    tab.isSelected ? LintelBrand.windowSelectionTint : Color.clear, in: LintelButtonMetrics.capsule
                )
                .contentShape([.interaction, .focusEffect], LintelButtonMetrics.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
    }
}

/// A row that wraps onto more lines when its children do not fit the width, left aligned. It measures like an
/// `HStack` while everything fits, so the wide layout does not change.
struct WrappingRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    /// Set on a child that belongs to the one before it: the two go to a new line together. Where they do not fit one
    /// line even alone, it goes under that child, and what follows starts a line of its own.
    struct KeptWithPrevious: LayoutValueKey {
        static let defaultValue = false
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        // A child wider than the row wraps its own words instead of reaching past the edge.
        let sizes = subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            guard size.width > width, width.isFinite else { return size }
            return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
        var endsLine = false
        for (index, size) in sizes.enumerated() {
            // What has to fit on this line: the child and those that belong to it.
            var needed = size.width
            var next = index + 1
            while next < sizes.count, subviews[next][KeptWithPrevious.self] {
                needed += spacing + sizes[next].width
                next += 1
            }
            // The row is placed at its own measured width rounded to the screen's pixels, which can be a fraction
            // of a point short: that is no reason to wrap the last child.
            let wraps = x > 0 && (endsLine || x + needed > width + 0.5)
            if wraps {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            // One that had to leave the child it belongs to keeps its line to itself.
            endsLine = wraps && subviews[index][KeptWithPrevious.self]
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = lines(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: min(result.size.width, proposal.width ?? .infinity), height: result.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = lines(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, result.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}
