import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// Dictation numbers in a script: days, a failure, a read held back, and a change signal.
final class ScriptedActivitySource: ActivitySource {
    struct Failure: Error {}

    private struct State {
        var days: [ActivityDay]
        var fails = false
        var gate: Latch?
        var reads = 0
        var continuations: [AsyncStream<Void>.Continuation] = []
    }

    let pluginID: PluginID = "dictation"
    private let state: Mutex<State>
    /// Opens when the first read has begun.
    let asked = Latch()

    init(_ days: [ActivityDay] = []) {
        state = Mutex(State(days: days))
    }

    var reads: Int { state.withLock { $0.reads } }

    func set(days: [ActivityDay]? = nil, fails: Bool? = nil, gate: Latch? = nil) {
        state.withLock {
            if let days { $0.days = days }
            if let fails { $0.fails = fails }
            $0.gate = gate
        }
    }

    func signalChange() {
        for continuation in state.withLock({ $0.continuations }) { continuation.yield() }
    }

    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay] {
        let gate = state.withLock {
            $0.reads += 1
            return $0.gate
        }
        asked.open()
        if let gate { await gate.wait() }
        let (days, fails) = state.withLock { ($0.days, $0.fails) }
        if fails { throw Failure() }
        return days.filter { $0.day >= first && $0.day <= last }
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        state.withLock { $0.continuations.append(continuation) }
        return stream
    }
}

/// Whether the numbers' plugin offers its source.
@MainActor
private final class Offered {
    var isOn = true
}

@MainActor
@Suite("Start: dictation numbers")
struct StartNumbersTests {
    /// Friday, 15 January 2027.
    private static let today = CalendarDay(year: 2027, month: 1, day: 15)
    private static let english = Locale(identifier: "en_US")

    private static func day(_ back: Int, words: Int, ms: Int = 60_000) -> ActivityDay {
        ActivityDay(day: today.adding(days: -back), words: words, recordedMs: ms)
    }

    /// Today and yesterday in this week (it began on Sunday the 10th), the 9th in the week before.
    private static let week = [
        day(6, words: 999), day(1, words: 300, ms: 150_000), day(0, words: 1_200, ms: 600_000),
    ]

    private static func numbers(_ days: [ActivityDay]) -> StartNumbers? {
        StartNumbers(days: days, today: today, calendar: StartFixtures.calendar, locale: english)
    }

    @Test func theRowSaysTheWeekThePaceAndTheDaysInARow() throws {
        let numbers = try #require(Self.numbers(Self.week))
        #expect(numbers.headline == "1,500 words this week")
        #expect(numbers.detail == "120 a minute, 2 days in a row")
        #expect(numbers.bars.count == 30)
        #expect(numbers.bars.map(\.id) == Array(0..<30))
        #expect(numbers.bars.last?.share == 1)
        #expect(numbers.bars[28].share == 0.25)
        #expect(numbers.bars[27].share == 0)
        #expect(numbers.bars.last?.words == "1,200 words")
        #expect(numbers.bars.last?.date == "Friday, January 15")
    }

    @Test func belowAMinuteAndWithoutARowThereIsNoSecondLine() throws {
        let numbers = try #require(Self.numbers([Self.day(0, words: 40, ms: 20_000)]))
        #expect(numbers.headline == "40 words this week")
        #expect(numbers.detail == nil)
    }

    /// A day is a Gregorian date, so its name is one too.
    @Test func theDayNamesAreGregorianWhateverTheUsersCalendar() throws {
        // Other month names, unlike the Buddhist calendar, which would hide a wrong one.
        var calendar = Calendar(identifier: .islamicUmmAlQura)
        calendar.timeZone = .gmt
        let numbers = try #require(
            StartNumbers(days: Self.week, today: Self.today, calendar: calendar, locale: Self.english))
        #expect(numbers.bars.last?.date == "Friday, January 15")
    }

    @Test func theWaveHasOneSpokenSummary() throws {
        let numbers = try #require(Self.numbers(Self.week))
        #expect(numbers.spoken == "Words dictated in the last 30 days: 2,499")
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NotesPlugin/UI/Start/StartNumbersView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let wave = try #require(source.components(separatedBy: "private var wave: some View").last)
        // The bars are one element with that sentence; none of them speaks for itself.
        #expect(wave.contains(".accessibilityElement(children: .ignore)"))
        #expect(wave.contains(".accessibilityLabel(Text(verbatim: numbers.spoken))"))
        #expect(wave.components(separatedBy: ".accessibilityLabel").count == 2)
    }

    /// A row needs a word on one of the thirty days the wave shows: never "0 words" over thirty dots.
    @Test func withoutAWordInTheLastThirtyDaysThereIsNoRow() {
        #expect(Self.numbers([Self.day(30, words: 500)]) == nil)
        #expect(Self.numbers([Self.day(0, words: 0)]) == nil)
        #expect(Self.numbers([Self.day(29, words: 1)])?.headline == "0 words this week")
    }

    /// Counting switched off takes the plugin's source away, and switched on gives it back, while Start is not on the
    /// screen: the read on the way back is of the source of that moment.
    @Test func theReadOnTheWayBackTakesTheSourceOfThatMoment() async {
        let offered = Offered()
        let source = ScriptedActivitySource(Self.week)
        let model = StartFixtures.model(activitySources: { offered.isOn ? [source] : [] })
        await model.load()
        #expect(model.numbers.value??.headline == "1,500 words this week")

        offered.isOn = false
        await model.load()
        #expect(model.numbers == .ready(nil))
        #expect(source.reads == 1)

        offered.isOn = true
        await model.load()
        #expect(model.numbers.value??.headline == "1,500 words this week")
        #expect(source.reads == 2)
    }

    @Test func noNumbersWithoutASource() async {
        let without = StartFixtures.model([ScriptedNoteSource("meetings")])
        await without.load()
        #expect(without.numbers == .ready(nil))

        let source = ScriptedActivitySource()
        let empty = StartFixtures.model([ScriptedNoteSource("meetings")], activity: source)
        await empty.load()
        #expect(source.reads == 1)
        #expect(empty.numbers == .ready(nil))

        // Stored "tomorrow" after a flight west: it counts nowhere until it comes.
        source.set(days: [Self.day(-1, words: 10)])
        await empty.load()
        #expect(empty.numbers == .ready(nil))
    }

    @Test func loadingNeverShowsAZero() async {
        let source = ScriptedActivitySource(Self.week)
        let gate = Latch()
        source.set(gate: gate)
        let model = StartFixtures.model([ScriptedNoteSource("dictation")], activity: source)
        let reading = Task { await model.load() }
        await source.asked.wait()
        #expect(model.numbers == .loading)
        #expect(model.numbers.value == nil)
        #expect(!model.isFirstDay)
        gate.open()
        await reading.value
        #expect(model.numbers.value??.headline == "1,500 words this week")
    }

    @Test func aFailureLeavesTheOtherBlocks() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("m", secondsAgo: 3_600)])
        let source = ScriptedActivitySource(Self.week)
        source.set(fails: true)
        let model = StartFixtures.model([meetings], activity: source)
        await model.load()
        #expect(model.numbers == .failed(nil))
        #expect(model.meetings.titles == ["m"])
        #expect(model.recent.ids == ["m"])
        #expect(!model.meetings.isFailed)
        #expect(!model.recent.isFailed)
        #expect(!model.isFirstDay)

        // "Try Again" reads the numbers alone.
        source.set(fails: false)
        let listed = meetings.listCalls
        await model.retry(.numbers)
        #expect(model.numbers.value??.headline == "1,500 words this week")
        #expect(meetings.listCalls == listed)
    }

    @Test func theFirstDayNeedsNoDictatedWords() async {
        let source = ScriptedActivitySource(Self.week)
        let model = StartFixtures.model([ScriptedNoteSource("dictation")], activity: source)
        await model.load()
        #expect(!model.isFirstDay)

        source.set(days: [])
        await model.load()
        #expect(model.isFirstDay)

        // Numbers that cannot be read are not "nothing".
        source.set(fails: true)
        await model.load()
        #expect(!model.isFirstDay)
    }

    @Test func aDictationWhileStartIsShownIsCounted() async {
        let source = ScriptedActivitySource(Self.week)
        let model = StartFixtures.model([ScriptedNoteSource("dictation")], activity: source)
        let running = Task { await model.run() }
        defer { running.cancel() }
        #expect(
            await waitForObserved("the first read") { model.numbers.value??.headline == "1,500 words this week" })

        source.set(days: Self.week + [Self.day(2, words: 500)])
        source.signalChange()
        #expect(
            await waitForObserved("the read after a change") {
                model.numbers.value??.headline == "2,000 words this week"
            })
    }
}
