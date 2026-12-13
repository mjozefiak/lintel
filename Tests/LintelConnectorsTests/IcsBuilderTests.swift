import Foundation
import Testing

@testable import LintelConnectors

@Suite struct IcsBuilderTests {
    private static let stamp = date("2026-11-24T09:30:00Z")
    private static let plain = CalendarEvent(
        title: "Q4 forecast (focus)", start: date("2026-11-27T08:00:00Z"), end: date("2026-11-27T10:00:00Z"),
        details: "")
    private static let polish = CalendarEvent(
        title: "Start projektu: Nordlys Energy; plan, poziomy usług, kto co robi w styczniu",
        start: date("2027-01-12T09:00:00Z"), end: date("2027-01-12T10:00:00Z"),
        details: """
            Zażółć gęślą jaźń, proszę; ścieżka C:\\Umowy\\Nordlys.
            Drugi wiersz: źródła, żądania i ćwiczenia są długie, więc ten opis musi się złamać.

            Ostatni wiersz 📅 po pustym.
            """)

    private static func date(_ text: String) -> Date {
        (try? Date(text, strategy: .iso8601)) ?? .distantPast
    }

    private func golden(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Golden/\(name).ics"))
    }

    /// The golden files were made by another implementation of RFC 5545 (Python), not by `IcsBuilder`.
    @Test func theFilesMatchTheGoldenOnesByteByByte() throws {
        #expect(IcsBuilder.file(for: Self.plain, stamp: Self.stamp) == (try golden("plain")))
        #expect(IcsBuilder.file(for: Self.polish, stamp: Self.stamp) == (try golden("polish")))
    }

    /// The same moment, or less than a second later: the file has whole seconds, so both are one time in it.
    @Test(arguments: [0, 0.9])
    func anEventThatEndsWhenItStartsHasNoEnd(length: TimeInterval) throws {
        var event = Self.plain
        event.title = "Deadline"
        event.end = event.start + length
        #expect(IcsBuilder.file(for: event, stamp: Self.stamp) == (try golden("instant")))
    }

    @Test func noLineIsLongerThan75OctetsAndUnfoldingGivesTheTextBack() {
        for length in 60...90 {
            for unit in ["a", "ż", "📅"] {
                let line = "DESCRIPTION:" + String(repeating: unit, count: length)
                let folded = IcsBuilder.folded(line)
                for part in folded.components(separatedBy: "\r\n") { #expect(part.utf8.count <= 75) }
                #expect(folded.replacingOccurrences(of: "\r\n ", with: "") == line)
            }
        }
        #expect(IcsBuilder.folded(String(repeating: "a", count: 75)).utf8.count == 75, "75 octets fit in one line")
    }

    @Test func textIsEscapedAndControlCharactersAreDropped() {
        #expect(IcsBuilder.escaped(#"a,b;c\d"#) == #"a\,b\;c\\d"#)
        #expect(IcsBuilder.escaped("one\ntwo\r\nthree\rfour") == #"one\ntwo\nthree\nfour"#)
        #expect(IcsBuilder.escaped("a\u{0}b\u{7}c\td") == "abc\td")
        // A comma that carries a combining mark is one character for Swift, and still a separator in the file.
        #expect(IcsBuilder.escaped(",\u{301}") == "\\,\u{301}")
    }

    /// A value never adds a line of its own to the file.
    @Test func aTitleCannotAddAProperty() {
        var event = Self.plain
        event.title = "x\r\nATTENDEE:mailto:someone@else.example"
        let lines = String(decoding: IcsBuilder.file(for: event, stamp: Self.stamp), as: UTF8.self)
            .components(separatedBy: "\r\n")
        #expect(!lines.contains { $0.hasPrefix("ATTENDEE") })
    }

    @Test func theUIDStaysWhileTheEventStays() {
        let uid = IcsBuilder.uid(of: Self.polish)
        #expect(uid == IcsBuilder.uid(of: Self.polish))
        let later = String(decoding: IcsBuilder.file(for: Self.polish, stamp: Self.stamp + 86_400), as: UTF8.self)
        #expect(later.contains("UID:\(uid)\r\n"), "the time the file is made does not change the UID")

        var other = Self.polish
        other.start += 60
        #expect(IcsBuilder.uid(of: other) != uid)
        other = Self.polish
        other.title += "."
        #expect(IcsBuilder.uid(of: other) != uid)
    }
}
