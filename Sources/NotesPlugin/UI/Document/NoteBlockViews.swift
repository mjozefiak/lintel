import LintelKit
import LintelUI
import SwiftUI

/// What follows the text of a task that has a prepared action (the Actions mark). `nil` for every other task,
/// and no accessory at all while there are no actions to offer (today: always).
struct NoteTaskAccessory {
    var view: @MainActor (_ taskText: String) -> AnyView?
}

extension EnvironmentValues {
    @Entry var noteTaskAccessory: NoteTaskAccessory?
}

/// One block of a note (prototype `.blk`): the Markdown drawn as text. The notes are a summary, so a block shows
/// no author bar, no mark and no time: who wrote what is in the History tab, and the times stay in the transcript.
/// The attribution is still stored with every revision (`BlockAttribution`); it is only not drawn here.
struct NoteBlockRow: View {
    let document: NoteDocumentModel
    let block: NoteBlock
    let previous: NoteBlock?
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var compact
    @Environment(\.noteTextMargins) private var margins
    @Environment(\.notesContentHidden) private var isContentHidden

    /// A transcript and the words of a voice note are drawn with the time each block starts at.
    private var isTimed: Bool {
        document.layerID == NoteDocumentModel.transcriptLayerID
            || document.layerID == NoteDocumentModel.wordsLayerID
    }

    var body: some View {
        Group {
            if isTimed {
                VStack(alignment: .leading, spacing: 2 * textSize.scale) {
                    TranscriptLine(document: document, block: block)
                    // Once per speaker, under their first words: the transcript shows who was meant.
                    if let suggestion = document.speakerSuggestion(at: block) {
                        SpeakerSuggestionLine(document: document, suggestion: suggestion)
                    }
                    if !isContentHidden, let offer = document.mergeOffer, offer.place.block == block.index,
                        offer.place.speakerID == block.speakerID
                    {
                        SpeakerMergeLine(document: document, offer: offer)
                    }
                    if document.speakerNaming.showsNotice, block.index == document.blocks.count - 1 {
                        SpeakerNotesNotice()
                    }
                }
            } else {
                NoteBlockBody(document: document, block: block)
            }
        }
        // A line of notes stays short enough to read in a wide window; a transcript's line holds the name too.
        .frame(maxWidth: isTimed ? .infinity : NoteTextLayout.columnWidth * textSize.scale, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        // The text starts where the header's does.
        .padding(.leading, (compact ? 14 : margins.leading) * textSize.scale)
        .padding(.trailing, (compact ? 14 : margins.trailing) * textSize.scale)
    }
}

/// Text from a source, drawn as inline Markdown with no link and no image. A trailing `[mm:ss]` that an older
/// note carries is cut off: the notes show no times.
struct NoteInlineText: View {
    let document: NoteDocumentModel
    let text: String
    var font: Font?
    /// `false` keeps the text as wide as its words, so an accessory can follow it.
    var fillsWidth = true
    @Environment(\.lintelTextSize) private var textSize
    /// `MeetingNoteLayers.notesLayerID`; NotesPlugin never imports MeetingsPlugin.
    static let meetingNotesLayerID = "notes"

    var body: some View {
        // Only the meeting notes layer ever carried `[mm:ss]`; a time the user typed elsewhere stays.
        let shown = document.layerID == NoteInlineText.meetingNotesLayerID ? NoteQuote.split(text).text : text
        Text(NoteInline.attributed(shown))
            .font(font ?? textSize.lintelFont(.noteBody))
            .lineSpacing(NoteTextLayout.lineSpacing(textSize))
            .foregroundStyle(LintelBrand.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// The body of a block of notes or of a dictation.
struct NoteBlockBody: View {
    let document: NoteDocumentModel
    let block: NoteBlock
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesContentHidden) private var isContentHidden

    var body: some View {
        switch document.drawnKind(of: block) {
        case .heading(let level, let text):
            NoteHeading(
                level: level, text: text,
                count: isContentHidden ? nil : NoteBlocks.longSectionCount(at: block.index, in: document.blocks)
            )
            // With the rows' own 2 pt: 20 above and 4 below; nothing above the note's first block.
            .padding(.top, block.index == 0 ? 0 : LintelSpacing.l * textSize.scale)
        case .paragraph(let text):
            NoteInlineText(document: document, text: text)
        case .list(let lines):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    NoteListLine(document: document, line: line)
                        .padding(.vertical, 3 * textSize.scale)
                }
            }
        case .table(let table):
            NoteTableView(document: document, table: table)
        case .code(let code):
            Text(verbatim: code)
                .font(textSize.font(.footnote).monospaced())
                .foregroundStyle(LintelBrand.ink)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.field))
        case .quote(let text):
            Text(NoteInline.attributed(text))
                .font(textSize.lintelFont(.noteBody))
                .lineSpacing(NoteTextLayout.lineSpacing(textSize))
                .foregroundStyle(LintelBrand.secondaryText)
                .padding(.leading, 8)
                .overlay(alignment: .leading) { LintelBrand.accent.frame(width: 2) }
        }
    }
}

/// A heading of a note. A long section has the number of its items beside it, under it where the two do not fit; a
/// screen reader reads them together.
private struct NoteHeading: View {
    let level: Int
    let text: String
    let count: Int?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        if let count {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6 * textSize.scale) {
                    title
                    number(count)
                }
                VStack(alignment: .leading, spacing: 0) {
                    title
                    number(count)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } else {
            title.accessibilityAddTraits(.isHeader)
        }
    }

    private var title: some View {
        Text(NoteInline.attributed(text))
            .font(textSize.lintelFont(NoteTextLayout.headingStyle(level)))
            .foregroundStyle(LintelBrand.ink)
    }

    private func number(_ count: Int) -> some View {
        Text(verbatim: "\(count)")
            .font(textSize.lintelFont(.noteBody))
            .foregroundStyle(LintelBrand.secondaryText)
    }
}

struct NoteListLine: View {
    let document: NoteDocumentModel
    let line: NoteBlock.ListLine
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.noteTaskAccessory) private var taskAccessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            marker
                .font(textSize.lintelFont(.noteBody))
                .foregroundStyle(LintelBrand.secondaryText)
                .frame(minWidth: 14 * textSize.scale, alignment: .trailing)
                .accessibilityHidden(true)
            if let accessory {
                NoteInlineText(document: document, text: line.text, fillsWidth: false)
                accessory
                Spacer(minLength: 0)
            } else {
                NoteInlineText(document: document, text: line.text)
            }
        }
        .padding(.leading, CGFloat(line.depth) * 18 * textSize.scale)
        .accessibilityElement(children: .contain)
        .accessibilityValue(Text(verbatim: taskState))
    }

    private var accessory: AnyView? {
        guard case .task = line.marker else { return nil }
        // A task is found by its text as parsed, whether its lines are drawn apart or not.
        return taskAccessory?.view(line.text.replacingOccurrences(of: "\n", with: " "))
    }

    /// "Done" or "Not done" for a task, nothing for any other item.
    private var taskState: String {
        guard case .task(let done) = line.marker else { return "" }
        return done
            ? String(localized: "Done", comment: "Accessibility: a finished task in a note")
            : String(localized: "Not done", comment: "Accessibility: an open task in a note")
    }

    @ViewBuilder private var marker: some View {
        switch line.marker {
        case .bullet: Text(verbatim: "•")
        case .number(let number): Text(verbatim: "\(number).")
        case .task(let done): Image(systemName: done ? "checkmark.square" : "square")
        }
    }
}

/// A table (prototype `.bd table`): hairline cell borders, a quiet header row.
struct NoteTableView: View {
    let document: NoteDocumentModel
    let table: NoteBlock.Table
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(table.header.enumerated()), id: \.offset) { _, cell in
                    Text(NoteInline.attributed(cell))
                        .font(textSize.font(.footnote, weight: .semibold))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .tableCell()
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        NoteInlineText(document: document, text: cell).tableCell()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { LintelDivider() }
        .overlay(alignment: .leading) { LintelDivider(axis: .vertical) }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// A table cell: padding and the hairline on its right and bottom edges.
    fileprivate func tableCell() -> some View {
        modifier(TableCellStyle())
    }
}

private struct TableCellStyle: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10 * textSize.scale)
            .padding(.vertical, 7 * textSize.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .trailing) { LintelDivider(axis: .vertical) }
            .overlay(alignment: .bottom) { LintelDivider() }
    }
}

/// One transcript segment (prototype `.tl`): the speaker, the time it started and the words. A segment a quote
/// chip jumped to is tinted.
struct TranscriptLine: View {
    let document: NoteDocumentModel
    let block: NoteBlock
    @Environment(\.notesContentHidden) private var isContentHidden
    @Environment(\.lintelTextSize) private var textSize

    private var isHighlighted: Bool { document.highlightedBlock == block.index }

    @Environment(\.notesCompact) private var compact
    @Environment(\.transcriptStacked) private var isStacked

    /// Who and when above the words: in a narrow section, and where the words beside them would be too narrow.
    private var stacks: Bool { compact || isStacked }

    private var speaker: some View {
        Group {
            if let name = document.speakerName(of: block) {
                // As wide as the longest name up to a limit; a longer name wraps instead of being cut (#362).
                nameOrField(name)
                    .frame(
                        width: stacks ? nil : document.speakerColumnWidth(textSize: textSize), alignment: .leading
                    )
            }
        }
    }

    /// The name; where it can be changed it opens a menu, and "Rename…" turns it into a field.
    @ViewBuilder private func nameOrField(_ name: String) -> some View {
        // Hidden content: no menu, and a field that is open saves and goes (a blur does not cover it).
        if !isContentHidden, let speaker = document.nameableSpeaker(of: block) {
            let place = SpeakerPlace(speakerID: speaker.id, block: block.index)
            if document.speakerNaming.editor == place {
                nameText(name)
                    .hidden()
                    // Over the name's room and, if that is narrow, over the time: no line moves while typing.
                    .overlay(alignment: .leading) { field(place, renaming: speaker.name) }
                    .zIndex(1)
            } else {
                SpeakerNameButton(document: document, speaker: speaker, name: name, place: place)
            }
        } else {
            // A name cut after its second line is whole here. The button above has the same, before its hint.
            nameText(name).help(Text(verbatim: name))
        }
    }

    private func nameText(_ name: String) -> some View {
        Text(verbatim: name)
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(LintelBrand.ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ place: SpeakerPlace, renaming name: String) -> some View {
        let style = LintelTextStyle.bodyStrong
        return NoteSpeakerNameField(
            text: document.speakerNaming.draft,
            font: .systemFont(ofSize: textSize.pointSize(style), weight: style.weight),
            onChange: { document.speakerNaming.draft = $0 }, onReturn: { document.commitRenaming(at: place) },
            onEscape: { document.cancelRenaming() }, onFocusLost: { document.commitRenaming(at: place) }
        )
        .frame(width: max(150 * textSize.scale, document.speakerColumnWidth(textSize: textSize)))
        .padding(.leading, -6 * textSize.scale)
        // A row that leaves the screen takes its field with it: what was typed is saved, as on a lost keyboard.
        .onDisappear { document.commitRenaming(at: place) }
        // A changed name not saved yet keeps the note from being taken down, as a changed title does.
        .holdsNote(document, while: SpeakerNaming.cleaned(document.speakerNaming.draft) != name)
    }

    private var time: some View {
        Group {
            if let start = block.startMs {
                Text(verbatim: NoteQuote.clock(milliseconds: start))
                    .font(textSize.font(.footnote).monospaced())
                    .foregroundStyle(LintelBrand.accentText)
                    // A time never breaks, however long the name beside it.
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }

    private var text: some View {
        Text(NoteInline.attributed(block.source))
            .font(textSize.lintelFont(.body))
            .foregroundStyle(LintelBrand.ink)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// What VoiceOver says of the line: who, when and the words. The words can be selected, and a selectable text
    /// is left out when elements are combined, so the sentence is built here.
    private func spoken(withSpeaker: Bool) -> Text {
        var parts: [String] = []
        if withSpeaker, let name = document.speakerName(of: block) { parts.append(name) }
        if let start = block.startMs { parts.append(NoteQuote.clock(milliseconds: start)) }
        parts.append(String(NoteInline.attributed(block.source).characters))
        return Text(verbatim: parts.joined(separator: ", "))
    }

    var body: some View {
        // A name that opens a menu is an element of its own; otherwise the line reads as one.
        let isNameable = document.nameableSpeaker(of: block) != nil
        Group {
            if stacks {
                // Narrow: who and when on one line, the words under it, so the words keep the whole width.
                VStack(alignment: .leading, spacing: 2 * textSize.scale) {
                    HStack(spacing: 8 * textSize.scale) {
                        speaker.zIndex(1)
                        // Said with the words.
                        time.accessibilityHidden(true)
                    }
                    text
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken(withSpeaker: false))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12 * textSize.scale) {
                    speaker.zIndex(1)
                    HStack(alignment: .firstTextBaseline, spacing: 12 * textSize.scale) {
                        time
                        text
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(withSpeaker: false))
                }
            }
        }
        .padding(.vertical, 2)
        .background(
            isHighlighted ? LintelBrand.windowSelectionTint : Color.clear, in: RoundedRectangle(cornerRadius: 4)
        )
        .accessibilityElement(children: isNameable ? .contain : .ignore)
        .accessibilityLabel(spoken(withSpeaker: true), isEnabled: !isNameable)
        .accessibilityAddTraits(isNameable ? [] : .isStaticText)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

/// A speaker name suggestion under the speaker's first words in the transcript (speaker names, step 1.6b): the
/// name with a question mark, Yes and No, nothing else (the meeting window's line without the time). Return on the
/// focused line says Yes. The name is drawn verbatim, never as Markdown.
struct SpeakerSuggestionLine: View {
    let document: NoteDocumentModel
    let suggestion: SpeakerNameSuggestion
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var compact
    @Environment(\.transcriptStacked) private var isStacked

    /// Also while the merge question waits, as in the meeting window.
    private var isAnswering: Bool { document.answeringSpeaker != nil || document.mergeOffer != nil }

    var body: some View {
        HStack(spacing: 8) {
            Text("\(suggestion.name)?", comment: "Meeting window: a suggested speaker name; the name")
                .font(textSize.lintelFont(.body))
                .foregroundStyle(LintelBrand.ink)
            Button {
                document.answer(suggestion, confirm: true)
            } label: {
                Text("Yes", comment: "Meeting window: confirms a suggested speaker name")
            }
            .buttonStyle(LintelPrimaryButtonStyle())
            .accessibilityLabel(Text("Confirm", comment: "Meeting window: accessibility label of Yes on a suggestion"))
            Button {
                document.answer(suggestion, confirm: false)
            } label: {
                Text("No", comment: "Meeting window: rejects a suggested speaker name")
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .accessibilityLabel(Text("Reject", comment: "Meeting window: accessibility label of No on a suggestion"))
            Spacer(minLength: 0)
        }
        .disabled(isAnswering)
        // Under the words, lined up with the time chip: the speaker's column plus the line's spacing (where the
        // name is above them, the words start at the row).
        .padding(
            .leading,
            compact || isStacked ? 0 : document.speakerColumnWidth(textSize: textSize) + 12 * textSize.scale
        )
        .padding(.vertical, 2)
        .focusable()
        .onKeyPress(.return) {
            guard !isAnswering else { return .ignored }
            document.answer(suggestion, confirm: true)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Text(
                "Name suggestion: \(suggestion.name). Confirm or Reject",
                comment: "Meeting window: VoiceOver label of a suggested speaker name; the name"))
    }
}
