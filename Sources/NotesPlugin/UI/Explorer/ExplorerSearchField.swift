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
        case .all: return Text("Search notes", comment: "Explorer: placeholder of the search field")
        }
    }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
            TextField(
                text: $model.searchText,
                prompt: prompt
            ) {
                Text("Search notes", comment: "Accessibility label of the explorer's search field")
            }
            .textFieldStyle(.plain)
            // The field's layout height is 15 × scale and the row is 18 × scale. Centred, its top sits at
            // row top + 1.5 × scale: exactly a half point at Medium, and 0.05 pt from a rounding boundary at XL.
            // Rounding to whole points can go either way, and on CI the placeholder was drawn a point higher
            // than the golden (a hypothesis, not a reproduced cause). A frame half a point taller, bottom
            // aligned, places the field 1.75 × scale below the row top: away from every boundary, with the
            // drawn frame the goldens have at every text size.
            .frame(height: 15.5 * textSize.scale, alignment: .bottom)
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
        .frame(minHeight: 18 * textSize.scale)
        .padding(.horizontal, 10 * textSize.scale)
        .padding(.vertical, 6 * textSize.scale)
        .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10 * textSize.scale)
        .padding(.vertical, 6 * textSize.scale)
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
