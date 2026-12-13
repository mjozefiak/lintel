import Foundation

/// A decoded value of the model's answer. Numbers stay `Decimal`: read as `Double` first, `0.99999999999999999` is
/// the whole number 1. Of a repeated key the first value counts (`JSONDecoder`).
enum ActionsValue: Decodable, Equatable {
    case object([String: ActionsValue])
    case array([ActionsValue])
    case string(String)
    case number(Decimal)
    /// `true`, `false` and `null`: no field takes them.
    case other

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        if let object = try? decoder.container(keyedBy: Key.self) {
            var values: [String: ActionsValue] = [:]
            for key in object.allKeys {
                values[key.stringValue] = try object.decode(ActionsValue.self, forKey: key)
            }
            self = .object(values)
        } else if var list = try? decoder.unkeyedContainer() {
            var values: [ActionsValue] = []
            while !list.isAtEnd { values.append(try list.decode(ActionsValue.self)) }
            self = .array(values)
        } else {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() || (try? value.decode(Bool.self)) != nil {
                self = .other
            } else if let text = try? value.decode(String.self) {
                self = .string(text)
            } else {
                self = .number(try value.decode(Decimal.self))
            }
        }
    }
}
