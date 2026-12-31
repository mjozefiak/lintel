import LintelKit
import LintelUI
import SwiftUI

extension NotesWorkspaceModel {
    /// What is said while a source has not answered: still waiting for it, or, once it is given up on, that some
    /// notes are missing.
    enum LateNotice: Equatable {
        case reading(searching: Bool)
        case missing

        var sentence: String {
            switch self {
            case .reading(searching: true):
                String(localized: "Still searching…", comment: "Notes: a search is still waiting for some notes")
            case .reading(searching: false):
                String(localized: "Still loading…", comment: "Notes: the list is still waiting for some notes")
            case .missing:
                String(
                    localized: "Couldn’t read some of your notes.", comment: "Start: a source of notes did not answer")
            }
        }
    }

    var lateNotice: LateNotice? {
        // A short wait says nothing; a source that is given up is said at once.
        if late.isAwaited { return late.isSlow ? .reading(searching: isSearching) : nil }
        if loadState == .loaded, !unavailable.isEmpty { return .missing }
        return nil
    }

    /// Whether the empty preview asks to pick a note: not beside a list that has none.
    var offersSelection: Bool { screen == .list && !rows.isEmpty }

    /// With nothing to show yet, the status bar says it where "Opening notes…" stands.
    var lateStatusLine: StatusLine? {
        guard case .reading? = lateNotice, screen == .loading, let sentence = lateNotice?.sentence else { return nil }
        return StatusLine(kind: .busy(progress: nil), text: sentence)
    }

    /// The sentence VoiceOver is told now: each one once, until every source has answered again.
    func lateAnnouncement() -> String? {
        guard let sentence = lateNotice?.sentence, late.said.insert(sentence).inserted else { return nil }
        return sentence
    }
}

/// The line's own place under the last row, while the list is no longer than its column.
struct LateNoteInList: View {
    let model: NotesWorkspaceModel
    @Environment(\.lateNoteIsPinned) private var isPinned

    var body: some View {
        if !isPinned, let notice = model.lateNotice {
            LateNoteBlock(model: model, notice: notice, showsLine: false)
        }
    }
}

/// In a list longer than its column the line stays at the bottom of the column, in sight. It takes room below the
/// list instead of lying over it, so the last row can be scrolled wholly above it and no row moves.
struct PinsLateNote: ViewModifier {
    let model: NotesWorkspaceModel
    @State private var isPinned = false

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
                .environment(\.lateNoteIsPinned, isPinned)
                // How much longer the list is than its column. The line adds its height to the rows or takes it
                // from the column, so the number is the same pinned and not: pinning cannot undo itself.
                .onScrollGeometryChange(for: CGFloat.self) { list in
                    list.contentSize.height + list.contentInsets.top + list.contentInsets.bottom
                        - list.containerSize.height
                } action: { _, excess in
                    isPinned = excess > 0.5
                }
            if isPinned, let notice = model.lateNotice {
                LateNoteBlock(model: model, notice: notice, showsLine: true)
                    .background(LintelBrand.windowBackground)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var lateNoteIsPinned = false
}

/// The line with the room of the rule above it, drawn or not, so both places are equally tall.
struct LateNoteBlock: View {
    let model: NotesWorkspaceModel
    let notice: NotesWorkspaceModel.LateNotice
    let showsLine: Bool

    var body: some View {
        VStack(spacing: 0) {
            LintelDivider().opacity(showsLine ? 1 : 0)
            LateNoteRow(model: model, notice: notice)
        }
    }
}

/// A note that is being read. One whose late source's earlier text was dropped says, once the wait is long, what the
/// list says about it.
struct NoteWaitingView: View {
    let model: NotesWorkspaceModel
    let document: NoteDocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if document.isAwaited, let notice = model.lateNotice { LateNoteRow(model: model, notice: notice) }
            NoteSkeletonDocument()
        }
    }
}

/// The words about sources that have not answered (LIN-144).
struct LateNoteRow: View {
    let model: NotesWorkspaceModel
    let notice: NotesWorkspaceModel.LateNotice
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var compact

    var body: some View {
        Group {
            switch notice {
            case .reading: sentence
            case .missing:
                // The button stands beside the sentence; in a narrow window and at Extra Large, under it.
                if compact || textSize == .extraLarge {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8 * textSize.scale) {
                            // The sentence may wrap beside the button down to this width.
                            sentence.frame(
                                idealWidth: 110 * textSize.scale, maxWidth: .infinity, alignment: .leading)
                            retry
                        }
                        stacked
                    }
                }
            }
        }
        .padding(.horizontal, 16 * textSize.scale)
        .padding(.vertical, 8 * textSize.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 8 * textSize.scale) {
            sentence
            retry
        }
    }

    private var sentence: some View {
        Text(verbatim: notice.sentence)
            .font(textSize.font(.callout))
            .foregroundStyle(notice == .missing ? LintelBrand.ink : LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var retry: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Text("Try Again", comment: "Notes: tries the failed step again")
        }
        .buttonStyle(LintelSecondaryButtonStyle())
    }
}
