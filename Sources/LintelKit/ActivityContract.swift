import Foundation

// Contract additions for the dictation numbers of Start (spec `.ai/specs/2026-12-23-start-screen.md`, step 2). All
// of them are additive: `PluginContext.activitySources` has a default, so a plugin or a host written before it
// compiles unchanged. A source hands out counts only: no text, app, language or time of day.

/// A day of the Gregorian calendar as a date, not a moment: no time and no time zone.
public struct CalendarDay: Hashable, Sendable, Comparable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public static func < (left: CalendarDay, right: CalendarDay) -> Bool {
        (left.year, left.month, left.day) < (right.year, right.month, right.day)
    }
}

/// What one day holds: how many words and how much recorded time.
public struct ActivityDay: Hashable, Sendable {
    public let day: CalendarDay
    public let words: Int
    public let recordedMs: Int

    public init(day: CalendarDay, words: Int, recordedMs: Int) {
        self.day = day
        self.words = words
        self.recordedMs = recordedMs
    }
}

/// A plugin's numbers per day, read by the Start screen. The plugin that owns them offers it only while it counts.
public protocol ActivitySource: Sendable {
    var pluginID: PluginID { get }
    /// The days with numbers from `first` to `last`, both included, oldest first. A day without any is left out.
    /// Throws when the numbers cannot be read, which never means "there are none".
    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay]
    /// One stream per call that yields when the numbers changed.
    func changes() -> AsyncStream<Void>
}
