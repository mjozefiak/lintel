import Foundation
import LintelKit

/// One thing on the line of the day: a recorded meeting, later also an event of the calendar.
struct StartDayItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A meeting Lintel recorded: a click opens its note.
        case recorded
        /// An event of the calendar (spec step 3, nothing makes one yet): not a button.
        case calendar
    }

    var id: String
    var kind: Kind
    /// The note of a recorded meeting.
    var noteKey: NoteKey?
    var title: String
    var start: Date
    var end: Date
    /// Still being recorded: it ends "now", which moves.
    var isRecording = false
    /// The actions of a recorded meeting that wait for the user.
    var waiting: [ActionItem] = []

    /// The item as it stands at `now`.
    func running(at now: Date) -> StartDayItem {
        guard isRecording else { return self }
        var item = self
        item.end = max(start, now)
        return item
    }
}

/// Where the items of today stand on the line of the day (spec "The screen", 2). Pure: "now", the calendar and the
/// narrowest a block may be are arguments.
///
/// Positions are those of the wall clock, not seconds since midnight, so on a day the clocks change a meeting at
/// 10:00 stands under "10:00". The range is 8:00–16:00 and grows by whole hours to hold every item and the mark for
/// now. Items that overlap take a second lane; a third goes into a "+N" group.
struct StartDayLine: Equatable {
    struct Block: Identifiable, Equatable {
        var item: StartDayItem
        /// The left edge and the width, as parts of the whole line (0...1).
        var from: Double
        var width: Double
        /// 0 or 1.
        var lane: Int
        var id: String { item.id }
    }

    /// The items that found no lane, behind one "+N".
    struct Overflow: Identifiable, Equatable {
        var items: [StartDayItem]
        var from: Double
        var id: String { items.first?.id ?? "" }
    }

    static let usualHours = 8...16
    static let laneCount = 2

    /// The first and the last hour the line shows.
    var hours: ClosedRange<Int>
    var blocks: [Block] = []
    var overflow: [Overflow] = []
    /// The mark for now, as a part of the whole line.
    var now: Double?

    /// How many lanes the blocks use (at least one).
    var lanes: Int { (blocks.map(\.lane).max() ?? 0) + 1 }

    /// Every hour the line labels.
    var labels: [Int] { Array(hours) }

    /// Where an hour's label stands, as a part of the whole line.
    func position(ofHour hour: Int) -> Double {
        Double(hour - hours.lowerBound) / Double(max(1, hours.upperBound - hours.lowerBound))
    }

    /// Every how many hours a label is drawn: `room` is what one hour takes. The first and last labels stand against
    /// the edges, so the next one needs one and a half label widths from there.
    static func labelStep(room: CGFloat, labelWidth: CGFloat) -> Int {
        max(1, Int((1.5 * labelWidth / max(1, room)).rounded(.up)))
    }

    /// - Parameter minimumWidth: the narrowest a block may be, as a part of the whole line; a short meeting is drawn
    ///   this wide, and overlaps are decided by what is drawn.
    static func make(items: [StartDayItem], now: Date, calendar: Calendar, minimumWidth: Double) -> StartDayLine {
        let day = calendar.startOfDay(for: now)
        let spans = items.map { item -> (item: StartDayItem, start: Int, end: Int) in
            let start = minutes(of: item.start, on: day, calendar: calendar)
            // The hour that repeats in autumn can put the end before the start on the wall clock.
            return (item, start, max(start, minutes(of: item.end, on: day, calendar: calendar)))
        }
        let current = minutes(of: now, on: day, calendar: calendar)
        let lowest = min(usualHours.lowerBound * 60, spans.map(\.start).min() ?? 24 * 60, current)
        let highest = max(usualHours.upperBound * 60, spans.map(\.end).max() ?? 0, current)
        let first = lowest / 60
        let last = min(24, max(first + 1, (highest + 59) / 60))
        let origin = Double(first * 60)
        let total = Double((last - first) * 60)
        let narrowest = min(1, max(0, minimumWidth)) * total

        var line = StartDayLine(hours: first...last)
        line.now = (Double(current) - origin) / total
        var laneEnds = [Double](repeating: 0, count: laneCount)
        var overflowEnd = 0.0
        let drawn = spans.map { span -> (item: StartDayItem, start: Double, end: Double) in
            var start = Double(span.start)
            var end = max(Double(span.end), start + narrowest)
            // A block at the end of the line moves left instead of leaving it.
            if end > origin + total {
                start = max(origin, origin + total - (end - start))
                end = origin + total
            }
            return (span.item, start, end)
        }
        .sorted { ($0.start, $0.item.start, $0.item.id) < ($1.start, $1.item.start, $1.item.id) }

        for block in drawn {
            if let lane = laneEnds.firstIndex(where: { $0 <= block.start }) {
                laneEnds[lane] = block.end
                line.blocks.append(
                    Block(
                        item: block.item, from: (block.start - origin) / total,
                        width: (block.end - block.start) / total, lane: lane))
            } else if !line.overflow.isEmpty, block.start < overflowEnd {
                line.overflow[line.overflow.count - 1].items.append(block.item)
                overflowEnd = max(overflowEnd, block.end)
            } else {
                line.overflow.append(Overflow(items: [block.item], from: (block.start - origin) / total))
                overflowEnd = block.end
            }
        }
        return line
    }

    /// Minutes of the wall clock on `day`: before it 0 (a meeting that began yesterday), after it 24:00.
    static func minutes(of date: Date, on day: Date, calendar: Calendar) -> Int {
        if date < day { return 0 }
        guard let next = calendar.date(byAdding: .day, value: 1, to: day), date < next else { return 24 * 60 }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
