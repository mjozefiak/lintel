import Foundation
import LintelKit

/// What the Start screen shows, decided by pure functions (spec `2026-12-23-start-screen`): which notes are the last
/// ones, which meetings are today's, what the heading says and which rows the first day offers. "Now", the calendar
/// and the language are arguments.
enum StartContent {
    static let recentCount = 3

    // MARK: Last notes

    /// Whether Start can show the row in Notes: its route knows the key alone, so a kept copy without its recording
    /// (`.detached`) is reached from the explorer only.
    static func opensByRoute(_ row: NoteRow) -> Bool {
        if case .live = row.id { true } else { false }
    }

    /// Whether a listed row belongs in "Last notes": not a dictation, and a note Start can open.
    static func isRecentNote(_ row: NoteRow) -> Bool {
        opensByRoute(row) && !NoteCollection.isDictation(row)
    }

    // MARK: Meetings of today

    /// The meetings of `now`'s day: what the meetings plugin lists as its own, started before the day ends and not
    /// over before it began, so a meeting that runs past midnight is on both days.
    static func meetings(
        in rows: [NoteRow], now: Date, presentation: NoteRowPresentation
    ) -> [StartDayItem] {
        let calendar = presentation.calendar
        let day = calendar.startOfDay(for: now)
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        return rows.compactMap { row in
            guard case .live(let key) = row.id, key.pluginID == NoteCollection.meetingPlugin, !row.isReadOnly else {
                return nil
            }
            let start = row.startedAt
            let end = end(of: row.summary, now: now)
            guard start < next, start >= day || end > day else { return nil }
            return StartDayItem(
                id: key.rawValue, kind: .recorded, noteKey: key, title: presentation.title(row.summary), start: start,
                end: end, isRecording: row.summary.state == .recording)
        }
        .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// When a meeting ended; one that is being recorded lasts until now.
    static func end(of summary: NoteSummary, now: Date) -> Date {
        if summary.state == .recording { return max(summary.startedAt, now) }
        return summary.startedAt.addingTimeInterval(Double(summary.durationMs ?? 0) / 1000)
    }

    /// The oldest start a meeting of today can have: a page that reaches past it ends the reading.
    static func oldestStart(forDayOf now: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -1, to: day) ?? day
    }

    // MARK: Heading

    /// Today's date, "Wednesday, 23 December". Without actions it is the whole heading; it never says that all is
    /// reviewed.
    static func heading(now: Date, calendar: Calendar, locale: Locale) -> String {
        now.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide).day().month(.wide)
        )
        .capitalizedFirst(locale: locale)
    }

    /// The second line of a note: "Yesterday 17:20 · Meeting · 28 min", made by the explorer's own functions.
    static func meta(_ summary: NoteSummary, now: Date, text: ExplorerRowText) -> String {
        let when = text.spokenDayAndTime(summary, now: now).capitalizedFirst(locale: text.presentation.locale)
        return "\(when) · \(text.meta(summary))"
    }

    // MARK: First day

    /// One row of "Where shall we start?".
    enum FirstDayFeature: CaseIterable, Equatable, Sendable {
        case dictation
        case meeting
        case voiceNote
    }

    /// One row per feature that is on. A voice note also needs its release flag.
    static func firstDayFeatures(
        dictationOn: Bool, meetingsOn: Bool, voiceNotesOn: Bool, voiceNotesReleased: Bool
    ) -> [FirstDayFeature] {
        FirstDayFeature.allCases.filter {
            switch $0 {
            case .dictation: dictationOn
            case .meeting: meetingsOn
            case .voiceNote: voiceNotesOn && voiceNotesReleased
            }
        }
    }

    /// The key of the title of the meetings plugin's record command (Start shows its shortcut), which is how the
    /// command is found among `PluginContext.availableCommands` (a `CommandInfo` has no id).
    /// `StartMeetingCommandTests` in `LintelAppTests` pins it to the plugin's command.
    static let meetingCommandTitleKey = "Record Meeting / Stop Recording"

    static func meetingCommand(in commands: [CommandInfo]) -> CommandInfo? {
        commands.first { $0.title.key == meetingCommandTitleKey }
    }

    // MARK: Layout

    /// One column, and the line of the day as a list: the section is narrower than a 640 pt window leaves beside the
    /// 56 pt rail. The width is the SECTION's; larger text needs more of it.
    static func isNarrow(sectionWidth: CGFloat, textScale: CGFloat) -> Bool {
        sectionWidth < (640 - 56) * max(textScale, 1)
    }
}
