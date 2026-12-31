import Foundation
import LintelKit
import LintelUI

/// Calendar on this Mac invites nobody and its event has no guests, so Lintel names them at the end of the description
/// (LIN-124). This is the one place that makes that line: the card shows it and the draft carries it.
enum ActionGuestNames {
    /// `nil` for any other card and when nobody on it has a name that may be written.
    static func inDescription(
        kind: ActionKind, connector: ConnectorID, fields: [ActionField]
    ) -> ActionGuestsInDescription? {
        // `calendar.mac` is `CalendarOnThisMacConnector`, which this target does not see.
        guard kind == .event, connector.rawValue == "calendar.mac",
            case .people(let people)? = fields.first(where: { $0.id == ActionCardContent.guests })?.value
        else { return nil }
        let names = people.compactMap(name)
        guard !names.isEmpty else { return nil }
        let list = GuestsText.list(names)
        return ActionGuestsInDescription(
            line: GuestsText.line(list, count: names.count), names: list, isEveryone: names.count == people.count)
    }

    /// The name as the card has it, on one line; `nil` for a person known only by an address, for a label that names
    /// nobody ("Mówca 2", "Ja") and for a name that holds an address, a link or a phone number, however it is written:
    /// others may see the calendar.
    private static func name(_ person: ActionPerson) -> String? {
        let name = person.name.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let holdsAddress =
            ActionContacts.isPresent(in: person.name) || ActionContacts.isPresent(in: name)
            // Also one with no domain ending ("kofi@localhost"), and the wider forms of the sign.
            || name.precomposedStringWithCompatibilityMapping.unicodeScalars.contains("@")
        return name.isEmpty || holdsAddress || holdsPhoneNumber(name) || saysTheSign(name)
            || NotesGuard.isGenericLabel(name) ? nil : name
    }

    /// Seven digits or more, however they are spaced: no name has as many.
    private static func holdsPhoneNumber(_ name: String) -> Bool {
        name.unicodeScalars.lazy.filter { $0.properties.numericType == .decimal }.count >= 7
    }

    /// The sign said as a word inside the name ("anna małpa firma", "anna at gmail"): half an address is not written.
    private static func saysTheSign(_ name: String) -> Bool {
        NotesText.words(name).dropFirst().contains { ["malpa", "at"].contains($0) }
    }
}
