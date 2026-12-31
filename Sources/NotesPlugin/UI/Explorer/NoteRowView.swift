import LintelKit
import LintelUI
import SwiftUI

/// One note in the list (spec "Layout"): the type ring, the title (up to three lines, never cut to one), the meta
/// line with the word for the kind, the time at the right and, for a note that is being worked on or needs
/// attention, the state in words beside its ring. In a narrow list the time starts the meta line, so the title has
/// the row's whole width (LIN-144). Verdigris marks only the selection and live rings.
struct NoteRowView: View {
    let model: NotesWorkspaceModel
    /// The row as the list passed it; the body reads the model's current copy (`current`).
    let listed: NoteRow
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var stacked
    /// Whether the list has the keyboard focus: the selected row then carries a ring, so a keyboard user sees where
    /// ↑ / ↓ act.
    @Environment(\.explorerListFocused) private var listFocused
    /// Set by `NoteListView` when its column is too narrow for the time beside the title.
    @Environment(\.explorerListNarrow) private var narrow

    init(model: NotesWorkspaceModel, row: NoteRow) {
        self.model = model
        self.listed = row
    }

    /// The model's row of this id. A lazy list can keep a row view and redraw it (its selection changed) with the
    /// value it was first given, so a search that kept the row lost its snippet (QA of #348, minor 3); reading the
    /// model's rows ties the body to every new listing.
    private var row: NoteRow { model.row(for: listed.id) ?? listed }

    private var isSelected: Bool { model.highlights(listed.id) }

    private func points(_ value: CGFloat) -> CGFloat { NoteStackedExplorer.points(value, stacked: stacked) }

    var body: some View {
        let row = row
        let text = ExplorerRowText(presentation: model.presentation)
        let state = text.state(of: row)
        let snippet = model.snippetText(of: row)
        let time = text.time(row.summary)
        let detail = Self.detailColor(isSelected: isSelected)
        HStack(alignment: .top, spacing: 10 * textSize.scale) {
            LintelRing(
                model.ring(of: listed.id, otherwise: state.ring), mark: ExplorerRowText.mark(row.summary),
                baseSize: 18
            )
            .padding(.top, 1 * textSize.scale)
            VStack(alignment: .leading, spacing: points(2 * textSize.scale)) {
                Text(verbatim: model.shownTitle(of: row))
                    .font(textSize.lintelFont(.bodyMedium))
                    .foregroundStyle(LintelBrand.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let snippet {
                    let query = model.searchQuery?.raw ?? ""
                    Text(
                        HighlightedSnippet.make(
                            NoteRowPresentation.focusedSnippet(snippet, query: query), query: query,
                            isSelected: isSelected)
                    )
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(detail)
                    .lineLimit(2)
                    if narrow { detailLine(time, color: detail) }
                } else {
                    // The time is part of the line when narrow, so the line may take one more.
                    detailLine(
                        narrow ? "\(time) · \(text.meta(row.summary))" : text.meta(row.summary), color: detail,
                        lines: narrow ? 3 : 2)
                }
                if let words = state.text {
                    Text(verbatim: words)
                        .font(Font(NSFont.systemFont(ofSize: textSize.pointSize(.supporting), weight: .medium)))
                        .foregroundStyle(Self.stateColor(state.level, isSelected: isSelected))
                        .lineLimit(2)
                }
            }
            // Narrow, the text takes the whole row; beside the time it is as wide as its lines.
            .frame(maxWidth: narrow ? .infinity : nil, alignment: .leading)
            if !narrow {
                // No room of its own: the row's spacing on both sides already parts the time from the title, and at
                // Small the default list has no points to spare beside an always-shown scroll bar.
                Spacer(minLength: 0)
                detailLine(time, color: detail)
                    .padding(.top, 2 * textSize.scale)
            }
        }
        .padding(.horizontal, 10 * textSize.scale)
        .padding(.vertical, points(7 * textSize.scale))
        .background(
            isSelected ? LintelBrand.windowSelectionTint : Color.clear,
            in: RoundedRectangle(cornerRadius: LintelRadius.row)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LintelRadius.row)
                .strokeBorder(isSelected ? LintelBrand.accent : Color.clear, lineWidth: listFocused ? 2 : 0)
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 6 * textSize.scale)
        .padding(.vertical, 1)
        .onTapGesture(count: 2) { model.open(row.id) }
        .onTapGesture { model.click(row: row.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.spokenLabel(row, model: model)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(Text("Shows the note. Return opens it.", comment: "Accessibility hint of a list row"))
        .accessibilityAction { model.select(row: row.id) }
        .accessibilityAction(named: Text("Open", comment: "Opens the note in the full window")) {
            model.open(row.id)
        }
        .contextMenu {
            Button {
                model.open(row.id)
            } label: {
                Text("Open", comment: "Opens the note in the full window")
            }
            if NoteCollection.isDictation(row) {
                Button {
                    Task { await model.makeNote(from: row.id) }
                } label: {
                    Text("Make note", comment: "Full window and explorer: copies a dictation into a new note")
                }
                .disabled(!model.canMakeNote(row.id))
            }
            if model.canDelete(row.id) {
                Button(role: .destructive) {
                    Task { await model.requestDelete(row.id) }
                } label: {
                    Text("Delete…", comment: "Explorer: deletes the note after a confirmation")
                }
            }
        }
    }

    /// A time, a meta line or a snippet's time: digits of equal width, so times line up down the list.
    private func detailLine(_ value: String, color: Color, lines: Int? = nil) -> some View {
        Text(verbatim: value)
            .font(textSize.lintelFont(.supporting))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(lines)
    }

    /// The snippet, the meta line and the time. `secondaryText` is under 4.5:1 on the selected row, so `ink` there.
    static func detailColor(isSelected: Bool) -> Color {
        isSelected ? LintelBrand.ink : LintelBrand.secondaryText
    }

    /// The state's words; on the selected row `ink`, and the ring keeps the state's colour.
    static func stateColor(_ level: NoteStateLevel, isSelected: Bool) -> Color {
        guard !isSelected else { return LintelBrand.ink }
        return switch level {
        case .quiet, .active: LintelBrand.secondaryText
        case .attention: LintelBrand.statusAttention
        case .error: LintelBrand.statusError
        }
    }

    /// What VoiceOver reads for a row: built from the note alone, so it is the same in the wide and narrow layouts.
    static func spokenLabel(_ row: NoteRow, model: NotesWorkspaceModel) -> String {
        ExplorerRowText(presentation: model.presentation).accessibilityLabel(
            row, snippet: model.snippetText(of: row), title: model.shownTitle(of: row), now: model.environment.now())
    }
}

extension EnvironmentValues {
    /// Set by `NoteListView` while its list has the keyboard focus.
    @Entry var explorerListFocused = false
    /// Set by `NoteListView` for a column too narrow for the time beside the title.
    @Entry var explorerListNarrow = false
}

/// A search hit's snippet with the query's words marked (the selection tint, bold; accent text, `ink` on the selected
/// row).
enum HighlightedSnippet {
    @MainActor
    static func make(_ snippet: String, query: String, isSelected: Bool) -> AttributedString {
        var text = AttributedString(snippet)
        for range in NoteRowPresentation.highlightRanges(in: snippet, query: query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: text),
                let upper = AttributedString.Index(range.upperBound, within: text)
            else { continue }
            text[lower..<upper].backgroundColor = LintelBrand.windowSelectionTint
            text[lower..<upper].foregroundColor = isSelected ? LintelBrand.ink : LintelBrand.accentText
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}
