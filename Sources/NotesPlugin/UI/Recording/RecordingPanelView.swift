import LintelKit
import LintelUI
import SwiftUI

/// The panel of a recording, in the place of the preview (LIN-145): what Lintel hears, the reminder, My notes and
/// the button that ends the recording. It draws `RecordingPanelContent` and decides nothing of its own.
struct RecordingPanelView: View {
    let model: NotesWorkspaceModel
    let content: RecordingPanelContent
    /// The panel sits under the list in a narrow section.
    var compact = false
    @Environment(\.lintelTextSize) private var textSize
    @State private var width = CGFloat.infinity
    /// The heights of the parts above My notes, so the layout can choose their order.
    @State private var headerHeight: CGFloat = 0
    @State private var statusHeight: CGFloat = 0
    @State private var reminderHeight: CGFloat = 0

    private var isNarrow: Bool { NotePreviewView.isNarrow(width: width, compact: compact, textScale: textSize.scale) }
    private var sideMargin: CGFloat {
        NotePreviewView.sideMargin(width: width, compact: compact, textScale: textSize.scale)
    }
    private var gutter: CGFloat { sideMargin * textSize.scale }
    private var spacing: CGFloat { LintelSpacing.m * textSize.scale }
    private var bottomGap: CGFloat { LintelSpacing.l * textSize.scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                let layout = layout(height: proxy.size.height)
                // Under a warning that took their room, My notes are cut, down to nothing, and never removed: the
                // text and the cursor stay while the user types. The gap above them then goes to the line.
                let squeezed =
                    layout.statusFirst
                    && proxy.size.height - layout.topHeight - spacing
                        < RecordingPanelLayout.shortNotesMinimumHeight * textSize.scale
                let gap = squeezed ? LintelSpacing.xs * textSize.scale : spacing
                VStack(alignment: .leading, spacing: gap) {
                    ScrollView {
                        top(layout)
                            .padding(.horizontal, gutter)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // A warning that comes while the part above was scrolled is shown from its start.
                    .id(layout.statusFirst ? content.title : "")
                    .frame(height: layout.topHeight)
                    if let recording = content.recording {
                        notes(recording, isShort: layout.isShort, isSqueezed: squeezed)
                            .padding(.horizontal, gutter)
                            .frame(
                                minHeight: 0,
                                maxHeight: layout.statusFirst
                                    ? max(0, proxy.size.height - layout.topHeight - gap) : .infinity,
                                alignment: .top
                            )
                            .clipped()
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
            if let title = content.recording?.endTitle {
                endButton(title)
            } else if content.recording != nil {
                // My notes keep the gap the button has under it, so the field never touches the status bar.
                Color.clear.frame(height: bottomGap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .lintelColumnFill()
        .environment(\.notesCompact, compact)
    }

    private var reminds: Bool { content.recording?.remindsToTellOthers == true }

    private func layout(height: CGFloat) -> RecordingPanelLayout {
        var layout = RecordingPanelLayout.make(
            height: height, header: headerHeight, status: statusHeight, reminder: reminds ? reminderHeight : nil,
            spacing: spacing, scale: textSize.scale,
            warningInset: content.ring == .warning && content.recording != nil ? statusInset : nil)
        // With nothing recording there are no notes to leave room for.
        if content.recording == nil { layout.topHeight = height }
        return layout
    }

    private var statusInset: CGFloat { LintelSpacing.s * textSize.scale }

    private func top(_ layout: RecordingPanelLayout) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            // A warning that would be scrolled away stands first, the reminder right under it: the title gives way.
            if layout.statusFirst {
                measuredStatus(buttonFirst: true).padding(.top, statusInset)
                if reminds { measuredReminder }
            }
            if reminds, layout.reminderOnTop { measuredReminder.padding(.top, LintelSpacing.s * textSize.scale) }
            header.onGeometryChange(for: CGFloat.self, of: \.size.height) { headerHeight = $0 }
            if reminds, layout.reminderFirst, !layout.reminderOnTop { measuredReminder }
            if !layout.statusFirst { measuredStatus(buttonFirst: false) }
            if reminds, !layout.reminderFirst, !layout.statusFirst { measuredReminder }
        }
    }

    private func measuredStatus(buttonFirst: Bool) -> some View {
        status(buttonFirst: buttonFirst).onGeometryChange(for: CGFloat.self, of: \.size.height) { statusHeight = $0 }
    }

    private var measuredReminder: some View {
        reminder.onGeometryChange(for: CGFloat.self, of: \.size.height) { reminderHeight = $0 }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.xxs * textSize.scale) {
            Text(verbatim: model.recordingHeading(content.recording))
                .font(textSize.lintelFont(isNarrow ? .columnTitle : .screenTitle))
                .foregroundStyle(LintelBrand.ink)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .hiddenContent(content.recording != nil && model.hidesContent)
            Text(verbatim: meta)
                .font(textSize.lintelFont(.supporting))
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, (isNarrow ? LintelSpacing.l : LintelSpacing.xl) * textSize.scale)
    }

    private var meta: String {
        let kind = String(localized: "Meeting", comment: "Meeting window title while loading")
        let since = content.recording.map(model.recordingStart) ?? model.recording.startingSince
        guard let since else {
            if content.recording != nil { return kind }
            return String(localized: "Nothing is being recorded.", comment: "Recording panel: under New Meeting")
        }
        let presentation = model.presentation
        let day =
            presentation.calendar.isDate(since, inSameDayAs: model.environment.now())
            ? "\(String(localized: "Today", comment: "Explorer: group of today's notes")), \(presentation.time(since))"
            : presentation.dateTime(since)
        return "\(day) · \(kind)"
    }

    // MARK: Status

    /// - Parameter buttonFirst: the button stands right under the warning's words, before the other lines: in a low
    ///   panel it has to be seen with them (LIN-144).
    private func status(buttonFirst: Bool) -> some View {
        HStack(alignment: .top, spacing: LintelSpacing.m * textSize.scale) {
            LintelRing(ringState, baseSize: 24, accessibilityLabel: "")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LintelSpacing.xxs * textSize.scale) {
                Text(verbatim: content.title)
                    .font(textSize.lintelFont(.noteBody))
                    .fontWeight(.medium)
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = content.detail {
                    Text(verbatim: detail)
                        .font(textSize.lintelFont(.body))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if buttonFirst { fixButton }
                if let line = content.microphoneFallback {
                    Label {
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "mic").accessibilityHidden(true)
                    }
                    .font(textSize.lintelFont(.body))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .padding(.top, LintelSpacing.xs * textSize.scale)
                }
                if let line = content.diskLine {
                    Label {
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(LintelBrand.statusAttention)
                            .accessibilityHidden(true)
                    }
                    .font(textSize.lintelFont(.body))
                    .foregroundStyle(LintelBrand.ink)
                    .padding(.top, LintelSpacing.xs * textSize.scale)
                }
                if !buttonFirst { fixButton }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var fixButton: some View {
        if let fix = content.fix {
            Button {
                model.recording.perform(fix.action)
            } label: {
                Text(verbatim: fix.title)
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .padding(.top, LintelSpacing.s * textSize.scale)
        }
    }

    private var ringState: LintelRingState {
        switch content.ring {
        case .live: .listening
        case .warning: .warning
        case .error: .error
        case .work: .processing(progress: nil)
        }
    }

    private var reminder: some View {
        HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.s * textSize.scale) {
            Image(systemName: "bubble.left")
                .foregroundStyle(LintelBrand.secondaryText)
                .accessibilityHidden(true)
            Text("Remember to tell the others you are recording.", comment: "Recording panel: the consent reminder")
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(textSize.lintelFont(.body))
        .padding(.horizontal, LintelSpacing.m * textSize.scale)
        .padding(.vertical, LintelSpacing.s * textSize.scale)
        .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.row))
        .accessibilityElement(children: .combine)
    }

    // MARK: My notes

    private func notes(
        _ recording: RecordingPanelContent.Recording, isShort: Bool, isSqueezed: Bool
    ) -> some View {
        let id = NoteItemID.live(recording.key)
        let document = model.previewDocument.flatMap { $0.id == id ? $0 : nil }
        // Short of room, only the plain sentence goes: why nobody can write, or a failed write, is always drawn.
        let dropsLine = isShort && document?.myNotes.map { $0.readOnlyReason == nil && !$0.saveFailed } == true
        let heading = String(localized: "My notes", comment: "Preview: the tab with your own notes")
        return VStack(alignment: .leading, spacing: LintelSpacing.xs * textSize.scale) {
            // With a line or so left, all of it goes to the pad, so the line being typed is what is seen.
            if !isSqueezed {
                Text(verbatim: heading)
                    .font(textSize.lintelFont(.sectionTitle))
                    .foregroundStyle(LintelBrand.ink)
                    .accessibilityLabel(
                        Text(verbatim: dropsLine ? "\(heading). \(MyNotesEditor.line(nil))" : heading)
                    )
                    .accessibilityAddTraits(.isHeader)
            }
            if !isSqueezed, !dropsLine, let pad = document?.myNotes {
                // Above the box, as in the design: in the box there is only what the user writes.
                MyNotesHeader(model: model, pad: pad)
                    .environment(\.noteTextMargins, NoteTextMargins(leading: 0, trailing: 0))
            }
            pad(document, id: id)
                .padding(.vertical, isSqueezed ? 0 : LintelSpacing.xs * textSize.scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
                .clipShape(RoundedRectangle(cornerRadius: LintelRadius.card))
                .overlay {
                    RoundedRectangle(cornerRadius: LintelRadius.card)
                        .strokeBorder(LintelBrand.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .environment(\.noteTextMargins, NoteTextMargins(leading: LintelSpacing.m, trailing: LintelSpacing.m))
        }
        .hiddenContent(model.hidesContent)
        .task(id: id) { await model.loadRecordingNotes(id) }
    }

    @ViewBuilder private func pad(_ document: NoteDocumentModel?, id: NoteItemID) -> some View {
        if let document, let pad = document.myNotes {
            MyNotesEditor(model: model, document: document, pad: pad, showsHeader: false)
                .id(ObjectIdentifier(pad))
        } else if let document, document.phase == .loaded {
            Color.clear.task { model.prepareMyNotes(document) }
        } else if let document, document.phase == .unavailable || document.phase == .gone {
            EmptyStateView(
                figure: .symbol("exclamationmark.triangle"),
                message: Text(
                    "Lintel couldn’t read this note. Nothing was deleted.",
                    comment: "Preview: the source did not answer"),
                actionTitle: Text("Try Again", comment: "Notes: tries the failed step again")
            ) {
                Task { await model.retryContent(id) }
            }
        } else {
            NoteSkeletonDocument()
        }
    }

    // MARK: End

    private func endButton(_ title: String) -> some View {
        Button {
            model.recording.end()
        } label: {
            Label {
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "stop.fill").accessibilityHidden(true)
            }
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .lintelReadableDisabledButtons()
        .disabled(model.recording.isEnding)
        .padding(.horizontal, gutter)
        .padding(.top, LintelSpacing.s * textSize.scale)
        .padding(.bottom, bottomGap)
    }
}
