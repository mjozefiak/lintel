import Foundation
import LintelKit

/// What the date and time buttons of a field write. The case of the value follows the field's type, never the value
/// it holds: a source refuses a day where it takes a day with its times, and the pick would be lost.
struct ActionDateEdit {
    /// The hour a picked day gets where no time was said, and the length an event gets. Both show on the card before
    /// anything is sent.
    static let proposedHour = 9
    static let proposedLength: TimeInterval = 30 * 60
    /// An end earlier in the day than the start is read as the next day's only below this length.
    static let overnightLimit: TimeInterval = 12 * 60 * 60

    var type: ActionFieldType
    var value: ActionValue
    var calendar: Calendar
    var now: Date

    /// The day the field names, or `nil` while it has none.
    var day: Date? {
        switch value {
        case .timeRange(let range): range.start
        case .date(.dateTime(let date)): date
        case .date(.day(let year, let month, let day)):
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: Self.proposedHour))
        default: nil
        }
    }

    /// The field says at what time, not only on which day.
    var hasTime: Bool {
        switch value {
        case .timeRange, .date(.dateTime): true
        default: false
        }
    }

    /// Where the pickers open: the field's own time, else its day (or today) at the proposed hour.
    var start: Date {
        if hasTime, let day { return day }
        let base = day ?? now
        return calendar.date(bySettingHour: Self.proposedHour, minute: 0, second: 0, of: base) ?? base
    }

    private var length: TimeInterval {
        if case .timeRange(let range) = value { return range.end.timeIntervalSince(range.start) }
        return Self.proposedLength
    }

    /// Another day, at the same time.
    func picking(day picked: Date) -> ActionValue {
        if type == .date {
            let parts = calendar.dateComponents([.year, .month, .day], from: picked)
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return value }
            return .date(.day(year: year, month: month, day: day))
        }
        let time = calendar.dateComponents([.hour, .minute], from: start)
        let moved =
            calendar.date(
                bySettingHour: time.hour ?? Self.proposedHour, minute: time.minute ?? 0, second: 0, of: picked)
            ?? picked
        return picking(start: moved)
    }

    /// A start time; a range keeps its length.
    func picking(start picked: Date) -> ActionValue {
        type == .timeRange
            ? .timeRange(ActionTimeRange(start: picked, end: picked.addingTimeInterval(length)))
            : .date(.dateTime(picked))
    }

    /// An end time of a range. The picker chooses an hour only, so its day is not read: the hour is that of the
    /// start's day, or of the next day when it is not later than the start and the range is then shorter than twelve
    /// hours. Any other earlier hour moves the start, within its day: no range ends before it begins.
    func picking(end picked: Date) -> ActionValue {
        var first = start
        let time = calendar.dateComponents([.hour, .minute], from: picked)
        if let next = calendar.nextDate(after: first, matching: time, matchingPolicy: .nextTime),
            calendar.isDate(next, inSameDayAs: first) || next.timeIntervalSince(first) < Self.overnightLimit
        {
            return .timeRange(ActionTimeRange(start: first, end: next))
        }
        let last =
            calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: first) ?? picked
        if last < first { first = max(calendar.startOfDay(for: last), last.addingTimeInterval(-length)) }
        return .timeRange(ActionTimeRange(start: first, end: last))
    }
}
