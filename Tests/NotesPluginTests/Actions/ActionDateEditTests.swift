import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// What the date and time buttons write (LIN-59).
@Suite("Notes: the time of an action")
struct ActionDateEditTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw") ?? .current
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
        return calendar.date(from: parts) ?? .distantPast
    }

    /// Every value a field of each type may hold.
    private static let values: [ActionValue] = [
        .empty, .date(.day(year: 2026, month: 12, day: 29)), .date(.dateTime(date(29, 10))),
        .timeRange(ActionTimeRange(start: date(29, 10), end: date(29, 11))),
    ]

    private func edit(_ type: ActionFieldType, _ value: ActionValue) -> ActionDateEdit {
        ActionDateEdit(type: type, value: value, calendar: Self.calendar, now: Self.date(24, 14, 20))
    }

    /// The rule a source holds a value to: its case is the one of the type, and a range does not end before it starts.
    private func takes(_ type: ActionFieldType, _ value: ActionValue) -> Bool {
        switch (type, value) {
        case (.date, .date(.day)), (.dateTime, .date(.dateTime)): true
        case (.timeRange, .timeRange(let range)): range.start <= range.end
        default: false
        }
    }

    @Test(
        "every value a button writes is one the field takes", arguments: [ActionFieldType.date, .dateTime, .timeRange])
    func everyValueFits(type: ActionFieldType) {
        for value in Self.values {
            let edit = edit(type, value)
            var written = [edit.picking(day: Self.date(30, 0))]
            if type != .date { written.append(edit.picking(start: Self.date(30, 16))) }
            if type == .timeRange {
                written += [edit.picking(end: Self.date(29, 23)), edit.picking(end: Self.date(29, 0, 10))]
            }
            for result in written { #expect(takes(type, result), "\(type.rawValue) from \(value) wrote \(result)") }
        }
    }

    @Test("a day alone gets a time and half an hour; a range keeps its time and length on another day")
    func proposals() {
        let dayOnly = edit(.timeRange, .date(.day(year: 2026, month: 12, day: 29)))
        #expect(!dayOnly.hasTime)
        #expect(
            dayOnly.picking(day: Self.date(30, 0))
                == .timeRange(ActionTimeRange(start: Self.date(30, 9), end: Self.date(30, 9, 30))))
        #expect(
            dayOnly.picking(start: Self.date(29, 15))
                == .timeRange(ActionTimeRange(start: Self.date(29, 15), end: Self.date(29, 15, 30))))

        let set = edit(.timeRange, .timeRange(ActionTimeRange(start: Self.date(29, 10), end: Self.date(29, 11))))
        #expect(
            set.picking(day: Self.date(30, 0))
                == .timeRange(ActionTimeRange(start: Self.date(30, 10), end: Self.date(30, 11))))
        // An end before the start takes the start along.
        #expect(
            set.picking(end: Self.date(29, 8))
                == .timeRange(ActionTimeRange(start: Self.date(29, 7), end: Self.date(29, 8))))
    }

    private static func range(_ start: Date, _ end: Date) -> ActionValue {
        .timeRange(ActionTimeRange(start: start, end: end))
    }

    /// The end picker chooses an hour and keeps the day of the value it shows, which may be the next one.
    @Test("an end is an hour of the start's day, or of the next one when it is not later than the start")
    func endOverMidnight() {
        let night = edit(.timeRange, Self.range(Self.date(29, 23, 45), Self.date(30, 0, 15)))
        #expect(night.picking(end: Self.date(30, 23, 55)) == Self.range(Self.date(29, 23, 45), Self.date(29, 23, 55)))
        #expect(night.picking(end: Self.date(30, 0, 30)) == Self.range(Self.date(29, 23, 45), Self.date(30, 0, 30)))

        // Also from an event that ends on its own day.
        let evening = edit(.timeRange, Self.range(Self.date(29, 23), Self.date(29, 23, 30)))
        #expect(evening.picking(end: Self.date(29, 0, 15)) == Self.range(Self.date(29, 23), Self.date(30, 0, 15)))
    }

    @Test("an end that would make twelve hours or more moves the start, as before")
    func endFarBeforeTheStart() {
        let afternoon = edit(.timeRange, Self.range(Self.date(29, 14), Self.date(29, 15)))
        #expect(afternoon.picking(end: Self.date(29, 13)) == Self.range(Self.date(29, 12), Self.date(29, 13)))
        // One minute under twelve hours is the next day; twelve hours are not.
        #expect(afternoon.picking(end: Self.date(29, 1, 59)) == Self.range(Self.date(29, 14), Self.date(30, 1, 59)))
        #expect(afternoon.picking(end: Self.date(29, 2)) == Self.range(Self.date(29, 1), Self.date(29, 2)))
    }

    /// Warsaw skips 02:00 to 03:00 on 28 March 2027: the hour is the calendar's, not the old one plus 24 hours.
    @Test("an end on the next day is that day's hour, also when the clocks change in between")
    func endAcrossTheClockChange() {
        func march(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let parts = DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute)
            return Self.calendar.date(from: parts) ?? .distantPast
        }
        let night = edit(.timeRange, Self.range(march(27, 23), march(27, 23, 30)))
        let picked = night.picking(end: march(27, 3, 30))
        #expect(picked == Self.range(march(27, 23), march(28, 3, 30)))
        guard case .timeRange(let range) = picked else { return }
        #expect(range.end.timeIntervalSince(range.start) == 3.5 * 3600)
    }
}
