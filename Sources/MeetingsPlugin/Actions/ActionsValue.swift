import Foundation

/// A decoded value of the model's answer. Numbers stay `Decimal`: read as `Double` first, `0.99999999999999999` is
/// the whole number 1. A literal with more significant digits than `Decimal` keeps, or one out of its range (`1e400`),
/// is read as `null`, so it is no field's number. Of a repeated key the first value counts (`JSONDecoder`).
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

    static let maxSignificantDigits = 38

    /// The value of the answer's object. `Decimal` would round a longer number on the way in and its fraction
    /// could vanish, and one out of its range fails the whole document, so such a literal is set aside before
    /// decoding.
    init(json data: Data) throws {
        self = try JSONDecoder().decode(ActionsValue.self, from: Self.withoutUnreadableNumbers(data))
    }

    /// `data` with every JSON number that `Decimal` cannot take as written, outside strings, replaced by
    /// `null`. What is not a JSON number stays as written, so broken JSON stays broken.
    private static func withoutUnreadableNumbers(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        let numberBytes = Set("0123456789+-.eE".utf8)
        var result = Data(capacity: bytes.count)
        let decoder = JSONDecoder()
        var inString = false
        var escaped = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if !inString, numberBytes.contains(byte) {
                let end = bytes[index...].firstIndex { !numberBytes.contains($0) } ?? bytes.count
                let run = bytes[index..<end]
                result.append(contentsOf: isUnreadable(run, decoder: decoder) ? ArraySlice("null".utf8) : run)
                index = end
                continue
            }
            if escaped {
                escaped = false
            } else if inString, byte == UInt8(ascii: "\\") {
                escaped = true
            } else if byte == UInt8(ascii: "\"") {
                inString.toggle()
            }
            result.append(byte)
            index += 1
        }
        return result
    }

    /// An exponent up to this size keeps a literal of `maxSignificantDigits` bytes inside the range of `Decimal`.
    private static let harmlessExponent = 80

    /// A JSON number with more than `maxSignificantDigits` digits or out of the range of `Decimal`. Of the digits,
    /// those of the integer and the fraction count, from the first that is not a zero; the exponent does not. Only a
    /// long literal or one with a large exponent can be either, and the range is asked of the decoder itself.
    private static func isUnreadable(_ run: ArraySlice<UInt8>, decoder: JSONDecoder) -> Bool {
        let mark = run.firstIndex { $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") }
        let exponent = mark.map { Int(String(decoding: run[($0 + 1)...], as: UTF8.self)) ?? .max } ?? 0
        guard run.count > maxSignificantDigits || exponent.magnitude > harmlessExponent,
            let number = String(decoding: run, as: UTF8.self)
                .wholeMatch(of: /-?(0|[1-9][0-9]*)(?:\.([0-9]+))?(?:[eE][+\-]?[0-9]+)?/)
        else { return false }
        let digits = String(number.1) + String(number.2 ?? "")
        if digits.drop(while: { $0 == "0" }).count > maxSignificantDigits { return true }
        return (try? decoder.decode(Decimal.self, from: Data(run))) == nil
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
