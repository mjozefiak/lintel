import CryptoKit
import Foundation

/// An event as an iCalendar file (RFC 5545) with `METHOD:PUBLISH`: the guests can add it, and their answers do not
/// come back.
///
/// The file names nobody. RFC 5546 forbids `ATTENDEE` in a published event, so the guests are only the recipients of
/// the email; `ORGANIZER`, which it asks for, is left out because Lintel does not know the user's address here.
enum IcsBuilder {
    /// `stamp` is when the file is made. It does not change the UID.
    static func file(for event: CalendarEvent, stamp: Date) -> Data {
        let start = utc(event.start)
        let end = utc(event.end)
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Lintel//Lintel//EN",
            "METHOD:PUBLISH",
            "BEGIN:VEVENT",
            "UID:" + uid(of: event),
            "DTSTAMP:" + utc(stamp),
            "DTSTART:" + start,
        ]
        // RFC 5545: an end is later than the start. Without one the event ends when it starts.
        if end != start { lines.append("DTEND:" + end) }
        if !event.title.isEmpty { lines.append("SUMMARY:" + escaped(event.title)) }
        if !event.details.isEmpty { lines.append("DESCRIPTION:" + escaped(event.details)) }
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return Data(lines.map { folded($0) + "\r\n" }.joined().utf8)
    }

    /// The same event always has the same UID, so a draft opened twice is one event in a guest's calendar.
    static func uid(of event: CalendarEvent) -> String {
        let identity = [utc(event.start), utc(event.end), event.title, event.details].joined(separator: "\u{0}")
        return SHA256.hash(data: Data(identity.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// `20270112T090000Z`, whatever the Mac's calendar and time zone.
    static func utc(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0)
    }

    /// A TEXT value: `\`, `;`, `,` and line breaks escaped, other control characters except the tab dropped.
    static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if character.isNewline {
                result += "\\n"
                continue
            }
            // By scalar: a comma with a combining mark is another character but still a comma in the file.
            for scalar in character.unicodeScalars {
                switch scalar {
                case "\\", ";", ",": result += "\\" + String(scalar)
                case "\t": result.unicodeScalars.append(scalar)
                case _ where scalar.properties.generalCategory == .control: break
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    /// No line is longer than 75 octets without its break; a character is never cut in the middle of its bytes.
    static func folded(_ line: String) -> String {
        var result = ""
        var octets = 0
        for scalar in line.unicodeScalars {
            let size = UTF8.width(scalar)
            if octets + size > 75 {
                result += "\r\n "
                octets = 1
            }
            result.unicodeScalars.append(scalar)
            octets += size
        }
        return result
    }
}
