import LintelKit
import LintelUI
import SwiftUI

/// The line under a note's title, the same in the full window and in the preview: when, the kind, how long and
/// who. A part that is not known is left out. VoiceOver reads it as one sentence, whole.
struct NoteFactsLine: View {
    let model: NotesWorkspaceModel
    let summary: NoteSummary
    let speakers: [NoteSpeaker]
    /// `nil` wraps for as long as the line is; a number cuts it there with an ellipsis (the preview).
    var lineLimit: Int?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let parts = Self.parts(model: model, summary: summary, speakers: speakers)
        // The space before a dot holds, so no line starts with one.
        Text(verbatim: parts.joined(separator: "\u{00A0}· "))
            .font(textSize.font(.footnote))
            .foregroundStyle(LintelBrand.secondaryText)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: parts.joined(separator: ", ")))
    }

    /// The people are named as the transcript names them and are hidden with the title. A meeting's app is in the
    /// note's Details; another note ends its line with it.
    static func parts(model: NotesWorkspaceModel, summary: NoteSummary, speakers: [NoteSpeaker]) -> [String] {
        var result = [when(summary.startedAt, model: model), ExplorerRowText.kindWord(summary)]
        if let ms = summary.durationMs, ms > 0 {
            result.append(model.presentation.duration(milliseconds: ms, kind: summary.kind))
        }
        let people = speakers.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !people.isEmpty { result.append(model.shown(people.joined(separator: ", "))) }
        if !NoteCollection.meetings.contains(key: summary.id, kind: summary.kind),
            let app = summary.sourceApp?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty
        {
            result.append(app)
        }
        return result
    }

    /// "Today, 9:00", "Yesterday, 9:00", else the day and the time.
    private static func when(_ date: Date, model: NotesWorkspaceModel) -> String {
        let presentation = model.presentation
        let now = model.environment.now()
        switch NoteGroupingRules.dayKey(date, now: now, calendar: presentation.calendar) {
        case .today:
            let day = String(localized: "Today", comment: "Explorer: group of today's notes")
            return "\(day), \(presentation.time(date))"
        case .yesterday:
            let day = String(localized: "Yesterday", comment: "Explorer: group of yesterday's notes")
            return "\(day), \(presentation.time(date))"
        default:
            return presentation.dateTime(date)
        }
    }
}
