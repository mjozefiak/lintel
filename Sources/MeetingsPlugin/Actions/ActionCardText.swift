import Foundation
import LintelKit

/// What "Copy Text" puts on the pasteboard: the card's filled fields in its order, for pasting into the app by hand.
/// Pure.
enum ActionCardText {
    static func text(of item: ActionItem) -> String {
        item.fields.compactMap { field -> String? in
            guard let value = text(of: field.value) else { return nil }
            let label: String =
                switch field.label {
                case .localized(let resource): String(localized: resource)
                case .verbatim(let text): text
                }
            if case .longText = field.value { return "\(label):\n\(value)" }
            return "\(label): \(value)"
        }.joined(separator: "\n")
    }

    /// `nil` for a value with nothing to paste.
    private static func text(of value: ActionValue) -> String? {
        let text: String =
            switch value {
            case .text(let text), .longText(let text): text
            case .people(let people):
                people.map { person in
                    guard let address = person.address, !address.isEmpty else { return person.name }
                    return "\(person.name) <\(address)>"
                }.joined(separator: ", ")
            case .date(.day(let year, let month, let day)):
                String(format: "%04d-%02d-%02d", year, month, day)
            case .date(.dateTime(let date)): date.formatted(date: .abbreviated, time: .shortened)
            case .timeRange(let range):
                range.start.formatted(date: .abbreviated, time: .shortened) + " – "
                    + range.end.formatted(date: .abbreviated, time: .shortened)
            case .choice(let choice): choice.title
            case .choices(let choices): choices.map(\.title).joined(separator: ", ")
            case .number(let number): "\(number)"
            case .textList(let list): list.joined(separator: ", ")
            // A switch says nothing without its app, and an unsupported value is not Lintel's to read.
            case .toggle, .unsupported, .empty: ""
            }
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }
}
