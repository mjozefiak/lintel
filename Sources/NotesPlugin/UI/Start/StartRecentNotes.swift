import LintelKit
import LintelUI
import SwiftUI

/// "Last notes" (mockup `.hl`): the newest notes and meetings, one button each, with the explorer's own title, time
/// and facts. A source that did not answer leaves what did and says so under it.
struct StartRecentNotes: View {
    let block: StartModel.Block<[NoteRow]>
    let now: Date
    let presentation: NoteRowPresentation
    let shown: (String) -> String
    let open: (NoteKey) -> Void
    let retry: () -> Void

    @Environment(\.lintelTextSize) private var textSize

    private var text: ExplorerRowText { ExplorerRowText(presentation: presentation) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Last notes", comment: "Start: heading of the newest notes")
                .font(textSize.lintelFont(.sectionTitle))
                .foregroundStyle(LintelBrand.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, LintelSpacing.s * textSize.scale)
            switch block {
            case .loading: skeleton
            case .ready(let rows):
                list(rows)
                if rows.isEmpty {
                    Text("No notes yet.", comment: "Start: there are no notes to list, only dictations")
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                }
            case .failed(let rows):
                list(rows)
                StartFailedBlock(
                    message: Text(
                        "Couldn’t read some of your notes.", comment: "Start: a source of notes did not answer"),
                    retry: retry
                )
                .padding(.top, LintelSpacing.s * textSize.scale)
            }
        }
    }

    @ViewBuilder private func list(_ rows: [NoteRow]) -> some View {
        ForEach(rows) { row in
            LintelDivider()
            button(row)
        }
        if !rows.isEmpty { LintelDivider() }
    }

    private func button(_ row: NoteRow) -> some View {
        let state = text.state(of: row)
        let title = shown(presentation.title(row.summary))
        let meta = StartContent.meta(row.summary, now: now, text: text)
        return Button {
            open(row.id.key)
        } label: {
            HStack(spacing: LintelSpacing.m * textSize.scale) {
                icon(row, ring: state.ring)
                    .frame(width: 18 * textSize.scale)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title)
                        .font(textSize.lintelFont(.bodyMedium))
                        .foregroundStyle(LintelBrand.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: meta)
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let words = state.text {
                        Text(verbatim: words)
                            .font(textSize.lintelFont(.supportingStrong))
                            .foregroundStyle(color(state.level))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9 * textSize.scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [title, meta, state.text].compactMap { $0 }.joined(separator: ", ")))
    }

    /// A note you wrote has the document symbol; a recording has its ring.
    @ViewBuilder private func icon(_ row: NoteRow, ring: LintelRingState) -> some View {
        if row.summary.kind == .manual {
            Image(systemName: "note.text")
                .font(textSize.lintelFont(.body))
                .foregroundStyle(LintelBrand.secondaryText)
        } else {
            LintelRing(ring, mark: ExplorerRowText.mark(row.summary), baseSize: 16)
        }
    }

    private func color(_ level: NoteStateLevel) -> Color {
        switch level {
        case .quiet, .active: LintelBrand.secondaryText
        case .attention: LintelBrand.statusAttention
        case .error: LintelBrand.statusError
        }
    }

    private var skeleton: some View {
        VStack(spacing: 0) {
            ForEach(0..<StartContent.recentCount, id: \.self) { _ in
                LintelDivider()
                VStack(alignment: .leading, spacing: 0) {
                    NoteSkeletonBar(width: 0.6)
                    NoteSkeletonBar(width: 0.35)
                }
                .padding(.vertical, 9 * textSize.scale)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            LintelDivider()
        }
        .accessibilityElement(children: .ignore)  // static: nothing to press
        .accessibilityLabel(Text("Loading notes", comment: "Accessibility label while the notes are read"))
    }
}

/// What a block of Start says when it could not be read, with the way to try again.
struct StartFailedBlock: View {
    let message: Text
    let retry: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.s * textSize.scale) {
            message
                .font(textSize.lintelFont(.supporting))
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: retry) {
                Text("Try Again", comment: "Notes: tries the failed step again")
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
    }
}
