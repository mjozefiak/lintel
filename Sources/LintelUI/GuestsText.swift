import SwiftUI

/// The words of a list of guests. The card that shows them and the source that writes them into an event both come
/// here, so the two never differ.
public enum GuestsText {
    /// "Ola and Marek": the last two of a list.
    public static func and(_ first: String, _ last: String) -> String {
        String(localized: "actions.guests.and", defaultValue: "\(first) and \(last)", comment: "Post-meeting actions")
    }

    /// "Ola, Marek and Ada".
    public static func list(_ items: [String], and: (String, String) -> String = GuestsText.and) -> String {
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        return and(items.dropLast().joined(separator: ", "), last)
    }

    /// "Guest: Ola" or "Guests: Ola and Marek".
    public static func line(_ list: String, count: Int) -> String {
        count == 1
            ? String(localized: "actions.guests.one", defaultValue: "Guest: \(list)", comment: "Post-meeting actions")
            : String(localized: "actions.guests.many", defaultValue: "Guests: \(list)", comment: "Post-meeting actions")
    }
}
