import Foundation
import LintelKit

/// What a number field holds. The whole text is read the way the card's language writes numbers, or it is not a
/// number at all: the card never sends something other than what it shows.
enum ActionNumberInput: Equatable, Sendable {
    case empty
    case number(Decimal)
    case unreadable

    /// What the action holds for it: text that is not a number leaves no value behind, least of all the old one.
    var value: ActionValue {
        if case .number(let number) = self { .number(number) } else { .empty }
    }

    init(_ text: String, locale: Locale) {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if rest.isEmpty {
            self = .empty
            return
        }
        var sign = ""
        if let first = rest.first, first == "-" || first == "\u{2212}" {
            sign = "-"
            rest = rest.dropFirst()
        }
        let decimalSeparator = Character(locale.decimalSeparator ?? ".")
        let grouping = Character(locale.groupingSeparator ?? ",")
        // Polish groups with a space nobody types as such: any space counts.
        let spaces: Set<Character> = [" ", "\u{00A0}", "\u{202F}"]
        let separators = spaces.contains(grouping) ? spaces : [grouping]

        let parts = rest.split(separator: decimalSeparator, omittingEmptySubsequences: false)
        let groups = (parts.first ?? "").split(
            omittingEmptySubsequences: false, whereSeparator: { separators.contains($0) })
        let digits = groups.compactMap(Self.digits)
        let fraction = parts.count == 2 ? Self.digits(parts[1]) : ""
        let isGrouped =
            groups.count == 1
            || ((1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 })
        let whole = digits.joined()
        guard parts.count <= 2, digits.count == groups.count, isGrouped, let fraction,
            // More than a `Decimal` holds would be rounded without a word.
            whole.count + fraction.count <= 38,
            let number = Decimal(
                string: sign + whole + (fraction.isEmpty ? "" : "." + fraction),
                locale: Locale(identifier: "en_US_POSIX"))
        else {
            self = .unreadable
            return
        }
        self = .number(number)
    }

    /// The digits of any script as 0 to 9; `nil` when there is none, or something else is among them.
    private static func digits(_ text: Substring) -> String? {
        let values = text.compactMap { character in
            character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
                ? character.wholeNumberValue : nil
        }
        guard !values.isEmpty, values.count == text.count else { return nil }
        return values.map(String.init).joined()
    }
}
