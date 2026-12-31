import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

@MainActor
@Suite("Start: what the screen shows")
struct StartContentTests {
    /// Dictations are newer than every meeting and fill more than one page: the model reads on until it has three.
    @Test func threeNewestNotesWithoutDictations() async {
        let dictations = ScriptedNoteSource(
            "dictation",
            items: (1...5).map { StartFixtures.dictation("d\($0)", secondsAgo: Double($0) * 10) })
        let meetings = ScriptedNoteSource(
            "meetings", items: (1...4).map { StartFixtures.meeting("m\($0)", secondsAgo: Double($0) * 1_000) })
        let model = StartFixtures.model([dictations, meetings], pageSize: 2)
        await model.load()
        #expect(model.recent.ids == ["m1", "m2", "m3"])
        #expect(!model.recent.isFailed)
        #expect(!model.isFirstDay)
    }

    @Test func aFailedSourceIsNotAFirstDay() async {
        let meetings = ScriptedNoteSource("meetings")
        meetings.behavior = .throwsError
        let model = StartFixtures.model([meetings])
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent == .failed([]))
        #expect(model.meetings == .failed([]))
    }

    @Test func anEmptyLintelIsAFirstDay() async {
        let model = StartFixtures.model([ScriptedNoteSource("meetings"), ScriptedNoteSource("dictation")])
        await model.load()
        #expect(model.isFirstDay)
    }

    /// Dictations are not "last notes", but someone who only dictated has started.
    @Test func dictationsAloneAreNotAFirstDay() async {
        let dictations = ScriptedNoteSource("dictation", items: [StartFixtures.dictation("d", secondsAgo: 10)])
        let model = StartFixtures.model([dictations])
        await model.load()
        #expect(!model.isFirstDay)
        #expect(model.recent == .ready([]))
    }

    /// A block that is still being read has no value at all, so nothing can be drawn as "none".
    @Test func loadingNeverShowsAZero() async {
        let meetings = ScriptedNoteSource("meetings")
        let model = StartFixtures.model([meetings])
        #expect(model.meetings == .loading)
        #expect(model.recent == .loading)
        #expect(!model.isFirstDay)

        let gate = Gate()
        meetings.listGate = gate
        gate.hold()
        let reading = Task { await model.retry(.meetings) }
        await gate.held.wait()
        #expect(model.meetings == .loading)
        #expect(model.meetings.value == nil)
        gate.release()
        await reading.value
        #expect(model.meetings == .ready([]))
    }

    @Test func theLineHoldsOnlyTodaysMeetings() async {
        let day = 86_400.0
        let meetings = ScriptedNoteSource(
            "meetings",
            items: [
                StartFixtures.meeting("today", secondsAgo: 3_600),
                // Started yesterday at 23:40 and ran for 40 minutes.
                StartFixtures.meeting("over-midnight", secondsAgo: 8 * 3_600 + 20 * 60, minutes: 40),
                StartFixtures.meeting("yesterday", secondsAgo: day),
                StartFixtures.meeting("last-week", secondsAgo: 7 * day),
            ])
        let model = StartFixtures.model([meetings], pageSize: 2)
        await model.load()
        #expect(model.meetings.titles == ["over-midnight", "today"])
    }

    @Test func theHeadingIsTheDateAlone() {
        let calendar = StartFixtures.calendar
        let english = StartContent.heading(
            now: StartFixtures.now, calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(english == "Friday, January 15")
        let polish = StartContent.heading(
            now: StartFixtures.now, calendar: calendar, locale: Locale(identifier: "pl_PL"))
        #expect(polish.hasPrefix("Piątek"))
        #expect(polish.contains("15 stycznia"))
    }

    /// The threshold is what a 640 pt window leaves beside the 56 pt rail, and grows with larger text.
    @Test func narrowIsMeasuredOnTheSection() {
        #expect(StartContent.isNarrow(sectionWidth: 583, textScale: 1))
        #expect(!StartContent.isNarrow(sectionWidth: 584, textScale: 1))
        #expect(!StartContent.isNarrow(sectionWidth: 584, textScale: 0.85))
        #expect(StartContent.isNarrow(sectionWidth: 700, textScale: 1.3))
    }
}
