import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import MeetingsPlugin

/// A clock that is `step` later each time it is asked, so a slow search needs no waiting.
private final class SteppingClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    private let step: Duration
    private let asked = Mutex(Duration.zero)

    init(step: Duration) { self.step = step }

    var now: Instant {
        asked.withLock {
            $0 += step
            return Instant(offset: $0)
        }
    }

    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {}
}

/// What a search row is marked with, and what happens to the rows when marking takes long.
@MainActor
@Suite("MeetingNoteSource: search marks")
struct MeetingNoteSearchMarkTests {
    @MainActor
    private struct Library {
        let harness: MeetingsHarness
        let library: MeetingsLibrary
        let store: MeetingsStore

        init() throws {
            harness = try MeetingsHarness()
            library = harness.library()
            library.open()
            store = try #require(library.store)
        }

        func source(clock: any Clock<Duration>) -> MeetingNoteSource {
            MeetingNoteSource(
                library: library, board: nil, hub: NoteChangeHub(), regenerate: nil, openNotesModel: {},
                appName: { _ in nil }, clock: clock)
        }
    }

    private struct Meeting: Sendable {
        var title: String?
        var notes: String?
        /// Start time and text, in the order the rows are inserted.
        var segments: [(Int, String)]
    }

    /// Written off the main actor, as the other rigs do (#165). The first meeting is the newest.
    private nonisolated static func seed(_ meetings: [Meeting], into store: MeetingsStore) async throws {
        for (number, meeting) in meetings.enumerated() {
            let id = try store.insertMeeting(
                uuid: UUID().uuidString.lowercased(),
                startedAt: ExportFixtures.started.addingTimeInterval(-Double(number) * 3_600), speechModelID: "m",
                status: .ready, sourceBundleID: nil)
            try store.setTitle(id, title: meeting.title)
            if let notes = meeting.notes { try store.setNotes(id, markdown: notes, status: .ok) }
            try store.write { db in
                for (start, text) in meeting.segments {
                    try db.execute(
                        sql: """
                            INSERT INTO meeting_segment (meeting_id, channel, start_ms, end_ms, text)
                            VALUES (?, 'system', ?, ?, ?)
                            """,
                        arguments: [id, start, start + 1, text])
                }
            }
        }
    }

    private func list(_ source: MeetingNoteSource, _ text: String) async throws -> NotePage {
        try await source.list(matching: NormalizedQuery(raw: text, normalized: text), after: nil, limit: 100)
    }

    @Test("a page of 100 hits arrives whole when marking is slow, and only its first rows are marked")
    func slowMarkingKeepsEveryRow() async throws {
        let library = try Library()
        let filler = (0..<40).map { ($0 * 1_000, "Omawiamy kolejny punkt numer \($0).") }
        try await Self.seed(
            (0..<101).map {
                Meeting(
                    title: $0 % 2 == 0 ? "Budżet \($0)" : "Spotkanie \($0)", notes: "Budżet omówiony.",
                    segments: filler + [(90_000, "Budżet zatwierdzony.")])
            }, into: library.store)
        let quick = try await list(library.source(clock: SteppingClock(step: .zero)), "budżet")
        // Each look at the clock is 25 ms: two rows fit in the 60 ms of marking.
        let slow = try await list(library.source(clock: SteppingClock(step: .milliseconds(25))), "budżet")

        #expect(slow.items.count == 100)
        #expect(slow.items.map(\.id) == quick.items.map(\.id))
        #expect(slow.total == 101 && slow.next == quick.next && slow.next != nil)
        #expect(slow.items.map(\.titleMatched) == quick.items.map(\.titleMatched))
        #expect(Set(quick.items.map { $0.matches.map(\.layerID) }) == [["notes", "transcript"]])
        #expect(slow.items.prefix(2).map(\.matches) == quick.items.prefix(2).map(\.matches))
        #expect(slow.items.dropFirst(2).flatMap(\.matches) == [])
    }

    @Test("a search given up between two hits reads no further one")
    func aGivenUpSearchStops() async throws {
        let library = try Library()
        try await Self.seed(
            (0..<3).map { Meeting(title: "Budżet \($0)", notes: nil, segments: [(1_000, "Budżet.")]) },
            into: library.store)
        try library.store.write { db in
            try db.execute(sql: "UPDATE meeting SET source_bundle_id = 'com.example.call'")
        }
        let rows = CountLatch()
        // The app's name is asked for once for every row, before the row's words are looked up.
        let source = MeetingNoteSource(
            library: library.library, board: nil, hub: NoteChangeHub(), regenerate: nil, openNotesModel: {},
            appName: { _ in
                rows.increment()
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }, clock: SteppingClock(step: .zero))
        let search = Task { try await list(source, "budżet") }
        await #expect(throws: CancellationError.self) { try await search.value }
        #expect(rows.count == 1)
    }

    @Test("a row never shows a sentence of another meeting that was written in between")
    func theSentenceIsTheMeetingsOwn() async throws {
        let library = try Library()
        try await Self.seed(
            [
                Meeting(title: "Pierwsze", notes: nil, segments: [(5_000, "Roadmapa pierwszego.")]),
                Meeting(title: "Drugie", notes: nil, segments: [(1_000, "Roadmapa drugiego.")]),
            ], into: library.store)
        // The first meeting goes on after the second one began, so its rows surround the other's.
        try library.store.write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting_segment (meeting_id, channel, start_ms, end_ms, text)
                    SELECT id, 'system', 9000, 9001, 'Roadmapa na koniec.' FROM meeting WHERE title = 'Pierwsze'
                    """)
        }
        let page = try await list(library.source(clock: SteppingClock(step: .zero)), "roadmapa")
        #expect(page.items.count == 2)
        for item in page.items {
            let document = try #require(try library.store.loadDocument(uuid: item.id.id))
            #expect(!item.matches.isEmpty)
            #expect(
                item.matches
                    == MeetingMatchLocator.layers(
                        notes: nil, segments: document.segments.map(\.text),
                        words: MeetingMatchLocator.words(of: "roadmapa")))
        }
    }

    @Test(
        "in 200 meetings a word only in the title, or only at the end of the talk, finds each one exactly once",
        arguments: ["harmonogram", "wdrożenie"], [0, 25])
    func everyMeetingOfALargeLibraryIsFound(text: String, stepMilliseconds: Int) async throws {
        let library = try Library()
        let filler = (0..<60).map { ($0 * 1_000, "Omawiamy kolejny punkt numer \($0).") }
        try await Self.seed(
            (0..<200).map {
                Meeting(
                    title: "Harmonogram \($0)", notes: "Bez decyzji.",
                    segments: filler + [(3_500_000, "Na koniec wdrożenie.")])
            }, into: library.store)
        let source = library.source(clock: SteppingClock(step: .milliseconds(stepMilliseconds)))
        let query = NormalizedQuery(raw: text, normalized: text)

        var found: [NoteKey] = []
        var after: NoteCursor?
        var pages = 0
        repeat {
            let page = try await source.list(matching: query, after: after, limit: 100)
            #expect(page.total == 200)
            #expect(page.items.allSatisfy { $0.titleMatched == (text == "harmonogram") })
            found += page.items.map(\.id)
            after = page.next
            pages += 1
        } while after != nil && pages < 5

        #expect(found.count == 200)
        #expect(Set(found).count == 200)
    }

    @Test(
        "a row is marked as its whole document would be",
        arguments: [
            "budżet", "budzet zatw", "zolc", "roadmapa", "roadmapa kwartału", "przeglad", "e-mail", "zet",
            "nic takiego",
        ])
    func marksMatchTheWholeDocument(text: String) async throws {
        let library = try Library()
        try await Self.seed(
            [
                // The later row is the earlier sentence.
                Meeting(
                    title: "Przegląd", notes: "## Decyzje\n\n- Budżet zatwierdzony",
                    segments: [(9_000, "Budżet drugi raz, zatwierdzony."), (1_000, "Najpierw budżet, zatwierdzimy.")]),
                Meeting(
                    title: nil, notes: nil,
                    segments: [(1_000, "Żółć i łódź."), (2_000, "Roadmapa bez terminu."), (3_000, "Kwartału.")]),
                Meeting(title: "Roadmapa", notes: nil, segments: [(1_000, "Wyślę e-mail o roadmapa kwartału.")]),
                Meeting(title: "Budżet i przegląd", notes: "", segments: []),
                // The index splits the first word at the invisible character; the text on screen has one word.
                Meeting(title: nil, notes: nil, segments: [(1_000, "Nowy bud\u{200B}żet."), (2_000, "Zetka.")]),
            ], into: library.store)
        let page = try await list(library.source(clock: SteppingClock(step: .zero)), text)
        let words = MeetingMatchLocator.words(of: text)
        for item in page.items {
            let document = try #require(try library.store.loadDocument(uuid: item.id.id))
            #expect(
                item.matches
                    == MeetingMatchLocator.layers(
                        notes: document.notesMarkdown, segments: document.segments.map(\.text), words: words))
            #expect(item.titleMatched == MeetingMatchLocator.titleMatches(document.title, words: words))
        }
        #expect(page.items.isEmpty == (text == "nic takiego"))
    }
}
