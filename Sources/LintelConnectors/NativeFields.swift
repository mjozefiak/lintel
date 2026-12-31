import Foundation
import LintelKit

/// The fields of the native mail and event cards. The ids are stored with every action, so they never change.
extension ActionFieldID {
    public static let to = ActionFieldID(rawValue: "to")
    public static let cc = ActionFieldID(rawValue: "cc")
    public static let subject = ActionFieldID(rawValue: "subject")
    public static let body = ActionFieldID(rawValue: "body")
    public static let title = ActionFieldID(rawValue: "title")
    public static let when = ActionFieldID(rawValue: "when")
    public static let guests = ActionFieldID(rawValue: "guests")
    public static let details = ActionFieldID(rawValue: "description")
    public static let calendar = ActionFieldID(rawValue: "calendar")
}

extension ActionDraft {
    func value(_ id: ActionFieldID) -> ActionValue? {
        values.first { $0.id == id }?.value
    }

    func text(_ id: ActionFieldID) -> String {
        switch value(id) {
        case .text(let text), .longText(let text): text
        default: ""
        }
    }

    func people(_ id: ActionFieldID) -> [ActionPerson] {
        if case .people(let people) = value(id) { return people }
        return []
    }

    /// The addresses of a field. A person without one is left out: the user adds it in the mail app. An address that is
    /// not exactly one address refuses the whole draft, so nothing is dropped or added on the way out.
    func addresses(_ id: ActionFieldID) throws(ConnectorError) -> [String] {
        var result: [String] = []
        for person in people(id) {
            let address = person.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if address.isEmpty { continue }
            guard Self.isOneAddress(address) else { throw .needsField(id) }
            result.append(address)
        }
        return result
    }

    /// One `@` with something on both sides, and nothing that ends an address or a header. By scalar: a comma with a
    /// combining mark is another character but still a comma on the way out.
    private static func isOneAddress(_ address: String) -> Bool {
        let parts = address.unicodeScalars.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
            && !address.unicodeScalars.contains { scalar in
                ",;<>\"".unicodeScalars.contains(scalar) || scalar.properties.isWhitespace
                    || scalar.properties.generalCategory == .control
                    // Draws nothing or turns the text around: the address on screen would not be the one sent to.
                    || scalar.properties.generalCategory == .format
            }
    }

    /// The event on the card, without its guests.
    func calendarEvent() throws(ConnectorError) -> CalendarEvent {
        guard case .timeRange(let range) = value(.when) else { throw .needsField(.when) }
        guard range.start <= range.end else { throw .rejected(httpStatus: nil) }
        return CalendarEvent(title: text(.title), start: range.start, end: range.end, details: text(.details))
    }
}
