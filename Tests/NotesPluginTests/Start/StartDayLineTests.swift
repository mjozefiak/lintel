import Foundation
import Testing

@testable import NotesPlugin

@Suite("Start: the line of the day")
struct StartDayLineTests {
    private static func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private static func date(
        _ calendar: Calendar, day: Int = 15, _ hour: Int, _ minute: Int = 0, month: Int = 1, year: Int = 2027
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func item(_ id: String, _ start: Date, _ end: Date) -> StartDayItem {
        StartDayItem(id: id, kind: .recorded, noteKey: nil, title: id, start: start, end: end)
    }

    private func make(
        _ items: [StartDayItem], now: Date, calendar: Calendar, minimumWidth: Double = 0.05
    ) -> StartDayLine {
        StartDayLine.make(items: items, now: now, calendar: calendar, minimumWidth: minimumWidth)
    }

    @Test func theRangeGrowsByWholeHours() {
        let calendar = Self.calendar()
        let now = Self.date(calendar, 10)
        #expect(make([], now: now, calendar: calendar).hours == 8...16)

        let early = Self.item("early", Self.date(calendar, 7, 30), Self.date(calendar, 8))
        let late = Self.item("late", Self.date(calendar, 17, 10), Self.date(calendar, 17, 50))
        let line = make([early, late], now: now, calendar: calendar)
        #expect(line.hours == 7...18)
        #expect(line.now == 3.0 / 11.0)

        // The mark for now is always on the line.
        #expect(make([], now: Self.date(calendar, 19, 15), calendar: calendar).hours == 8...20)
    }

    /// Longer labels ("12:00 AM", larger text) or less room leave hours out instead of letting labels touch.
    @Test func labelsNeverTouch() {
        #expect(StartDayLine.labelStep(room: 81, labelWidth: 43) == 1)
        #expect(StartDayLine.labelStep(room: 51, labelWidth: 83) == 3)
        #expect(StartDayLine.labelStep(room: 0, labelWidth: 43) > 1)
    }

    @Test func overlapsUseTwoLanesThenACount() {
        let calendar = Self.calendar()
        let items = [
            Self.item("a", Self.date(calendar, 10), Self.date(calendar, 11)),
            Self.item("b", Self.date(calendar, 10, 10), Self.date(calendar, 11)),
            Self.item("c", Self.date(calendar, 10, 20), Self.date(calendar, 11)),
            Self.item("d", Self.date(calendar, 10, 30), Self.date(calendar, 11)),
            Self.item("e", Self.date(calendar, 13), Self.date(calendar, 14)),
        ]
        let line = make(items, now: Self.date(calendar, 12), calendar: calendar)
        #expect(line.blocks.map(\.id) == ["a", "b", "e"])
        #expect(line.blocks.map(\.lane) == [0, 1, 0])
        #expect(line.lanes == 2)
        #expect(line.overflow.map { $0.items.map(\.id) } == [["c", "d"]])
    }

    /// A short meeting is drawn at the narrowest width, and one at the very end moves left to stay on the line.
    @Test func aBlockStaysOnTheLine() throws {
        let calendar = Self.calendar()
        let item = Self.item("late", Self.date(calendar, 23, 55), Self.date(calendar, 23, 59))
        let line = make([item], now: Self.date(calendar, 23, 59), calendar: calendar, minimumWidth: 0.1)
        let block = try #require(line.blocks.first)
        #expect(line.hours == 8...24)
        #expect(abs(block.width - 0.1) < 0.000_1)
        #expect(abs(block.from + block.width - 1) < 0.000_1)
    }

    @Test func aMeetingOverMidnight() throws {
        let calendar = Self.calendar()
        let item = Self.item("night", Self.date(calendar, day: 14, 23, 30), Self.date(calendar, 0, 20))
        let line = make([item], now: Self.date(calendar, 9), calendar: calendar)
        let block = try #require(line.blocks.first)
        #expect(line.hours == 0...16)
        #expect(block.from == 0)
    }

    /// Positions are those of the wall clock: on both days the clocks change, 10:00 stands under "10:00".
    @Test func theHourChangeDay() {
        let calendar = Self.calendar("Europe/Warsaw")
        for (month, day, year) in [(3, 28, 2027), (10, 31, 2027)] {
            let start = Self.date(calendar, day: day, 10, month: month, year: year)
            let midnight = calendar.startOfDay(for: start)
            #expect(StartDayLine.minutes(of: start, on: midnight, calendar: calendar) == 600)
        }
        // In autumn the hour from 2:00 runs twice: a meeting from the first 2:30 to the second 2:10 ends before it
        // starts on the wall clock, and is drawn from its start.
        let first = Self.date(calendar, day: 31, 2, 30, month: 10)
        let second = first.addingTimeInterval(40 * 60)
        let line = make([Self.item("twice", first, second)], now: first, calendar: calendar)
        #expect(line.blocks.first.map { $0.width > 0 } == true)
    }
}
