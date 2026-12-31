import Foundation
import LintelKit
import LintelUI

/// The guests of an event as words, so that who is on the card is seen before the one click (LIN-57). A person is named
/// by their name, else by their address; those with neither stand together at the end as one item, never an empty place
/// and never left out of the number.
struct ActionGuests {
    /// The words a list of names needs, so a test can put the catalog's own in.
    struct Words {
        /// "Ola and Marek": the last two of a list.
        var and: (String, String) -> String
        var others: (Int) -> String
        var unnamed: (Int) -> String

        static var app: Words {
            Words(
                and: ActionStrings.guestsAnd, others: ActionStrings.guestsOthers, unnamed: ActionStrings.guestsUnnamed)
        }
    }

    /// The most one name takes of a line; a longer one loses its middle.
    static let longestName = 48

    let people: [ActionPerson]
    var words = Words.app

    /// Every person, however many: the line above the button and what VoiceOver reads.
    func all(shortened: Bool = true) -> String {
        join(items(shortened: shortened))
    }

    /// The same people after a colon, commas only: the sentence about who gets no invitation.
    var listed: String { items(shortened: true).joined(separator: ", ") }

    /// The collapsed card: up to three persons by name, then two names and how many more.
    var short: String {
        guard people.count > 3 else { return all() }
        let names = people.compactMap { Self.name($0) }.map(Self.shortened)
        let shown = Array(names.prefix(2))
        guard !shown.isEmpty else { return words.unnamed(people.count) }
        let rest = people.count - shown.count
        // With one name, everybody else is without one.
        return shown.count == 1
            ? words.and(shown[0], words.unnamed(rest))
            : join(shown + [words.others(rest)])
    }

    private func items(shortened: Bool) -> [String] {
        let names = people.compactMap { Self.name($0) }.map { shortened ? Self.shortened($0) : $0 }
        let unnamed = people.count - names.count
        return unnamed > 0 ? names + [words.unnamed(unnamed)] : names
    }

    private func join(_ items: [String]) -> String {
        GuestsText.list(items, and: words.and)
    }

    static func name(_ person: ActionPerson) -> String? {
        [person.name, person.address ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func shortened(_ name: String) -> String {
        guard name.count > longestName else { return name }
        let half = (longestName - 1) / 2
        return "\(name.prefix(half))…\(name.suffix(half))"
    }
}
