import Foundation

/// A decoded value of the model's answer. Numbers stay `Decimal`: read as `Double` first, `0.99999999999999999` is
/// the whole number 1. A literal with more significant digits than `Decimal` keeps is read as `null`, so it is no
/// field's number. Of a repeated key the first value counts (`JSONDecoder`).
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
    /// could vanish, so such a literal is set aside before decoding.
    init(json data: Data) throws {
        self = try JSONDecoder().decode(ActionsValue.self, from: Self.withoutLongNumbers(data))
    }

    /// `data` with every JSON number of more than `maxSignificantDigits` digits, outside strings, replaced by
    /// `null`. What is not a JSON number stays as written, so broken JSON stays broken.
    private static func withoutLongNumbers(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        let numberBytes = Set("0123456789+-.eE".utf8)
        var result = Data(capacity: bytes.count)
        var inString = false
        var escaped = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if !inString, numberBytes.contains(byte) {
                let end = bytes[index...].firstIndex { !numberBytes.contains($0) } ?? bytes.count
                let run = bytes[index..<end]
                result.append(contentsOf: isLongNumber(run) ? ArraySlice("null".utf8) : run)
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

    /// The digits of the integer and the fraction count, from the first that is not a zero; the exponent does not.
    private static func isLongNumber(_ run: ArraySlice<UInt8>) -> Bool {
        guard run.count > maxSignificantDigits,
            let number = String(decoding: run, as: UTF8.self)
                .wholeMatch(of: /-?(0|[1-9][0-9]*)(?:\.([0-9]+))?(?:[eE][+\-]?[0-9]+)?/)
        else { return false }
        let digits = String(number.1) + String(number.2 ?? "")
        return digits.drop { $0 == "0" }.count > maxSignificantDigits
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
