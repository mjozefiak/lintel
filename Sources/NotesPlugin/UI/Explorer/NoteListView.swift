import LintelKit
import LintelUI
import SwiftUI

/// The top of the list: the collection's name, "Record" while voice notes are on, and "New note". "Record" stands
/// beside the name only while both fit on one line: a narrow list broke the name and the button into letters.
struct NoteListHeader: View {
    let model: NotesWorkspaceModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let record = model.recordButton
        // The sentence about who else is recording always takes a line of its own.
        var isBusy = false
        if case .busy? = record { isBusy = true }
        return VStack(alignment: .leading, spacing: 0) {
            if let record, !isBusy {
                ViewThatFits(in: .horizontal) {
                    titleLine(beside: record)
                    stacked(record)
                }
            } else {
                stacked(record)
            }
        }
        // The title starts where the day headings do; "New note" ends where the search field does.
        .padding(.leading, LintelSpacing.l * textSize.scale)
        .padding(.trailing, 10 * textSize.scale)
        // Whole points above and below the round button (a whole number too), so the header's height never leaves
        // the search field under it on a half point (`searchFieldOffTheRoundingBoundary`).
        .padding(.top, (LintelSpacing.m * textSize.scale).rounded())
        .padding(.bottom, (LintelSpacing.xxs * textSize.scale).rounded())
        // Again when the plugin comes or goes.
        .task(id: model.activePlugins.contains(NoteCollection.voicePlugin)) { await model.followVoiceRecording() }
    }

    private func titleLine(beside record: VoiceRecordingState?) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: NoteListView.title(of: model.collection))
                .font(textSize.lintelFont(.columnTitle))
                .foregroundStyle(LintelBrand.ink)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let record { VoiceRecordButton(model: model, state: record) }
            NewNoteButton(model: model, style: .icon)
        }
    }

    private func stacked(_ record: VoiceRecordingState?) -> some View {
        VStack(alignment: .leading, spacing: 4 * textSize.scale) {
            titleLine(beside: nil)
            if let record { VoiceRecordButton(model: model, state: record) }
        }
    }
}

/// The list column of the explorer (spec "Layout"): the collection's name, the search field and "New note", the day
/// groups with their rows, and what the list says when there is nothing to list. ↑ / ↓ move the selection, Return
/// opens the note in the full window, ⌘⌫ deletes the selected note, Esc ends a search (`handleListKey`). Hide content
/// masks titles and drops snippets.
struct NoteListView: View {
    let model: NotesWorkspaceModel
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var stacked
    @FocusState private var listFocused: Bool

    /// Set by the section from `NotesWorkspaceModel.paneWidth` (a dragged width, else the default); `nil` in a narrow
    /// section, where the list takes the whole width.
    let width: CGFloat?
    /// The section's width, set with a `nil` `width` by the stacked layout.
    var sectionWidth: CGFloat = .infinity

    private var isNarrow: Bool {
        (width ?? sectionWidth) < Self.narrowWidth(textSize: textSize, presentation: model.presentation)
    }

    /// Under this width a row has no room for the time beside the title, and long words broke (LIN-144): the time
    /// starts the meta line. 230 pt at Medium, growing with the text size, for a time as wide as "22:00", and never
    /// under 213 pt (the fonts are whole points, so at Small they shrink less than the text size); a clock whose
    /// widest time is wider (12-hour, "10:00 AM") moves it by the difference. It depends on the clock, never on the
    /// times in the rows, so the whole list has one layout.
    static func narrowWidth(textSize: TextSize, presentation: NoteRowPresentation) -> CGFloat {
        // The row's own font for the time.
        let font = NSFont.monospacedDigitSystemFont(ofSize: textSize.pointSize(.supporting), weight: .regular)
        func drawn(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let day = presentation.calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let widest = (0..<24).map { drawn(presentation.time(day.addingTimeInterval(Double($0) * 3600))) }.max() ?? 0
        return max(230 * textSize.scale, 213) + max(0, widest - drawn("22:00"))
    }

    private func points(_ value: CGFloat) -> CGFloat { NoteStackedExplorer.points(value, stacked: stacked) }

    var body: some View {
        VStack(spacing: 0) {
            NoteListHeader(model: model)
            ExplorerSearchField(model: model)
            list
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .lintelColumnFill()
    }

    /// The heading of a collection, as the sidebar names it.
    static func title(of collection: NoteCollection) -> String {
        switch collection {
        case .all: String(localized: "All notes", comment: "Sidebar and list heading: every note")
        case .meetings: String(localized: "Meetings", comment: "Explorer: group of meeting notes")
        case .voice: String(localized: "Voice Notes", comment: "Plugin name of voice notes")
        case .dictations:
            String(localized: "Dictations", comment: "Explorer: the switch and the label above the list of dictations")
        }
    }

    private func result(_ key: ExplorerListKey) -> KeyPress.Result {
        model.handleListKey(key) ? .handled : .ignored
    }

    @ViewBuilder private var list: some View {
        let screen = model.screen
        switch screen {
        case .list:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.isSearching {
                            ForEach(model.rows) { row in NoteRowView(model: model, row: row).id(row.id) }
                        } else {
                            ForEach(model.groups) { group in
                                Text(verbatim: model.title(of: group))
                                    .font(textSize.lintelFont(.caption))
                                    .foregroundStyle(LintelBrand.secondaryText)
                                    .padding(.horizontal, 16 * textSize.scale)
                                    .padding(.top, points(10 * textSize.scale))
                                    .padding(.bottom, points(2 * textSize.scale))
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(group.rows) { row in NoteRowView(model: model, row: row).id(row.id) }
                            }
                        }
                        LateNoteInList(model: model)
                        if model.hasMore {
                            Color.clear.frame(height: 1).task(id: model.pageToken) { await model.loadMore() }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .hiddenContent(model.hidesContent)
                .modifier(PinsLateNote(model: model))
                .onChange(of: model.explorer.selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                // A list that comes back after it was emptied, or a section shown again, goes to the selected note.
                .onAppear {
                    if let id = model.explorer.selection { proxy.scrollTo(id) }
                }
            }
            .focusable()
            .focused($listFocused)
            // The system ring would frame the whole column; the selected row draws its own (`NoteRowView`).
            .focusEffectDisabled()
            .environment(\.explorerListFocused, listFocused)
            .environment(\.explorerListNarrow, isNarrow)
            .onChange(of: model.listFocusRequests) { listFocused = true }
            .onKeyPress(.upArrow) { result(.up) }
            .onKeyPress(.downArrow) { result(.down) }
            .onKeyPress(.return) { result(.open) }
            .onKeyPress(.escape) { result(.escape) }
            // ⌘⌫ deletes the selected note; in the editor it stays "delete to the start of the line".
            .onKeyPress(.delete, phases: .down) { press in
                press.modifiers == .command ? result(.delete) : .ignored
            }
            .accessibilityLabel(Text(verbatim: Self.title(of: model.collection)))
        case .loading:
            ExplorerSkeleton()
        case .blank:
            Color.clear
        case .locked:
            ExplorerEmptyView(content: .locked, model: model)
        case .empty:
            ExplorerEmptyView(content: model.emptyContent, model: model)
        case .noResults:
            ExplorerEmptyView(content: .noResults(collection: model.collection), model: model)
        }
    }
}

/// An empty list as `EmptyStateView`, its actions wired to the model.
struct ExplorerEmptyView: View {
    let content: ExplorerEmptyContent
    let model: NotesWorkspaceModel

    var body: some View {
        ScrollView {
            EmptyStateView(
                figure: content.figure, message: Text(verbatim: content.message),
                hint: content.hint.map { Text(verbatim: $0) }, actionTitle: title(content.action),
                secondaryTitle: title(content.secondaryAction),
                secondaryAction: { perform(content.secondaryAction) }
            ) {
                perform(content.action)
            }
            // Hum does not stand beside a problem: an error strip, or a refused start in the panel.
            .transformEnvironment(\.lintelHumAllowed) { if model.showsProblem { $0 = false } }
        }
        .scrollBounceBehavior(.basedOnSize)
        // "Record Meeting" is not offered while a voice note records; only this list's header follows it elsewhere.
        .task(id: model.collection == .meetings) {
            if model.collection == .meetings { await model.followVoiceRecording() }
        }
    }

    private func title(_ action: ExplorerEmptyContent.Action?) -> Text? {
        action.map { Text(verbatim: ExplorerEmptyContent.title(of: $0)) }
    }

    private func perform(_ action: ExplorerEmptyContent.Action?) {
        guard let action else { return }
        Task { await model.perform(action) }
    }
}

/// Grey bars where the rows will be, while the first page is read.
struct ExplorerSkeleton: View {
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { _ in
                HStack(alignment: .top, spacing: 10 * textSize.scale) {
                    LintelRing(.idle, mark: .dictation, baseSize: 18).opacity(0.4)
                    VStack(alignment: .leading, spacing: 0) {
                        NoteSkeletonBar(width: 0.75)
                        NoteSkeletonBar(width: 0.45)
                    }
                }
                .padding(.horizontal, 16 * textSize.scale)
                .padding(.vertical, 6 * textSize.scale)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading notes", comment: "Accessibility label while the notes are read"))
    }
}
