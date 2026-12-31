import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Synchronization
import Testing

@testable import NotesPlugin

/// The day as it moves: a meeting that still runs, midnight, the day the clocks change, reads that overtake each
/// other, and the narrow list.
@MainActor
@Suite("Start: the day")
struct StartDayTests {
    private final class Now: Sendable {
        private let value: Mutex<Date>
        init(_ date: Date) { value = Mutex(date) }
        var date: Date {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }

    private func model(_ sources: [any NoteSource], now: Now) -> StartModel {
        StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: SourceBox(sources)), now: { now.date }, calendar: StartFixtures.calendar,
                locale: Locale(identifier: "en_US"), clock: ManualClock()))
    }

    @Test func aMeetingThatStillRunsGrowsWithTheClock() async {
        var running = StartFixtures.meeting("r", secondsAgo: 600)
        running.state = .recording
        running.durationMs = nil
        let now = Now(StartFixtures.now)
        let model = model([ScriptedNoteSource("meetings", items: [running])], now: now)
        await model.load()
        #expect(model.meetings.value?.map(\.end) == [StartFixtures.now])

        now.date = StartFixtures.now.addingTimeInterval(300)
        await model.tick()
        #expect(model.now == now.date)
        #expect(model.meetings.value?.map(\.end) == [now.date])
    }

    /// Past midnight the screen keeps yesterday, whole, until today's meetings are read.
    @Test func aNewDayArrivesWithItsMeetings() async throws {
        // 23:59 on Friday, and a meeting of that morning.
        let late = StartFixtures.now.addingTimeInterval(15 * 3_600 + 59 * 60)
        let source = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("y", secondsAgo: -3_600)])
        let now = Now(late)
        let model = model([source], now: now)
        await model.load()
        #expect(model.meetings.titles == ["y"])
        let friday = model.heading

        let gate = Gate()
        gate.hold()
        source.listGate = gate
        now.date = late.addingTimeInterval(90)
        let ticking = Task { await model.tick() }
        await gate.held.wait()
        // Not Saturday over Friday's meetings.
        #expect(model.heading == friday)
        #expect(model.now == late)
        gate.release()
        await ticking.value
        #expect(model.heading != friday)
        #expect(model.now == now.date)
        #expect(model.meetings.titles == [])
    }

    @Test func aReadThatComesBackLateDoesNotUndoANewerOne() async {
        let source = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("old", secondsAgo: 3_600)])
        let changes = ChangeCounter()
        let model = StartFixtures.model([source], changes: changes)
        await model.load()
        let gate = Gate()
        gate.hold()
        source.listGate = gate
        // Holds its answer of now, with one meeting.
        let slow = Task { await model.retry(.meetings) }
        await gate.held.wait()
        source.items += [StartFixtures.meeting("new", secondsAgo: 1_800)]
        // Without it the second read would be the first one's: a source is asked once at a time.
        changes.raise("meetings")
        await model.retry(.meetings)
        #expect(model.meetings.titles == ["old", "new"])
        gate.release()
        await slow.value
        #expect(model.meetings.titles == ["old", "new"])
    }

    /// A read is cancelled when the view's task that asked for it ends (a change of the plugins ends the one a new
    /// recording asked for), before it starts or while it waits. The read that goes on still arrives.
    @Test(arguments: [false, true])
    func aCancelledReadDoesNotDropTheOneThatRuns(whileItWaits: Bool) async {
        let source = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let model = StartFixtures.model([source])
        // Both blocks of one read wait for the one call to the source.
        let gate = Gate()
        gate.hold()
        source.listGate = gate
        let running = Task { await model.load() }
        await gate.held.wait()
        let cancelled = Task { await model.load() }
        // The second read asks nothing of its own, so there is nothing to signal that it waits.
        if whileItWaits { for _ in 0..<50 { await Task.yield() } }
        cancelled.cancel()
        await cancelled.value
        gate.release()
        await running.value
        #expect(model.meetings.titles == ["a"])
        #expect(model.recent.ids == ["a"])
    }

    @Test func aChangeOfASourceIsReadAgain() async {
        let source = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let model = StartModel(
            environment: StartModel.Environment(
                // Stays open, as the shell's stream does: when it ends, the library stops listening.
                library: NoteLibrary(box: SourceBox([source])), sourceSetChanges: { AsyncStream { _ in } },
                now: { StartFixtures.now }, calendar: StartFixtures.calendar, locale: Locale(identifier: "en_US"),
                clock: ManualClock()))
        let running = Task { await model.run() }
        defer { running.cancel() }
        #expect(await waitForObserved("the first read") { model.meetings.titles == ["a"] })
        source.items += [StartFixtures.meeting("b", secondsAgo: 1_800)]
        source.signalChange()
        #expect(await waitForObserved("the read after a change") { model.meetings.titles == ["a", "b"] })
    }

    /// In Warsaw 2:00 does not exist on 28 March 2027, so a label made from today's date says "3:00" twice.
    @Test func theHoursKeepTheirNamesOnTheDayTheClocksChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Warsaw"))
        let presentation = NoteRowPresentation(calendar: calendar, locale: Locale(identifier: "pl_PL"))
        let labels = (0..<24).map { StartDayLineView.label(ofHour: $0, presentation: presentation) }
        #expect(Set(labels).count == 24)
        #expect(labels[2].hasSuffix("2:00"))
        #expect(labels[3].hasSuffix("3:00"))
    }

    /// The titles of the narrow list stand in one column, whatever the hour's width.
    @Test func theNarrowListKeepsItsTitlesInOneColumn() throws {
        let presentation = NoteRowPresentation(calendar: StartFixtures.calendar, locale: Locale(identifier: "pl_PL"))
        // 9:00 and 11:00, and the same title, so the two rows end at the same place only if they start there.
        let items = [1.0, 3.0].map { hours in
            let start = StartFixtures.now.addingTimeInterval(hours * 3_600)
            return StartDayItem(
                id: "\(hours)", kind: .recorded, noteKey: nil, title: "MMMMMMMM", start: start,
                end: start.addingTimeInterval(1_800))
        }
        let view = StartDayLineView(
            items: items, now: StartFixtures.now, presentation: presentation, isNarrow: true, shown: { $0 },
            open: { _ in }
        )
        .frame(width: 400, alignment: .leading)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let edges = inkRightEdges(image)
        // The heading, then the two rows.
        try #require(edges.count == 3)
        #expect(edges[1] == edges[2])
    }

    /// The rightmost drawn column of each line of text, top to bottom; the dividers, which cross the width, are left
    /// out.
    private func inkRightEdges(_ image: CGImage) -> [Int] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var bands: [Int] = []
        var current: Int?
        for y in 0..<height {
            let inked = (0..<width).filter { pixels[(y * width + $0) * 4 + 3] > 8 }
            if let last = inked.last, inked.count < width / 2 {
                current = max(current ?? 0, last)
            } else if let edge = current {
                bands.append(edge)
                current = nil
            }
        }
        if let current { bands.append(current) }
        return bands
    }
}
