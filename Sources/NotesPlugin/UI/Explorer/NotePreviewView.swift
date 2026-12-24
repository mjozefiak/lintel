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

    /// The side margin of everything in the preview.
    private var gutter: CGFloat { (compact ? 14 : 24) * textSize.scale }

    var body: some View {
        Group {
            if let id = model.explorer.selection {
                Group {
                    if let document = model.previewDocument {
                        // A narrow section is short too: the whole preview scrolls (title, tabs and text together)
                        // instead of being cut off at the window's edge.
                        if compact {
                            ScrollView { content(id: id, document: document) }
                                .scrollBounceBehavior(.basedOnSize)
                        } else {
                            content(id: id, document: document)
                        }
                    } else {
                        NoteSkeletonDocument()
                    }
                }
                .id(id)
                .task(id: id) { await model.loadPreview(id) }
            } else if model.screen == .list {
                EmptyStateView(
                    message: Text("Select a note to read it here.", comment: "Preview: nothing is selected"))
            } else {
                // An empty, loading or locked list says it all; the preview has nothing to add.
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LintelBrand.windowBackground)
        .environment(\.notesCompact, compact)
        .hiddenContent(model.hidesContent)
    }

    @ViewBuilder private func content(id: NoteItemID, document: NoteDocumentModel) -> some View {
        switch document.phase {
        case .loading:
            NoteSkeletonDocument()
        case .unavailable:
            EmptyStateView(
                message: Text(
                    "Lintel couldn’t read this note. Nothing was deleted.",
                    comment: "Preview: the source did not answer"),
                actionTitle: Text("Try Again", comment: "Notes: tries the failed step again")
            ) {
                Task { await model.loadContent(id) }
            }
        case .gone:
            EmptyStateView(
                message: Text("This note is no longer there.", comment: "Preview: the note was removed"))
        case .loaded:
            loaded(id: id, document: document)
        }
    }

    private func isMeeting(_ document: NoteDocumentModel) -> Bool { NotesWorkspaceModel.isMeeting(document) }

    private func showsMine(_ document: NoteDocumentModel) -> Bool {
        isMeeting(document) && model.previewTab == .mine
    }

    @ViewBuilder private func loaded(id: NoteItemID, document: NoteDocumentModel) -> some View {
        let notice = model.previewNotice(document)
        VStack(alignment: .leading, spacing: 0) {
            header(document, showsText: notice == nil && !showsMine(document) && actions?.isSelected != true)
            if isMeeting(document) { tabs(document) }
            if isMeeting(document), let actions, actions.isSelected {
                actionsTab(actions)
            } else if let notice {
                self.notice(problem(notice, id: id))
            } else if showsMine(document) {
                if let pad = document.myNotes {
                    MyNotesEditor(model: model, document: document, pad: pad).id(ObjectIdentifier(pad))
                } else {
                    Color.clear.task { model.prepareMyNotes(document) }
                }
            } else {
                blocks(document)
            }
        }
    }

    // MARK: Header and tabs

    /// - Parameter showsText: Copy is offered only while the text it would copy is the text on screen.
    private func header(_ document: NoteDocumentModel, showsText: Bool) -> some View {
        let titleText = Text(verbatim: model.shown(title(document)))
            .font(textSize.font(.title2, weight: .semibold))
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
        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 8 * textSize.scale) {
                    titleText
                    buttons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8 * textSize.scale) {
                    titleText
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .padding(.horizontal, gutter)
        .padding(.top, 16 * textSize.scale)
        .padding(.bottom, 8 * textSize.scale)
    }

    private func title(_ document: NoteDocumentModel) -> String {
        guard let summary = document.summary else { return "" }
        return model.presentation.title(summary)
    }

    private func tabs(_ document: NoteDocumentModel) -> some View {
        WrappingRow(spacing: 4 * textSize.scale, lineSpacing: 2 * textSize.scale) {
            ForEach(PreviewTab.allCases, id: \.self) { tab in
                tabButton(Self.title(of: tab), isSelected: actions?.isSelected != true && model.previewTab == tab) {
                    actions?.select(false)
                    model.selectPreviewTab(tab)
                }
                if tab == .notes, let actions {
                    tabButton(ActionStrings.tabTitle, isSelected: actions.isSelected) { actions.select(true) }
                }
            }
        }
        .padding(.horizontal, gutter - 4 * textSize.scale)
        .padding(.bottom, 6 * textSize.scale)
    }

    private func tabButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(textSize.font(.callout, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? LintelBrand.ink : LintelBrand.secondaryText)
                .padding(.horizontal, 10 * textSize.scale)
                .padding(.vertical, 4 * textSize.scale)
                .background(
                    isSelected ? LintelBrand.windowSelectionTint : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func actionsTab(_ actions: NotePreviewActions) -> some View {
        let tab = actions.content().padding(.horizontal, gutter).padding(.vertical, 8 * textSize.scale)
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

    @ViewBuilder private func blocks(_ document: NoteDocumentModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if compact {
                blockList(document)
            } else {
                ScrollView { blockList(document) }
            }
            if actions?.taskAccessory != nil, model.previewTab == .notes {
                ActionFootnote(symbol: "cursorarrow", text: ActionStrings.hoverHint)
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 8 * textSize.scale)
            }
        }
        .environment(\.noteTaskAccessory, actions?.taskAccessory)
    }

    private func blockList(_ document: NoteDocumentModel) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(document.blocks) { block in
                NoteBlockRow(
                    document: document, block: block,
                    previous: block.index > 0 && block.index - 1 < document.blocks.count
                        ? document.blocks[block.index - 1] : nil)
            }
            if document.blocks.isEmpty {
                Text("This note has no text yet.", comment: "Document: the shown layer has no text")
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .padding(.leading, 5.4 * 12.5 * textSize.scale)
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
        var failed = false
        var isWriting = false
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

    private func notice(_ problem: Problem) -> some View {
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
            if let title = problem.buttonTitle, let perform = problem.perform {
                Button(action: perform) { Text(verbatim: title) }
                    .buttonStyle(LintelSecondaryButtonStyle())
            }
        }
        .padding(.horizontal, gutter)
        .padding(.vertical, 12 * textSize.scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }
}

/// A row that wraps onto more lines when its children do not fit the width, left aligned. It measures like an
/// `HStack` while everything fits, so the wide layout does not change.
struct WrappingRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func lines(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            // A child wider than the row wraps its own words instead of reaching past the edge.
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width, width.isFinite {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if x > 0 && x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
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
