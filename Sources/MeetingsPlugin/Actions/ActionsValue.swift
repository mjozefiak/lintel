import Foundation

/// A decoded value of the model's answer. Numbers stay `Decimal`: read as `Double` first, `0.99999999999999999` is
/// the whole number 1. No field needs a literal of more than 38 significant digits or with an exponent beyond ±80
/// (`1e400`), so such a literal is read as `null`, and so is one with more decimal places than `Decimal` reads. Of a
/// repeated key the first value counts (`JSONDecoder`).
enum ActionsValue: Decodable, Equatable {
    case object([String: ActionsValue])
    case array([ActionsValue])
    case string(String)
    /// The number as read, and the literal as the answer wrote it (`2.0`, `1e3`): `Decimal.description` would
    /// drop the way it was written, and two titles of one value would no longer look apart.
    case number(Decimal, String)
    /// `true`, `false` and `null`: no field takes them.
    case other

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static let maxSignificantDigits = 38

    /// The user-info key under which a decode puts the marker object that stands for a number literal.
    private static let markerKey: CodingUserInfoKey? = CodingUserInfoKey(
        rawValue: "app.lintel.actions.number-marker")
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// The value of the answer's object. `Decimal` would round a longer number on the way in and its fraction
    /// could vanish, and one it cannot read fails the whole document, so such a literal is set aside before
    /// decoding.
    init(json data: Data) throws {
        let marker = UUID().uuidString
        let decoder = JSONDecoder()
        if let key = Self.markerKey { decoder.userInfo[key] = marker }
        self = try decoder.decode(ActionsValue.self, from: Self.annotated(data, marker: marker))
    }

    /// `data` with every JSON number outside strings replaced: one past the limits above by `null`, and one that is
    /// read by `{"<marker>":"<literal>"}`, so that its literal comes through. What is not a JSON number stays as
    /// written, so broken JSON stays broken.
    private static func annotated(_ data: Data, marker: String) -> Data {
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
                switch numberKind(run) {
                case .unreadable:
                    result.append(contentsOf: "null".utf8)
                case .readable:
                    let literal = String(decoding: run, as: UTF8.self)
                    result.append(contentsOf: "{\"\(marker)\":\"\(literal)\"}".utf8)
                case .malformed:
                    result.append(contentsOf: run)
                }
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

    private static let maxExponent = 80
    /// `Decimal` reads no literal with more places after the point than this, those of a negative exponent included.
    private static let maxDecimalPlaces = 128

    private enum NumberKind { case readable, unreadable, malformed }

    /// A JSON number with more than `maxSignificantDigits` digits, an exponent beyond ±`maxExponent` or more than
    /// `maxDecimalPlaces` places is `unreadable`. Of the digits, those of the integer and the fraction count, from the
    /// first that is not a zero; the exponent does not. Read from the literal alone, each byte once.
    private static func numberKind(_ run: ArraySlice<UInt8>) -> NumberKind {
        var rest = run
        var significant = 0
        func take(_ characters: String) -> UInt8? {
            guard let byte = rest.first, characters.utf8.contains(byte) else { return nil }
            return rest.removeFirst()
        }
        func takeDigit() -> Int? {
            take("0123456789").map { Int($0 - UInt8(ascii: "0")) }
        }
        func takeDigits() -> Int {
            var count = 0
            while let digit = takeDigit() {
                if significant > 0 || digit > 0 { significant += 1 }
                count += 1
            }
            return count
        }

        _ = take("-")
        let startsWithZero = rest.first == UInt8(ascii: "0")
        let integerDigits = takeDigits()
        guard integerDigits > 0, !startsWithZero || integerDigits == 1 else { return .malformed }
        var fractionDigits = 0
        if take(".") != nil {
            fractionDigits = takeDigits()
            guard fractionDigits > 0 else { return .malformed }
        }
        var exponent = 0
        if take("eE") != nil {
            let sign = take("+-") == UInt8(ascii: "-") ? -1 : 1
            guard var magnitude = takeDigit() else { return .malformed }
            // Held just past the limit, so that no length of exponent overflows.
            while let digit = takeDigit() { magnitude = min(magnitude * 10 + digit, maxExponent + 1) }
            exponent = sign * magnitude
        }
        guard rest.isEmpty else { return .malformed }
        let isOver =
            significant > maxSignificantDigits || abs(exponent) > maxExponent
            || fractionDigits - min(exponent, 0) > maxDecimalPlaces
        return isOver ? .unreadable : .readable
    }

    init(from decoder: any Decoder) throws {
        if let object = try? decoder.container(keyedBy: Key.self) {
            if let markerKey = Self.markerKey, let marker = decoder.userInfo[markerKey] as? String,
                object.allKeys.count == 1, object.allKeys.first?.stringValue == marker,
                let literal = try? object.decode(String.self, forKey: Key(stringValue: marker)),
                let number = Decimal(string: literal, locale: Self.posix)
            {
                self = .number(number, literal)
            } else {
                var values: [String: ActionsValue] = [:]
                for key in object.allKeys {
                    values[key.stringValue] = try object.decode(ActionsValue.self, forKey: key)
                }
                self = .object(values)
            }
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
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath, debugDescription: "A number was not annotated"))
            }
        }
    }
}
