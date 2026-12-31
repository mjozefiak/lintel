import LintelKit
import LintelUI
import SwiftUI

/// The explorer's search field (prototype `.exs`).
struct ExplorerSearchField: View {
    let model: NotesWorkspaceModel
    @Environment(\.lintelTextSize) private var textSize
    @FocusState private var focused: Bool
    @Environment(\.notesCompact) private var compact

    private var prompt: Text {
        // A narrow list has no room for "Szukaj w dyktowaniach" at the largest text size; the heading already says
        // what is searched.
        guard !compact else {
            return Text("Search", comment: "Explorer: short placeholder of the search field in a narrow window")
        }
        switch model.collection {
        case .dictations:
            return Text(
                "Search dictations", comment: "Explorer: placeholder of the search field in the Dictations list")
        case .meetings:
            return Text("Search meetings", comment: "Explorer: placeholder of the search field in the Meetings list")
        case .voice:
            return Text(
                "Search voice notes", comment: "Explorer: placeholder of the search field in the Voice Notes list")
        case .all: return Text("Search notes", comment: "Explorer: placeholder of the search field")
        }
    }

    private func points(_ value: CGFloat) -> CGFloat { NoteStackedExplorer.points(value, stacked: compact) }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: LintelSpacing.s) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
                // A click on the glass puts the cursor in the field, as a system search field does.
                .onTapGesture { focused = true }
            // A line field kept to one line: it is as tall as its own letters, whatever other fields are on screen.
            LintelLineField(
                String(localized: "Search notes", comment: "Accessibility label of the explorer's search field"),
                text: $model.searchText, prompt: prompt, lines: 1
            )
            .textFieldStyle(.plain)
            // The field's layout height is 15 × scale and the row is 18 × scale, so a centred field starts at
            // row top + 1.5 × scale: at 1x, whole-point rounding puts Medium exactly on a half point and XL 0.05 pt
            // from one, so a tiny layout shift can move the field by a point (on CI the placeholder was drawn a
            // point higher than the golden: a hypothesis, not a reproduced cause).
            // A 15.1 × scale frame, bottom aligned, draws the same field frame as the old centred field at 1x and
            // on a 2x display (measured in NoteListView: 0 px difference at every text size), and keeps it still
            // when the layout shifts by ±0.05 pt at both scales. The margin is small: at 1x Medium moves at a
            // shift of -0.051 pt, at 2x Small at +0.055 pt. A 15.5 × scale frame was rejected: at 2x it moved the
            // field a point down at every text size. The goldens stay unchanged.
            .frame(height: 15.1 * textSize.scale, alignment: .bottom)
            .focused($focused)
            .foregroundStyle(LintelBrand.ink)
            .onExitCommand { Task { await model.clearSearch() } }
            if !model.searchText.isEmpty {
                Button {
                    Task { await model.clearSearch() }
                } label: {
                    Image(systemName: "xmark")
                        .font(textSize.font(.caption1, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text("Clear search", comment: "Accessibility label of the search field's clear button"))
            }
        }
        .font(textSize.font(.callout))
        .foregroundStyle(LintelBrand.secondaryText)
        // The row keeps the same height whether or not the clear button is shown.
        .frame(minHeight: points(18 * textSize.scale))
        .padding(.horizontal, LintelSpacing.m * textSize.scale)
        .padding(.vertical, points(6 * textSize.scale))
        .background(LintelBrand.fill, in: LintelButtonMetrics.capsule)
        .padding(.horizontal, 10 * textSize.scale)
        .padding(.vertical, points(6 * textSize.scale))
        // A short pause, so typing does not list on every key.
        .task(id: model.searchText) {
            if model.searchText.isEmpty {
                await model.runSearch()
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { await model.runSearch() }
        }
    }
}
