#if DEBUG
import Foundation
import LintelCore
import LintelKit

/// DEBUG only: invented dictation numbers for Start (`--qa-setting plugins.notes.qaStartNumbers=week`, `docs/qa.md`).
/// The last 30 days are counted back from the moment it was made; nothing is read, stored or counted. The design
/// gallery draws Start over it too, with other words.
struct NotesQAStartNumbers: ActivitySource {
    /// Words per day, today last; the numbers of the approved mockup.
    static let mockup = [
        1240, 1510, 860, 0, 0, 1720, 1430, 1980, 1150, 640, 120, 0, 1890, 1360, 1610, 1480, 900, 0, 90, 180, 1980,
        1520, 1760, 2240, 1890, 310, 240, 1580, 2010, 730,
    ]

    let pluginID: PluginID = "dictation"
    let today: CalendarDay
    let words: [Int]
    /// The pace every day is recorded at.
    let wordsPerMinute: Int

    init(now: Date, timeZone: TimeZone, words: [Int] = Self.mockup, wordsPerMinute: Int = 117) {
        today = CalendarDay(now, in: timeZone)
        self.words = words
        self.wordsPerMinute = wordsPerMinute
    }

    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay] {
        let count = words.count
        let pace = wordsPerMinute
        return words.enumerated().compactMap { index, words in
            let day = today.adding(days: index - (count - 1))
            guard words > 0, day >= first, day <= last else { return nil }
            return ActivityDay(day: day, words: words, recordedMs: words * 60_000 / pace)
        }
    }

    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}
#endif
